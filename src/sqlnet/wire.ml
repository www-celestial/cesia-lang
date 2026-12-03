(* The bytes of one connection to a database server: a socket of this program's own, read into a buffer that grows to the
   largest message, written from one that a call fills before it sends, both waited for in the fiber through the
   scheduler, so the other fibers run meanwhile; TLS through OpenSSL with memory BIOs, so the socket stays this module's on
   every system. *)
open Cesia
open Types

external call : int -> int -> Bytes.t -> string array -> int -> unit = "cesia_call" [@@noalloc]
external dlopen : string -> int = "cesia_dlopen"
external dlsym : int -> string -> int = "cesia_dlsym"
external dlerror : unit -> string = "cesia_dlerror"
external cstring : int -> string = "cesia_cstring"

exception Closed of string  (** the connection is gone: the server closed it, the network failed, TLS broke *)
exception Timeout  (** the deadline of the connection passed during a wait *)

(* Six words of arguments, then the result, as cesia_call reads them. *)
let slots = Bytes.make 56 '\000'
let texts = Array.make 6 ""
let set k x = Bytes.set_int64_ne slots (k * 8) (Int64.of_int x)
let ints n = ((1 lsl n) - 1) * 2

(* [run f n ~texts:mask ()]: f on the n words set before; [mask] says which words are the texts of [texts] instead. *)
let run f n ?(mask = 0) () =
  call f (ints n) slots texts mask;
  Int64.to_int (Bytes.get_int64_ne slots 48)

let c0 f = run f 0 ()
let c1 f a = set 0 a; run f 1 ()
let c2 f a b = set 0 a; set 1 b; run f 2 ()
let c3 f a b c = set 0 a; set 1 b; set 2 c; run f 3 ()

