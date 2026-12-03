(* MySQL's client/server protocol (https://dev.mysql.com/doc/dev/mysql-server/latest/PAGE_PROTOCOL.html), which MariaDB
   speaks too, written here: the handshake, TLS, the logins (caching_sha2_password with its full path over TLS or RSA,
   mysql_native_password, sha256_password), prepared statements cached per connection with the binary protocol, MariaDB's
   metadata cache, and the cancel of a running query by KILL QUERY. *)
open Cesia
open Types
module W = Wire

exception Server of int * string * string  (** an ERR packet: its number, its SQLSTATE and its message *)

(* Capabilities. *)
let long_password = 1
let found_rows = 2
let long_flag = 4
let connect_with_db = 8
let protocol_41 = 0x200
let ssl_flag = 0x800
let transactions = 0x2000
let secure_connection = 0x8000
let multi_results = 0x20000
let ps_multi_results = 0x40000
let plugin_auth = 0x80000
let connect_attrs = 0x100000
let lenenc_auth = 0x200000
let deprecate_eof = 0x1000000

(* MariaDB's own, past the 32 bits of MySQL's, said in the filler of the handshake. *)
let mariadb_extended_metadata = 1 lsl 3
let mariadb_cache_metadata = 1 lsl 4

type column = {
  cname : string;
  kind : int;  (** MYSQL_TYPE_ *)
  flags : int;
  length : int;
  charset : int;
  decimals : int;  (** the digits after the point, of a DECIMAL *)
  format : string;  (** MariaDB's extended type: json, uuid, inet6..., else "" *)
  whole : bool;
      (** a DECIMAL of scale 0, read as an Int, past 63 bits an Err as for any integer; any other DECIMAL is a Text,
          exact, whatever its value: a column's type never depends on a row *)
}

let whole_decimal ~kind ~decimals = (kind = 246 || kind = 0) && decimals = 0

type statement = {
  id : int;
  stext : string;
  nparams : int;
  mutable cols : column array;
  mutable keys : (keys, string) result option;
  mutable used : int;
}

type conn = {
  w : W.t;
  thread : int;  (** the connection id, for KILL QUERY *)
  mariadb : bool;
  caps : int;
  ext : int;  (** MariaDB's capabilities both sides have *)
  version : string;
  cache : (string, statement) Hashtbl.t;
  mutable last : statement option;
  mutable counter : int;
  mutable seq : int;
  mutable status : int;  (** the status flags of the last OK: 1 in a transaction *)
  mutable broken : bool;
}

let max_cache = 256

(* -- Packets -- *)

(* The payload of the next packet, its start in the buffer and its length; one of 16 MB or more comes whole. *)
let rec packet c ctx =
  let w = c.w in
  W.need w ctx 4;
  let b = w.rbuf in
  let len = Char.code (Bytes.get b w.rpos) lor (Char.code (Bytes.get b (w.rpos + 1)) lsl 8) lor (Char.code (Bytes.get b (w.rpos + 2)) lsl 16) in
  c.seq <- (Char.code (Bytes.get b (w.rpos + 3)) + 1) land 0xFF;
  W.need w ctx (4 + len);
  let at = w.rpos + 4 in
  w.rpos <- at + len;
  if len < 0xFFFFFF then at, len
  else begin
    (* The rest follows in packets of its own: joined in a fresh buffer. *)
    let whole = Buffer.create (2 * len) in
    Buffer.add_subbytes whole w.rbuf at len;
    let rec more () =
      let at, n = packet c ctx in
      Buffer.add_subbytes whole c.w.rbuf at n;
      if n = 0xFFFFFF then more ()
    in
    more ();
    let joined = Buffer.to_bytes whole in
    (* Read from a buffer of its own, which the next read replaces: as the buffer of the connection is. *)
    let rest = Bytes.sub w.rbuf w.rpos (w.rlen - w.rpos) in
    w.rbuf <- Bytes.cat joined rest;
    w.rlen <- Bytes.length joined + Bytes.length rest;
    w.rpos <- Bytes.length joined;
    0, Bytes.length joined
  end

let le16 b k = Bytes.get_uint16_le b k
let le24 b k = le16 b k lor (Char.code (Bytes.get b (k + 2)) lsl 16)
let le32 b k = Int32.to_int (Bytes.get_int32_le b k) land 0xFFFFFFFF

(* A length-encoded integer at k: its value and the position after it. *)
let lenenc b k =
  match Char.code (Bytes.get b k) with
  | n when n < 0xFB -> n, k + 1
  | 0xFC -> le16 b (k + 1), k + 3
  | 0xFD -> le24 b (k + 1), k + 4
  | 0xFE -> Int64.to_int (Bytes.get_int64_le b (k + 1)), k + 9
  | _ -> -1, k + 1

let lenenc_string b k =
  let n, k = lenenc b k in
  Bytes.sub_string b k n, k + n

let add_lenenc out n =
  if n < 0xFB then Buffer.add_char out (Char.unsafe_chr n)
  else if n < 0x10000 then (Buffer.add_char out '\xFC'; Buffer.add_uint16_le out n)
  else if n < 0x1000000 then (Buffer.add_char out '\xFD'; Buffer.add_uint16_le out (n land 0xFFFF); Buffer.add_uint8 out (n lsr 16))
  else (Buffer.add_char out '\xFE'; Buffer.add_int64_le out (Int64.of_int n))

let add_lenenc_string out s = add_lenenc out (String.length s); Buffer.add_string out s

(* A packet of a command: its sequence starts at 0. Payloads of 16 MB or more are cut. *)
let send_packet c ?(seq = c.seq) payload =
  let out = c.w.out in
  let n = String.length payload in
  let rec go at seq =
    let size = min 0xFFFFFF (n - at) in
    Buffer.add_uint16_le out (size land 0xFFFF);
    Buffer.add_uint8 out (size lsr 16);
    Buffer.add_uint8 out (seq land 0xFF);
    Buffer.add_substring out payload at size;
    if size = 0xFFFFFF then go (at + size) (seq + 1) else c.seq <- (seq + 1) land 0xFF
  in
  go 0 seq

let command c byte body = send_packet c ~seq:0 (String.make 1 (Char.chr byte) ^ body)

let error_of b at len =
  let code = le16 b (at + 1) in
  if len > 3 && Bytes.get b (at + 3) = '#' then code, Bytes.sub_string b (at + 4) 5, Bytes.sub_string b (at + 9) (len - 9)
  else code, "HY000", Bytes.sub_string b (at + 3) (len - 3)

let raise_error b at len = let n, s, m = error_of b at len in raise (Server (n, s, m))

(* An OK packet: rows changed, last id, status. *)
let ok_of b at =
  let changed, k = lenenc b (at + 1) in
  let last, k = lenenc b k in
  changed, last, le16 b k

(* -- Login -- *)

type login = { user : string; password : string option; database : string; tls : [ `Off | `Require | `Verify_ca | `Verify ]; ca : string option; client : (string * string) option; secure_local : bool }

let native_password password nonce =
  if password = "" then ""
  else
    let h1 = Hash.sha1 password in
    Hash.xor h1 (Hash.sha1 (nonce ^ Hash.sha1 h1))

let sha2_password password nonce =
  if password = "" then ""
  else
    let h1 = Hash.sha256 password in
    Hash.xor h1 (Hash.sha256 (Hash.sha256 (Hash.sha256 h1) ^ nonce))

let auth_data plugin password nonce =
  match plugin with
  | "mysql_native_password" -> Some (native_password password nonce)
  | "caching_sha2_password" -> Some (sha2_password password nonce)
  | "sha256_password" | "mysql_clear_password" -> Some ""
  | _ -> None

(* The password, XORed with the nonce and sealed with the server's RSA key in OAEP: the full login of
   caching_sha2_password and sha256_password without TLS. *)
let rsa_seal pem password nonce =
  match Wire.load_ssl () with
  | Error m -> Error m
  | Ok _ ->
    let clear = password ^ "\000" in
    let mixed = String.init (String.length clear) (fun k -> Char.unsafe_chr (Char.code clear.[k] lxor Char.code nonce.[k mod String.length nonce])) in
    Wire.rsa_oaep pem mixed

let handshake c ctx l ~host =
  let at, len = packet c ctx in
  let b = c.w.rbuf in
  if Bytes.get b at = '\xFF' then raise_error b at len;
  if Bytes.get b at <> '\x0A' then W.broken c.w "the server speaks no MySQL protocol this client knows";
  let version, k = let stop = Bytes.index_from b (at + 1) '\000' in Bytes.sub_string b (at + 1) (stop - at - 1), stop + 1 in
  let thread = le32 b k in
  let nonce1 = Bytes.sub_string b (k + 4) 8 in
  let k = k + 13 in
  let caps_low = le16 b k in
  let k = k + 2 in
  let caps_high = if k < at + len then le16 b (k + 3) else 0 in
  let server_caps = caps_low lor (caps_high lsl 16) in
  let nonce_len = if k + 5 < at + len then Char.code (Bytes.get b (k + 5)) else 0 in
  (* MariaDB says its own capabilities in the last 4 bytes of the filler, when it doesn't claim CLIENT_MYSQL (1). *)
  let mariadb = server_caps land 1 = 0 in
  let server_ext = if mariadb then le32 b (k + 12) else 0 in
  let k = k + 16 in
  let part2 = max 13 (nonce_len - 8) in
  let nonce2 = Bytes.sub_string b k (min part2 (at + len - k)) in
  let nonce = nonce1 ^ (if String.length nonce2 > 0 && nonce2.[String.length nonce2 - 1] = '\000' then String.sub nonce2 0 (String.length nonce2 - 1) else nonce2) in
  let k = k + part2 in
  let plugin = if k < at + len then (let stop = try Bytes.index_from b k '\000' with Not_found -> at + len in Bytes.sub_string b k (stop - k)) else "mysql_native_password" in
  let wanted =
    long_password lor found_rows lor long_flag lor connect_with_db lor protocol_41 lor transactions lor secure_connection
    lor multi_results lor ps_multi_results lor plugin_auth lor lenenc_auth lor deprecate_eof
  in
  if server_caps land protocol_41 = 0 then W.broken c.w "the server is older than MySQL 4.1";
  let caps = wanted land server_caps in
  let ext = (mariadb_extended_metadata lor mariadb_cache_metadata) land server_ext in
  let charset = if mariadb then 45 else 255 in
  let header caps =
    let h = Buffer.create 64 in
    Buffer.add_int32_le h (Int32.of_int caps);
    Buffer.add_int32_le h 0x1000000l;
    Buffer.add_uint8 h charset;
    Buffer.add_string h (String.make 19 '\000');
    Buffer.add_int32_le h (Int32.of_int (if mariadb then ext else 0));
    h
  in
  let caps =
    match l.tls with
    | `Off -> caps
    | `Require | `Verify_ca | `Verify ->
      if server_caps land ssl_flag = 0 then
        raise (Server (2026, "08001", "the server doesn't do TLS, which the URL asks for (sslmode=disable sends all in clear)"));
      let caps = caps lor ssl_flag in
      send_packet c (Buffer.contents (header caps));
      W.flush c.w ctx;
      (match W.start_tls c.w ctx ~host ~verify:(l.tls <> `Require) ~name:(l.tls = `Verify) ~ca:l.ca ?client:l.client () with
       | Ok () -> caps
       | Error m -> raise (Server (2026, "08001", m)))
  in
  let password = Option.value l.password ~default:"" in
  let plugin, auth =
    match auth_data plugin password nonce with
    | Some a -> plugin, a
    | None -> "caching_sha2_password", sha2_password password nonce
  in
  let h = header caps in
  Buffer.add_string h l.user;
  Buffer.add_char h '\000';
  add_lenenc_string h auth;
  Buffer.add_string h l.database;
  Buffer.add_char h '\000';
  Buffer.add_string h plugin;
  Buffer.add_char h '\000';
  send_packet c (Buffer.contents h);
  W.flush c.w ctx;
  let secure = c.w.tls <> None || l.secure_local in
  (* The server's answers, to OK: a switch to another login, more data of caching_sha2_password. *)
  (* A server switches the login once at most: a second switch, which would have the client answer for yet another
     method, as a weaker one, is refused. *)
  let rec answer ~switched plugin nonce =
    let at, len = packet c ctx in
    let b = c.w.rbuf in
    match Bytes.get b at with
    | '\x00' -> ()
    | '\xFF' -> raise_error b at len
    | '\xFE' when switched -> raise (Server (2061, "28000", "the server switched the login a second time: refused"))
    | '\xFE' ->
      let stop = Bytes.index_from b (at + 1) '\000' in
      let plugin = Bytes.sub_string b (at + 1) (stop - at - 1) in
      let nonce = Bytes.sub_string b (stop + 1) (max 0 (at + len - stop - 1)) in
      let nonce = if String.length nonce > 0 && nonce.[String.length nonce - 1] = '\000' then String.sub nonce 0 (String.length nonce - 1) else nonce in
      (match plugin with
       | "mysql_clear_password" when not secure -> raise (Server (2061, "28000", "the server asks for the password in clear, over a network without TLS: refused"))
       | "mysql_clear_password" -> send_packet c (password ^ "\000")
       | "sha256_password" when secure -> send_packet c (password ^ "\000")
       | "sha256_password" -> send_packet c "\001"
       | _ ->
         match auth_data plugin password nonce with
         | Some a -> send_packet c a
         | None -> raise (Server (2059, "28000", "the server asks for a login this client doesn't speak: " ^ plugin)));
      W.flush c.w ctx;
      answer ~switched:true plugin nonce
    | '\x01' when plugin = "caching_sha2_password" && len = 2 && Bytes.get b (at + 1) = '\x03' -> answer ~switched plugin nonce
    | '\x01' when plugin = "caching_sha2_password" && len = 2 && Bytes.get b (at + 1) = '\x04' ->
      (* The full login: the password in clear over TLS or this machine's socket, else sealed with the server's key. *)
      if secure then send_packet c (password ^ "\000") else send_packet c "\002";
      W.flush c.w ctx;
      answer ~switched plugin nonce
    | '\x01' ->
      (* The server's public key in PEM, asked for. *)
      let pem = Bytes.sub_string b (at + 1) (len - 1) in
      (match rsa_seal pem password nonce with
       | Ok sealed -> send_packet c sealed
       | Error m -> raise (Server (2061, "28000", m)));
      W.flush c.w ctx;
      answer ~switched plugin nonce
    | _ -> W.broken c.w "the server answered the login out of turn"
  in
  answer ~switched:false plugin nonce;
  { c with thread; mariadb; caps; ext; version }

let connect ctx (w : W.t) ~host l =
  let c =
    { w; thread = 0; mariadb = false; caps = 0; ext = 0; version = ""; cache = Hashtbl.create 16; last = None; counter = 0;
      seq = 0; status = 0; broken = false }
  in
  handshake c ctx l ~host

(* -- Commands -- *)

(* Reads an OK, or raises its error. *)
let expect_ok c ctx =
  let at, len = packet c ctx in
  let b = c.w.rbuf in
  match Bytes.get b at with
  | '\x00' | '\xFE' -> let changed, last, status = ok_of b at in c.status <- status; changed, last
  | '\xFF' -> raise_error b at len
  | _ -> W.broken c.w "the server answered out of turn"

(* A column definition (ColumnDefinition41), with MariaDB's extended type when it sends one. *)
let column c b at =
  let skip k = let n, k = lenenc b k in k + n in
  let k = skip (skip (skip (skip at))) in
  let name, k = lenenc_string b k in
  let k = skip k in
  let k, format =
    if c.ext land mariadb_extended_metadata <> 0 then begin
      let n, k = lenenc b k in
      let stop = k + n in
      let rec go k f = if k >= stop then f else let typ = Char.code (Bytes.get b k) in let v, k = lenenc_string b (k + 1) in go k (if typ = 1 then v else f) in
      stop, go k ""
    end
    else k, ""
  in
  let k = k + 1 in
  let length = le32 b (k + 2) and kind = Char.code (Bytes.get b (k + 6)) and flags = le16 b (k + 7)
  and decimals = Char.code (Bytes.get b (k + 9)) in
  { cname = name; charset = le16 b k; length; kind; flags; decimals; format; whole = whole_decimal ~kind ~decimals }

let columns c ctx n = Array.init n (fun _ -> let at, _ = packet c ctx in column c c.w.rbuf at)

(* The columns of a result set, after its first packet at [at]: read, or those of [known] when MariaDB, which caches
   them, says they didn't change and sends none (MARIADB_CLIENT_CACHE_METADATA: a byte after the count). *)
let result_columns c ctx b at known =
  let ncols, k = lenenc b at in
  if c.ext land mariadb_cache_metadata <> 0 && Bytes.get b k = '\000' then known
  else begin
    let cols = columns c ctx ncols in
    if c.caps land deprecate_eof = 0 then ignore (packet c ctx);
    cols
  end

(* A statement kept: the least recently used half goes when the cache is full, closed on the server with the next command. *)
let remember c text s =
  if Hashtbl.length c.cache >= max_cache then begin
    let all = List.sort (fun a b -> compare a.used b.used) (Hashtbl.fold (fun _ s acc -> s :: acc) c.cache []) in
    List.iteri
      (fun k s ->
         if k < max_cache / 2 then begin
           Hashtbl.remove c.cache s.stext;
           let body = Buffer.create 4 in
           Buffer.add_int32_le body (Int32.of_int s.id);
           command c 0x19 (Buffer.contents body)
         end)
      all;
    c.last <- None
  end;
  Hashtbl.replace c.cache text s

(* Prepares statements, each once: their COM_STMT_PREPAREs sent together, so that any number of them take one round trip,
   then the answer of each. The first error, once all were read; the others are kept. *)
let prepare_many c ctx texts =
  let checked text =
    if String.contains text '\000' then raise (Server (0, "statements", (Messages.sql_zero_byte "a statement").text));
    match Lex.one ~mysql:true text with Ok t -> t | Error _ -> raise (Server (0, "statements", Messages.sql_statements.text))
  in
  let ones = List.map (fun text -> text, checked text) texts in
  List.iter (fun (_, one) -> command c 0x16 one) ones;
  W.flush c.w ctx;
  let error = ref None in
  let made =
    List.filter_map
      (fun (text, _) ->
         let at, len = packet c ctx in
         let b = c.w.rbuf in
         if Bytes.get b at = '\xFF' then begin
           if !error = None then error := Some (error_of b at len);
           None
         end
         else begin
           let id = le32 b (at + 1) and ncols = le16 b (at + 5) and nparams = le16 b (at + 7) in
           if nparams > 0 then ignore (columns c ctx nparams);
           if nparams > 0 && c.caps land deprecate_eof = 0 then ignore (packet c ctx);
           let cols = columns c ctx ncols in
           if ncols > 0 && c.caps land deprecate_eof = 0 then ignore (packet c ctx);
           let s = { id; stext = text; nparams; cols; keys = None; used = c.counter } in
           remember c text s;
           Some s
         end)
      ones
  in
  match !error with Some (n, st, m) -> raise (Server (n, st, m)) | None -> made

let prepare c ctx text = match prepare_many c ctx [ text ] with [ s ] -> s | _ -> W.broken c.w "a statement was not prepared"

let statement c ctx text =
  match c.last with
  | Some s when s.stext == text -> s
  | _ ->
    let s = match Hashtbl.find_opt c.cache text with Some s -> s | None -> prepare c ctx text in
    c.counter <- c.counter + 1;
    s.used <- c.counter;
    c.last <- Some s;
    s

exception Convert of int

(* Whether execute_body writes each value as it is, without Convert: checked for every row of a batch before any of it
   goes out, so that a batch whose values std/sql must convert first leaves nothing half sent on the connection. *)
let plain_params (params : t array) =
  Array.iteri (fun k (v : t) -> match v with Missing | Int _ | Float _ | True | False | Text _ -> () | _ -> raise (Convert k)) params

(* COM_STMT_EXECUTE: the statement, no cursor, one iteration, the NULLs, the types sent each time, the values. *)
(* The parameters a statement takes, before anything of a run goes out. *)
let counted s (params : t array) =
  let n = Array.length params in
  if n <> s.nparams then raise (Server (1210, "07001", Printf.sprintf "the statement takes %d parameters, %d were given" s.nparams n))

let execute_body s (params : t array) =
  counted s params;
  let n = Array.length params in
  let b = Buffer.create (16 + (n * 12)) in
  Buffer.add_char b '\x17';
  Buffer.add_int32_le b (Int32.of_int s.id);
  Buffer.add_char b '\000';
  Buffer.add_int32_le b 1l;
  if n > 0 then begin
    let nulls = Bytes.make ((n + 7) / 8) '\000' in
    Array.iteri (fun k v -> if v = Missing then Bytes.set nulls (k / 8) (Char.chr (Char.code (Bytes.get nulls (k / 8)) lor (1 lsl (k mod 8))))) params;
    Buffer.add_bytes b nulls;
    Buffer.add_char b '\001';
    Array.iteri
      (fun k (v : t) ->
         let typ =
           match v with
           | Missing -> 6
           | Int _ -> 8
           | Float _ -> 5
           | True | False -> 1
           | Text _ -> 253
           | _ -> raise (Convert k)
         in
         Buffer.add_uint8 b typ;
         Buffer.add_uint8 b 0)
      params;
    Array.iter
      (fun (v : t) ->
         match v with
         | Int i -> Buffer.add_int64_le b (Int64.of_int i)
         | Float x -> Buffer.add_int64_le b (Int64.bits_of_float x)
         | True -> Buffer.add_uint8 b 1
         | False -> Buffer.add_uint8 b 0
         | Text s -> add_lenenc_string b s
         | _ -> ())
      params
  end;
  Buffer.contents b

(* -- Values -- *)

exception Too_big of string

let date_maker = Pg.date_maker
let json_parse = Pg.json_parse

let is_bool col = (col.kind = 1 && col.length = 1) || (col.kind = 16 && col.length = 1)

(* The position after a binary cell at k, whose value isn't read: an integer past 63 bits, whose row still goes on. *)
let skip col b k =
  match col.kind with
  | 1 -> k + 1
  | 2 | 13 -> k + 2
  | 3 | 9 | 4 -> k + 4
  | 8 | 5 -> k + 8
  | 7 | 10 | 12 | 11 -> k + 1 + Char.code (Bytes.get b k)
  | _ -> let n, p = lenenc b k in p + n

(* A binary cell at k of a column: its value and the position after it. *)
let binary ctx col b k =
  let unsigned = col.flags land 32 <> 0 in
  match col.kind with
  | 1 ->
    let x = Char.code (Bytes.get b k) in
    (if is_bool col then (if x <> 0 then True else False) else Int (if unsigned || x < 128 then x else x - 256)), k + 1
  | 2 | 13 -> let x = le16 b k in Int (if unsigned || x < 0x8000 then x else x - 0x10000), k + 2
  | 3 | 9 -> let x = le32 b k in Int (if unsigned || x < 0x80000000 then x else x - 0x100000000), k + 4
  | 8 ->
    let x = Bytes.get_int64_le b k in
    let i = Int64.to_int x in
    if (unsigned && Int64.compare x 0L < 0) || Int64.of_int i <> x then raise (Too_big col.cname);
    Int i, k + 8
  | 4 -> Float (Int32.float_of_bits (Bytes.get_int32_le b k)), k + 4
  | 5 -> Float (Int64.float_of_bits (Bytes.get_int64_le b k)), k + 8
  | 7 | 10 | 12 ->
    let n = Char.code (Bytes.get b k) in
    let p = k + 1 in
    let y = if n >= 4 then le16 b p else 0 and m = if n >= 4 then Char.code (Bytes.get b (p + 2)) else 0
    and d = if n >= 4 then Char.code (Bytes.get b (p + 3)) else 0 in
    let h = if n >= 7 then Char.code (Bytes.get b (p + 4)) else 0 and mi = if n >= 7 then Char.code (Bytes.get b (p + 5)) else 0
    and s = if n >= 7 then Char.code (Bytes.get b (p + 6)) else 0 in
    let micro = if n >= 11 then le32 b (p + 7) else 0 in
    (if y = 0 && m = 0 then Text "0000-00-00" else !date_maker y m d h mi (if micro = 0 then Int s else Float (float_of_int s +. (float_of_int micro /. 1e6)))), p + n
  | 11 ->
    let n = Char.code (Bytes.get b k) in
    let p = k + 1 in
    let text =
      if n = 0 then "00:00:00"
      else begin
        let neg = Bytes.get b p <> '\000' and days = le32 b (p + 1) in
        let h = (days * 24) + Char.code (Bytes.get b (p + 5)) in
        let base = Printf.sprintf "%s%02d:%02d:%02d" (if neg then "-" else "") h (Char.code (Bytes.get b (p + 6))) (Char.code (Bytes.get b (p + 7))) in
        if n >= 12 then Printf.sprintf "%s.%06d" base (le32 b (p + 8)) else base
      end
    in
    Text text, p + n
  | 16 when is_bool col ->
    let n, p = lenenc b k in
    (if n > 0 && Bytes.get b p <> '\000' then True else False), p + n
  | _ ->
    let n, p = lenenc b k in
    let s = Bytes.sub_string b p n in
    (if col.kind = 245 || col.format = "json" then !json_parse ctx s
     else if col.whole then (match int_of_string_opt s with Some i -> Int i | None -> raise (Too_big col.cname))
     else Text s), p + n

(* The rows of a binary result set, each cell to [add], to its final OK: the status. *)
let binary_rows ctx c cols ~add =
  let n = Array.length cols in
  let too_big = ref None in
  let rec go () =
    let at, len = packet c ctx in
    let b = c.w.rbuf in
    match Bytes.get b at with
    | '\xFE' when len < 0xFFFFFF -> let _, _, status = ok_of b at in c.status <- status
    | '\xFF' -> raise_error b at len
    | _ ->
      let nulls = at + 1 in
      let k = ref (nulls + ((n + 9) / 8)) in
      for j = 0 to n - 1 do
        let bit = j + 2 in
        if Char.code (Bytes.get b (nulls + (bit / 8))) land (1 lsl (bit mod 8)) <> 0 then add Missing
        else begin
          match binary ctx cols.(j) b !k with
          | v, next -> add v; k := next
          | exception Too_big name -> if !too_big = None then too_big := Some name; add Missing; k := skip cols.(j) b !k
        end
      done;
      go ()
  in
  go ();
  match !too_big with Some name -> raise (Server (1264, "22003", "the integer of " ^ name ^ " is past 63 bits")) | None -> ()

(* Runs a prepared statement: its rows' cells to [add]; the rows changed and the last id. *)
let execute c ctx text params ~add =
  let s = statement c ctx text in
  send_packet c ~seq:0 (execute_body s params);
  W.flush c.w ctx;
  let at, len = packet c ctx in
  let b = c.w.rbuf in
  match Bytes.get b at with
  | '\x00' -> let changed, last, status = ok_of b at in c.status <- status; s, changed, last
  | '\xFF' -> raise_error b at len
  | _ ->
    let cols = result_columns c ctx b at s.cols in
    if Array.length cols <> Array.length s.cols || Array.exists2 (fun a b -> a.cname <> b.cname) cols s.cols then s.keys <- None;
    s.cols <- cols;
    binary_rows ctx c cols ~add;
    s, 0, 0

(* Reads the answer of a COM_QUERY to its end: each result of a multi-statement, rows dropped; raises the first error. *)
let read_simple c ctx =
  let rec drain () =
    let at, len = packet c ctx in
    let b = c.w.rbuf in
    match Bytes.get b at with
    | '\x00' -> let _, _, status = ok_of b at in c.status <- status; if status land 8 <> 0 then drain ()
    | '\xFF' -> raise_error b at len
    | _ ->
      ignore (result_columns c ctx b at [||]);
      let rec rows () =
        let at, len = packet c ctx in
        let b = c.w.rbuf in
        match Bytes.get b at with
        | '\xFE' when len < 0xFFFFFF -> let _, _, status = ok_of b at in c.status <- status; if status land 8 <> 0 then drain ()
        | '\xFF' -> raise_error b at len
        | _ -> rows ()
      in
      rows ()
  in
  drain ()

let simple c ctx text =
  command c 0x03 text;
  W.flush c.w ctx;
  read_simple c ctx

(* Statements without parameters sent at once, their answers read after: one round trip. The first error, once all are
   read, so the connection stays in step. *)
let simples c ctx texts =
  List.iter (fun t -> command c 0x03 t) texts;
  W.flush c.w ctx;
  let first = ref None in
  List.iter (fun _ -> match read_simple c ctx with () -> () | exception (Server _ as e) -> if !first = None then first := Some e) texts;
  Option.iter raise !first

(* Reads the answer of the command under way to its end, whatever it is: after a cancel, to be in step again. *)
let drain_answer c ctx =
  let at, len = packet c ctx in
  let b = c.w.rbuf in
  match Bytes.get b at with
  | '\x00' -> let _, _, status = ok_of b at in c.status <- status
  | '\xFF' -> ignore len
  | _ ->
    ignore (result_columns c ctx b at [||]);
    let rec rows () =
      let at, len = packet c ctx in
      let b = c.w.rbuf in
      match Bytes.get b at with
      | '\xFE' when len < 0xFFFFFF -> let _, _, status = ok_of b at in c.status <- status
      | '\xFF' -> ()
      | _ -> rows ()
    in
    rows ()

(* -- What std/sql adds -- *)

(* Several statements, never with parameters: multi-statements turned on for this call only, so no value glued into a
   statement elsewhere can carry a second one. *)
let script ctx c text =
  match Lex.one ~mysql:true text with
  | Ok one -> simple c ctx one
  | Error _ ->
    (* Multi-statements on, the text, off again: sent at once, read after, so it costs one round trip. A statement that
       fails stops the text there; the option goes off all the same. *)
    command c 0x1B "\000\000";
    command c 0x03 text;
    command c 0x1B "\001\000";
    W.flush c.w ctx;
    ignore (expect_ok c ctx);
    let r = match read_simple c ctx with () -> None | exception (Server _ as e) -> Some e in
    ignore (expect_ok c ctx);
    Option.iter raise r

(* Pipeline: different statements, all or none, sent one after another without waiting, their answers read after; those
   not prepared yet are prepared first, together, in one more round trip. Outside a transaction it opens one; inside, a
   savepoint undoes what a failure left. MySQL runs the statements after a failure too, inside it, before the rollback.
   The statements, the cells of each one's rows, the rows each changed (or read) and its last id, in order. *)
let steps ctx c (texts : string array) (params : t array array) =
  Array.iter plain_params params;
  let fresh = ref [] in
  Array.iter
    (fun text ->
       match Hashtbl.find_opt c.cache text with
       | Some s -> c.counter <- c.counter + 1; s.used <- c.counter
       | None -> if not (List.mem text !fresh) then fresh := text :: !fresh)
    texts;
  if !fresh <> [] then ignore (prepare_many c ctx (List.rev !fresh));
  let ss = Array.map (fun text -> statement c ctx text) texts in
  let bodies = Array.mapi (fun k s -> execute_body s params.(k)) ss in
  let inside = c.status land 1 <> 0 in
  command c 0x03 (if inside then "savepoint cesia_pipeline" else "start transaction");
  let changes = Array.make (Array.length ss) 0 and lasts = Array.make (Array.length ss) 0 and error = ref None in
  let cells = Array.init (Array.length ss) (fun _ -> Vec.create ()) in
  let add k v = Vec.add_last cells.(k) v in
  let answer k =
    let at, len = packet c ctx in
    let b = c.w.rbuf in
    match Bytes.get b at with
    | '\x00' -> let changed, last, status = ok_of b at in c.status <- status; changes.(k) <- changed; lasts.(k) <- last
    | '\xFF' -> if !error = None then error := Some (error_of b at len)
    | _ ->
      let s = ss.(k) in
      let cols = result_columns c ctx b at s.cols in
      if Array.length cols <> Array.length s.cols || Array.exists2 (fun a b -> a.cname <> b.cname) cols s.cols then s.keys <- None;
      s.cols <- cols;
      let n = ref 0 in
      (match binary_rows ctx c cols ~add:(fun v -> incr n; add k v) with
       | () -> changes.(k) <- !n / max 1 (Array.length cols)
       | exception Server (n, st, m) -> if !error = None then error := Some (n, st, m))
  in
  W.flush c.w ctx;
  (match read_simple c ctx with
   | () ->
     (* Answers read every 256 statements or 64 kB, so that neither side's buffers fill. *)
     let first = ref 0 in
     let read_to k = for j = !first to k do answer j done; first := k + 1 in
     Array.iteri
       (fun k body ->
          send_packet c ~seq:0 body;
          if Buffer.length c.w.out > 65536 || k - !first >= 255 then (W.flush c.w ctx; read_to k))
       bodies;
     W.flush c.w ctx;
     read_to (Array.length bodies - 1)
   | exception Server (n, st, m) -> error := Some (n, st, m));
  match !error with
  | Some (n, st, m) ->
    (try simple c ctx (if inside then "rollback to savepoint cesia_pipeline" else "rollback") with Server _ -> ());
    raise (Server (n, st, m))
  | None ->
    simple c ctx (if inside then "release savepoint cesia_pipeline" else "commit");
    ss, cells, changes, lasts

(* A stream: the statement run, its columns read; the rows come by fetch. *)
let start ctx c text params =
  let s = statement c ctx text in
  send_packet c ~seq:0 (execute_body s params);
  W.flush c.w ctx;
  let at, len = packet c ctx in
  let b = c.w.rbuf in
  match Bytes.get b at with
  | '\x00' -> let _, _, status = ok_of b at in c.status <- status; s, [||]
  | '\xFF' -> raise_error b at len
  | _ ->
    let cols = result_columns c ctx b at s.cols in
    s, cols

(* Up to n rows of a stream: whether it ended, the rows changed and the last id (of a statement without rows). *)
let fetch ctx c cols n ~add =
  if Array.length cols = 0 then true, 0, 0
  else begin
    let width = Array.length cols in
    let count = ref 0 and finished = ref false in
    let too_big = ref None in
    while not !finished && !count < n do
      let at, len = packet c ctx in
      let b = c.w.rbuf in
      match Bytes.get b at with
      | '\xFE' when len < 0xFFFFFF -> let _, _, status = ok_of b at in c.status <- status; finished := true
      | '\xFF' -> finished := true; raise_error b at len
      | _ ->
        let nulls = at + 1 in
        let k = ref (nulls + ((width + 9) / 8)) in
        for j = 0 to width - 1 do
          let bit = j + 2 in
          if Char.code (Bytes.get b (nulls + (bit / 8))) land (1 lsl (bit mod 8)) <> 0 then add Missing
          else
            match binary ctx cols.(j) b !k with
            | v, next -> add v; k := next
            | exception Too_big name -> if !too_big = None then too_big := Some name; add Missing; k := skip cols.(j) b !k
        done;
        incr count
    done;
    (match !too_big with Some name -> raise (Server (1264, "22003", "the integer of " ^ name ^ " is past 63 bits")) | None -> ());
    !finished, 0, 0
  end

(* The rest of a stream closed early: read and dropped. *)
let drain_rows ctx c cols =
  if Array.length cols > 0 then
    let rec go () =
      let at, len = packet c ctx in
      match Bytes.get c.w.rbuf at with
      | '\xFE' when len < 0xFFFFFF -> let _, _, status = ok_of c.w.rbuf at in c.status <- status
      | '\xFF' -> ()
      | _ -> go ()
    in
    go ()

let quit c ctx =
  (try command c 0x01 ""; W.flush c.w ctx with _ -> ());
  W.close c.w