(* f(a, text, n) with text a buffer C reads or writes: noalloc, so it can't move during the call. *)
let c_buf f a (b : Bytes.t) n =
  set 0 a; texts.(1) <- Bytes.unsafe_to_string b; set 2 n;
  let r = run f 3 ~mask:2 () in
  texts.(1) <- "";
  r

(* OpenSSL, loaded at the first connection that asks for TLS. *)
type ssl = {
  client_method : int; ctx_new : int; ctx_free : int; ctx_ctrl : int; default_paths : int; load_ca : int;
  set_verify : int; ssl_new : int; ssl_free : int; set_bio : int; bio_new : int; bio_mem : int; bio_read : int;
  bio_write : int; set1_host : int; ctrl : int; connect : int; read : int; write : int; get_error : int;
  shutdown : int; verify_result : int; verify_string : int; err_get : int; err_string : int; clear : int;
  peer_cert : int; cert_free : int; cert_digest : int; sha256 : int; sha384 : int; sha512 : int; sig_nid : int;
  sig_algs : int; use_chain : int; use_key : int; check_key : int;
}

let openssl = ref None

let load_ssl () =
  match !openssl with
  | Some s -> Ok s
  | None ->
    let first name =
      List.fold_left
        (fun (h, reason) path ->
           if h <> 0 then h, reason
           else
             let h = dlopen path in
             h, if h = 0 && reason = "" then dlerror () else reason)
        (0, "")
        (Cesia_sys.C.candidates name (Some "3"))
    in
    (match first "ssl", first "crypto" with
     | (0, reason), _ | _, (0, reason) -> Error (Messages.c_no_library "ssl" reason).text
     | (ssl, _), (crypto, _) ->
       let s name = dlsym ssl name and c name = dlsym crypto name in
       let lib =
         { client_method = s "TLS_client_method"; ctx_new = s "SSL_CTX_new"; ctx_free = s "SSL_CTX_free";
           ctx_ctrl = s "SSL_CTX_ctrl"; default_paths = s "SSL_CTX_set_default_verify_paths";
           load_ca = s "SSL_CTX_load_verify_locations"; set_verify = s "SSL_CTX_set_verify"; ssl_new = s "SSL_new";
           ssl_free = s "SSL_free"; set_bio = s "SSL_set_bio"; bio_new = c "BIO_new"; bio_mem = c "BIO_s_mem";
           bio_read = c "BIO_read"; bio_write = c "BIO_write"; set1_host = s "SSL_set1_host"; ctrl = s "SSL_ctrl";
           connect = s "SSL_connect"; read = s "SSL_read"; write = s "SSL_write"; get_error = s "SSL_get_error";
           shutdown = s "SSL_shutdown"; verify_result = s "SSL_get_verify_result";
           verify_string = c "X509_verify_cert_error_string"; err_get = c "ERR_get_error";
           err_string = c "ERR_error_string"; clear = c "ERR_clear_error"; peer_cert = s "SSL_get1_peer_certificate";
           cert_free = c "X509_free"; cert_digest = c "X509_digest"; sha256 = c "EVP_sha256"; sha384 = c "EVP_sha384";
           sha512 = c "EVP_sha512"; sig_nid = c "X509_get_signature_nid"; sig_algs = c "OBJ_find_sigid_algs";
           use_chain = s "SSL_CTX_use_certificate_chain_file"; use_key = s "SSL_CTX_use_PrivateKey_file";
           check_key = s "SSL_CTX_check_private_key" }
       in
       if List.mem 0 [ lib.ctx_new; lib.connect; lib.peer_cert; lib.bio_new; lib.set1_host ] then
         Error (Messages.c_no_library "ssl" "OpenSSL 3 wanted").text
       else (openssl := Some lib; Ok lib))

(* The TLS of a connection: [incoming] holds what the server sent, [outgoing] what OpenSSL wrote for it. *)
type tls = { lib : ssl; ssl : int; incoming : int; outgoing : int; buf : Bytes.t }

type t = {
  fd : Unix.file_descr;
  poll : Cesia_sys.Poll.t;
  mutable rbuf : Bytes.t;
  mutable rpos : int;  (** the first byte not read yet *)
  mutable rlen : int;  (** the end of the bytes received *)
  out : Buffer.t;  (** what the next flush sends *)
  raw : Bytes.t;  (** bytes of the socket on their way to TLS *)
  mutable tls : tls option;
  mutable dead : bool;
  mutable deadline : float;  (** when a wait gives up: infinity for never *)
}

let create poll fd =
  Cesia_sys.Poll.watch poll fd;
  { fd; poll; rbuf = Bytes.create 16384; rpos = 0; rlen = 0; out = Buffer.create 4096; raw = Bytes.create 16384;
    tls = None; dead = false; deadline = infinity }

(* Waits in the fiber for the socket, at most until the deadline of the connection. *)
let wait c ctx ~write =
  let ready = if write then Cesia_sys.Poll.write_ready else Cesia_sys.Poll.read_ready in
  if c.deadline = infinity then ready c.poll ctx c.fd
  else begin
    let left = c.deadline -. Unix.gettimeofday () in
    if left <= 0. then raise Timeout;
    let timed_out = ref false in
    let cancel =
      ctx.w.timer left (fun () ->
          timed_out := true;
          (* Wakes the waiting fiber: forget wakes whoever waits on the socket, watch takes it back. *)
          Cesia_sys.Poll.forget c.poll c.fd;
          Cesia_sys.Poll.watch c.poll c.fd)
    in
    (match ready c.poll ctx c.fd with () -> cancel () | exception e -> cancel (); raise e);
    if !timed_out then raise Timeout
  end

let tls_error lib =
  let e = c0 lib.err_get in
  if e = 0 then "" else (set 0 e; set 1 0; cstring (run lib.err_string 2 ()))

let broken c why = c.dead <- true; raise (Closed why)

(* Some bytes of the socket into [b] from [at]: how many, waiting for at least one. *)
let rec read_socket c ctx b at =
  match Unix.read c.fd b at (Bytes.length b - at) with
  | 0 -> broken c "the server closed the connection"
  | n -> n
  | exception Unix.Unix_error ((Unix.EAGAIN | Unix.EWOULDBLOCK | Unix.EINTR), _, _) -> wait c ctx ~write:false; read_socket c ctx b at
  | exception Unix.Unix_error (e, _, _) -> broken c (Unix.error_message e)

(* Room for more bytes at the end of the buffer. *)
let room c =
  if c.rpos = c.rlen then (c.rpos <- 0; c.rlen <- 0)
  else if c.rlen = Bytes.length c.rbuf then begin
    let n = c.rlen - c.rpos in
    if c.rpos > 0 then Bytes.blit c.rbuf c.rpos c.rbuf 0 n
    else begin
      let b = Bytes.create (2 * Bytes.length c.rbuf) in
      Bytes.blit c.rbuf 0 b 0 n;
      c.rbuf <- b
    end;
    c.rpos <- 0;
    c.rlen <- n
  end

(* A write that can't go on: the server may be waiting for us to read its answers before it reads more, as in a long
   pipeline. Waits for either, and keeps what came, unread, for later. *)
let absorb c ctx =
  let ready = ref false in
  let left = c.deadline -. Unix.gettimeofday () in
  if left <= 0. then raise Timeout;
  let cancel =
    if c.deadline = infinity then ignore
    else ctx.w.timer left (fun () -> Cesia_sys.Poll.forget c.poll c.fd; Cesia_sys.Poll.watch c.poll c.fd)
  in
  (match Cesia_sys.Poll.any_ready c.poll ctx ~read:[ c.fd ] ~write:[ c.fd ] with () -> cancel () | exception e -> cancel (); raise e);
  if c.deadline <> infinity && Unix.gettimeofday () >= c.deadline then raise Timeout;
  let rec take () =
    room c;
    match Unix.read c.fd c.raw 0 (Bytes.length c.raw) with
    | 0 -> broken c "the server closed the connection"
    | n ->
      ready := true;
      (match c.tls with
       | None ->
         while Bytes.length c.rbuf - c.rlen < n do
           let b = Bytes.create (2 * Bytes.length c.rbuf) in
           Bytes.blit c.rbuf 0 b 0 c.rlen;
           c.rbuf <- b
         done;
         Bytes.blit c.raw 0 c.rbuf c.rlen n;
         c.rlen <- c.rlen + n
       | Some t -> ignore (c_buf t.lib.bio_write t.incoming c.raw n));
      take ()
    | exception Unix.Unix_error ((Unix.EAGAIN | Unix.EWOULDBLOCK | Unix.EINTR), _, _) -> ()
    | exception Unix.Unix_error (e, _, _) -> broken c (Unix.error_message e)
  in
  take ();
  ignore !ready

let rec send_plain c ctx s at =
  if at < String.length s then
    match Unix.single_write_substring c.fd s at (String.length s - at) with
    | n -> send_plain c ctx s (at + n)
    | exception Unix.Unix_error ((Unix.EAGAIN | Unix.EWOULDBLOCK | Unix.EINTR), _, _) -> absorb c ctx; send_plain c ctx s at
    | exception Unix.Unix_error (e, _, _) -> broken c (Unix.error_message e)

(* Sends what OpenSSL wrote. *)
let drain c ctx t =
  let rec go () =
    let n = c_buf t.lib.bio_read t.outgoing c.raw (Bytes.length c.raw) in
    if n > 0 then (send_plain c ctx (Bytes.sub_string c.raw 0 n) 0; go ())
  in
  go ()

(* Gives OpenSSL what the server sent, waiting for it. *)
let feed c ctx t =
  let n = read_socket c ctx c.raw 0 in
  ignore (c_buf t.lib.bio_write t.incoming c.raw n)

(* What SSL_get_error says of a call that gave [r]: 2 wants bytes of the server, 3 room to write, 6 a clean end. *)
let tls_step c ctx t r =
  set 0 t.ssl; set 1 r;
  match run t.lib.get_error 2 () with
  | 2 -> drain c ctx t; feed c ctx t
  | 3 -> drain c ctx t
  | 6 -> broken c "the server closed the connection"
  | _ -> broken c ("TLS: " ^ tls_error t.lib)

(* Bytes into the buffer from rlen: at least one more, waiting for them. *)
let rec fill c ctx =
  if c.dead then raise (Closed "closed");
  room c;
  match c.tls with
  | None -> c.rlen <- c.rlen + read_socket c ctx c.rbuf c.rlen
  | Some t ->
    let room = min (Bytes.length t.buf) (Bytes.length c.rbuf - c.rlen) in
    ignore (c0 t.lib.clear);
    let n = c_buf t.lib.read t.ssl t.buf room in
    if n > 0 then begin
      Bytes.blit t.buf 0 c.rbuf c.rlen n;
      c.rlen <- c.rlen + n
    end
    else begin
      tls_step c ctx t n;
      fill c ctx
    end

(* At least [n] bytes ready from rpos. *)
let need c ctx n = while c.rlen - c.rpos < n do fill c ctx done

let rec send_tls c ctx t s at =
  if at < String.length s then begin
    let size = min 16384 (String.length s - at) in
    let piece = Bytes.unsafe_of_string (if at = 0 && size = String.length s then s else String.sub s at size) in
    ignore (c0 t.lib.clear);
    let n = c_buf t.lib.write t.ssl piece size in
    if n > 0 then (drain c ctx t; send_tls c ctx t s (at + n))
    else (tls_step c ctx t n; send_tls c ctx t s at)
  end

(* Sends what the buffer holds. *)
let flush c ctx =
  if Buffer.length c.out > 0 then begin
    let s = Buffer.contents c.out in
    Buffer.clear c.out;
    if c.dead then raise (Closed "closed");
    match c.tls with None -> send_plain c ctx s 0 | Some t -> send_tls c ctx t s 0
  end

(* Big-endian numbers, as PostgreSQL writes them, and little-endian ones, as MySQL does. *)
let add_i32 b x =
  Buffer.add_char b (Char.unsafe_chr ((x lsr 24) land 0xFF));
  Buffer.add_char b (Char.unsafe_chr ((x lsr 16) land 0xFF));
  Buffer.add_char b (Char.unsafe_chr ((x lsr 8) land 0xFF));
  Buffer.add_char b (Char.unsafe_chr (x land 0xFF))

let add_i16 b x =
  Buffer.add_char b (Char.unsafe_chr ((x lsr 8) land 0xFF));
  Buffer.add_char b (Char.unsafe_chr (x land 0xFF))

let get_i32 b k = Int32.to_int (Bytes.get_int32_be b k)
let get_i16 b k = Bytes.get_int16_be b k

(* TLS over the socket, once the server agreed: with [verify], the certificate is checked against the authorities of the
   system, or those of the file [ca], and with [name] it must name [host] too. [client], files of a certificate and its
   key, proves who the client is to a server that asks. *)
let start_tls c ctx ~host ~verify ?(name = verify) ~ca ?client () =
  match load_ssl () with
  | Error m -> Error m
  | Ok lib ->
    let sctx = c1 lib.ctx_new (c0 lib.client_method) in
    if sctx = 0 then Error ("TLS: " ^ tls_error lib)
    else begin
      (* TLS 1.2 at least: SSL_CTX_set_min_proto_version is SSL_CTX_ctrl 123. *)
      set 0 sctx; set 1 123; set 2 0x0303; set 3 0; ignore (run lib.ctx_ctrl 4 ());
      let path_call f p = set 0 sctx; texts.(1) <- p; set 2 0; let r = run f 3 ~mask:2 () in texts.(1) <- ""; r in
      let loaded =
        if not verify then true
        else
          match ca with
          | Some path -> path_call lib.load_ca path = 1
          | None ->
            ignore (c1 lib.default_paths sctx);
            (* Fedora and RHEL keep their authorities apart from OpenSSL's folder. *)
            if Sys.file_exists "/etc/pki/tls/certs/ca-bundle.crt" then
              ignore (path_call lib.load_ca "/etc/pki/tls/certs/ca-bundle.crt");
            ignore (c0 lib.clear);
            true
      in
      let path_call2 f p k = set 0 sctx; texts.(1) <- p; set 2 k; let r = run f 3 ~mask:2 () in texts.(1) <- ""; r in
      let own =
        match client with
        | None -> Ok ()
        | Some (cert, key) ->
          if path_call lib.use_chain cert <> 1 then Error ("TLS: can't read the certificate " ^ cert ^ ": " ^ tls_error lib)
          else if path_call2 lib.use_key key 1 <> 1 then Error ("TLS: can't read the key " ^ key ^ ": " ^ tls_error lib)
          else if c1 lib.check_key sctx <> 1 then Error ("TLS: the key " ^ key ^ " is not the certificate's")
          else Ok ()
      in
      if not loaded then (ignore (c1 lib.ctx_free sctx); Error ("TLS: can't read the authorities " ^ Option.value ca ~default:""))
      else if Result.is_error own then (ignore (c1 lib.ctx_free sctx); own)
      else begin
        if verify then ignore (c3 lib.set_verify sctx 1 0);
        let ssl = c1 lib.ssl_new sctx in
        ignore (c1 lib.ctx_free sctx);
        let mem = c0 lib.bio_mem in
        let incoming = c1 lib.bio_new mem and outgoing = c1 lib.bio_new mem in
        ignore (c3 lib.set_bio ssl incoming outgoing);
        let t = { lib; ssl; incoming; outgoing; buf = Bytes.create 16384 } in
        let with_text f n k v = texts.(k) <- v; let r = run f n ~mask:(1 lsl k) () in texts.(k) <- ""; r in
        (* The name the server is asked for, SNI: SSL_ctrl 55, never for an address. *)
        let is_address = match Unix.inet_addr_of_string host with _ -> true | exception Failure _ -> false in
        if not is_address then (set 0 ssl; set 1 55; set 2 0; ignore (with_text lib.ctrl 4 3 host));
        if verify && name then (set 0 ssl; ignore (with_text lib.set1_host 2 1 host));
        let rec shake () =
          ignore (c0 lib.clear);
          let r = c1 lib.connect ssl in
          drain c ctx t;
          if r = 1 then Ok ()
          else begin
            set 0 ssl; set 1 r;
            match run lib.get_error 2 () with
            | 2 -> feed c ctx t; shake ()
            | 3 -> shake ()
            | _ ->
              let v = c1 lib.verify_result ssl in
              let why = if v <> 0 then cstring (c1 lib.verify_string v) else tls_error lib in
              Error ("TLS: " ^ if why = "" then "the handshake failed" else why)
          end
        in
        match shake () with
        | Ok () -> c.tls <- Some t; Ok ()
        | Error m -> ignore (c1 lib.ssl_free ssl); Error m
        | exception e -> ignore (c1 lib.ssl_free ssl); raise e
      end
    end

(* The hash of the server's certificate, for SCRAM's channel binding tls-server-end-point (RFC 5929): that of its
   signature, SHA-256 for MD5 and SHA-1. *)
let server_end_point c =
  match c.tls with
  | None -> None
  | Some t ->
    let lib = t.lib in
    let cert = c1 lib.peer_cert t.ssl in
    if cert = 0 then None
    else begin
      let nid = c1 lib.sig_nid cert in
      let md_nid = Bytes.make 8 '\000' in
      set 0 nid; texts.(1) <- Bytes.unsafe_to_string md_nid; set 2 0;
      ignore (run lib.sig_algs 3 ~mask:2 ());
      texts.(1) <- "";
      let md =
        match Int32.to_int (Bytes.get_int32_le md_nid 0) with
        | 673 -> c0 lib.sha384
        | 674 -> c0 lib.sha512
        | _ -> c0 lib.sha256
      in
      let out = Bytes.make 64 '\000' and len = Bytes.make 8 '\000' in
      set 0 cert; set 1 md; texts.(2) <- Bytes.unsafe_to_string out; texts.(3) <- Bytes.unsafe_to_string len;
      let ok = run lib.cert_digest 4 ~mask:12 () = 1 in
      texts.(2) <- ""; texts.(3) <- "";
      ignore (c1 lib.cert_free cert);
      if ok then Some (Bytes.sub_string out 0 (Int32.to_int (Bytes.get_int32_le len 0))) else None
    end

let close c =
  if not c.dead then begin
    c.dead <- true;
    match c.tls with Some t -> ignore (c1 t.lib.shutdown t.ssl) | None -> ()
  end;
  (match c.tls with Some t -> ignore (c1 t.lib.ssl_free t.ssl); c.tls <- None | None -> ());
  (try Cesia_sys.Poll.forget c.poll c.fd with _ -> ());
  try Unix.close c.fd with Unix.Unix_error _ -> ()

(* [rsa_oaep pem data]: data sealed with the RSA public key of a PEM text, in OAEP with SHA-1 as RSA_PKCS1_OAEP_PADDING
   does, which MySQL's caching_sha2_password and sha256_password take without TLS. *)
let rsa_oaep pem data =
  let crypto =
    List.fold_left (fun h path -> if h <> 0 then h else dlopen path) 0 (Cesia_sys.C.candidates "crypto" (Some "3"))
  in
  if crypto = 0 then Error "RSA: no OpenSSL"
  else begin
    let f = dlsym crypto in
    let mem_buf = f "BIO_new_mem_buf" and read_key = f "PEM_read_bio_PUBKEY" and bio_free = f "BIO_free"
    and ctx_new = f "EVP_PKEY_CTX_new" and init = f "EVP_PKEY_encrypt_init" and padding = f "EVP_PKEY_CTX_set_rsa_padding"
    and encrypt = f "EVP_PKEY_encrypt" and ctx_free = f "EVP_PKEY_CTX_free" and key_free = f "EVP_PKEY_free" in
    texts.(0) <- pem; set 1 (String.length pem);
    let bio = run mem_buf 2 ~mask:1 () in
    texts.(0) <- "";
    let key = if bio = 0 then 0 else (let k = c3 read_key bio 0 0 in ignore (c1 bio_free bio); k) in
    if key = 0 then Error "RSA: the server's key can't be read"
    else begin
      let ctx = c2 ctx_new key 0 in
      let out = Bytes.make 1024 '\000' and size = Bytes.make 8 '\000' in
      Bytes.set_int64_le size 0 1024L;
      let ok =
        ctx <> 0 && c1 init ctx = 1 && c2 padding ctx 4 = 1
        && begin
          set 0 ctx; texts.(1) <- Bytes.unsafe_to_string out; texts.(2) <- Bytes.unsafe_to_string size; texts.(3) <- data;
          set 4 (String.length data);
          let r = run encrypt 5 ~mask:14 () in
          texts.(1) <- ""; texts.(2) <- ""; texts.(3) <- "";
          r = 1
        end
      in
      if ctx <> 0 then ignore (c1 ctx_free ctx);
      ignore (c1 key_free key);
      if ok then Ok (Bytes.sub_string out 0 (Int64.to_int (Bytes.get_int64_le size 0))) else Error "RSA: the password can't be sealed"
    end
  end
