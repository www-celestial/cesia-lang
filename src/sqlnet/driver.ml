(* What std/sql asks of a server, the same for PostgreSQL and MySQL: the URL read, connections opened with their deadline,
   a pool of them, each call run with the statement timeout of the pool and cancelled past it, the server's errors made
   one set of codes. *)
open Cesia
open Types
module W = Wire

type kind = Postgres | Mysql

type config = {
  kind : kind;
  host : string;
  port : int;
  socket : string option;  (** a Unix socket: PostgreSQL's folder with .s.PGSQL.PORT, MySQL's file *)
  user : string;
  password : string option;
  database : string;
  tls : [ `Off | `Require | `Verify_ca | `Verify ];
  ca : string option;
  client : (string * string) option;  (** the files of a certificate and its key, which prove who the client is *)
  app : string;
  connect_timeout : float;
  timeout : float option;  (** of a statement *)
}

(* An error for std/sql: its code, its message, the constraint it names if any. *)
exception Failed of string * string * string option

let fail code message = raise (Failed (code, message, None))

(* -- The URL -- *)

let decode s =
  let n = String.length s and b = Buffer.create (String.length s) in
  let hex c = match c with '0' .. '9' -> Some (Char.code c - 48) | 'a' .. 'f' -> Some (Char.code c - 87) | 'A' .. 'F' -> Some (Char.code c - 55) | _ -> None in
  let rec go k =
    if k < n then
      if s.[k] = '%' && k + 2 < n then
        match hex s.[k + 1], hex s.[k + 2] with
        | Some h, Some l -> Buffer.add_char b (Char.chr ((h * 16) + l)); go (k + 3)
        | _ -> fail "url" "A % in the URL is followed by two hexadecimal digits, as %40 for @."
      else if s.[k] = '%' then fail "url" "A % in the URL is followed by two hexadecimal digits, as %40 for @."
      else (Buffer.add_char b s.[k]; go (k + 1))
  in
  go 0;
  Buffer.contents b

let is_loopback host =
  host = "localhost" || host = "::1" || String.starts_with ~prefix:"127." host

let parse_url url =
  let kind, rest =
    match String.index_opt url ':' with
    | Some k when String.length url > k + 2 && String.sub url k 3 = "://" ->
      (match String.sub url 0 k with
       | "postgres" | "postgresql" -> Postgres, String.sub url (k + 3) (String.length url - k - 3)
       | "mysql" -> Mysql, String.sub url (k + 3) (String.length url - k - 3)
       | s -> fail "url" ("No database for " ^ s ^ "://: postgres:// or mysql://."))
    | _ -> fail "url" "A URL of a server is postgres://USER:PASSWORD@HOST:PORT/DATABASE or mysql://..."
  in
  if String.exists (fun c -> c = '\000' || c = ' ' || c = '\n') rest then fail "url" "The URL holds a space or a control byte: write it %20.";
  let rest, query = match String.index_opt rest '?' with Some k -> String.sub rest 0 k, String.sub rest (k + 1) (String.length rest - k - 1) | None -> rest, "" in
  let authority, path = match String.index_opt rest '/' with Some k -> String.sub rest 0 k, String.sub rest (k + 1) (String.length rest - k - 1) | None -> rest, "" in
  let userinfo, hostport = match String.rindex_opt authority '@' with Some k -> Some (String.sub authority 0 k), String.sub authority (k + 1) (String.length authority - k - 1) | None -> None, authority in
  let user, password =
    match userinfo with
    | None -> fail "url" "The URL names no user: postgres://USER:PASSWORD@HOST/DATABASE."
    | Some u ->
      (match String.index_opt u ':' with
       | Some k -> decode (String.sub u 0 k), Some (decode (String.sub u (k + 1) (String.length u - k - 1)))
       | None -> decode u, None)
  in
  if user = "" then fail "url" "The URL names no user: postgres://USER:PASSWORD@HOST/DATABASE.";
  let host, port =
    if String.length hostport > 0 && hostport.[0] = '[' then
      match String.index_opt hostport ']' with
      | Some k ->
        let h = String.sub hostport 1 (k - 1) and p = String.sub hostport (k + 1) (String.length hostport - k - 1) in
        h, if p = "" then None else if p.[0] = ':' then Some (String.sub p 1 (String.length p - 1)) else fail "url" "After ] comes :PORT."
      | None -> fail "url" "An IPv6 address is written in brackets: [::1]:5432."
    else
      match String.rindex_opt hostport ':' with
      | Some k -> String.sub hostport 0 k, Some (String.sub hostport (k + 1) (String.length hostport - k - 1))
      | None -> hostport, None
  in
  let host = if host = "" then "localhost" else decode host in
  let default_port = match kind with Postgres -> 5432 | Mysql -> 3306 in
  let port =
    match port with
    | None -> default_port
    | Some p -> (match int_of_string_opt p with Some n when n > 0 && n < 65536 -> n | _ -> fail "url" ("Not a port: " ^ p ^ "."))
  in
  let database = decode path in
  let params =
    if query = "" then []
    else
      List.map
        (fun kv ->
           match String.index_opt kv '=' with
           | Some k -> String.sub kv 0 k, decode (String.sub kv (k + 1) (String.length kv - k - 1))
           | None -> fail "url" ("An option of the URL is NAME=VALUE: " ^ kv ^ "."))
        (String.split_on_char '&' query)
  in
  let known = match kind with Postgres -> [ "sslmode"; "sslrootcert"; "sslcert"; "sslkey"; "connect_timeout"; "timeout"; "application_name"; "host" ] | Mysql -> [ "sslmode"; "sslrootcert"; "sslcert"; "sslkey"; "connect_timeout"; "timeout"; "socket" ] in
  List.iter (fun (k, _) -> if not (List.mem k known) then fail "url" ("The URL's option " ^ k ^ " is none of " ^ String.concat ", " known ^ ".")) params;
  let get k = List.assoc_opt k params in
  let socket =
    match kind, get "host", get "socket" with
    | Postgres, Some dir, _ when String.length dir > 0 && dir.[0] = '/' -> Some (Printf.sprintf "%s/.s.PGSQL.%d" dir port)
    | Postgres, Some h, _ -> fail "url" ("host= is the folder of PostgreSQL's socket, from /: " ^ h ^ ".")
    | Mysql, _, Some file when String.length file > 0 && file.[0] = '/' -> Some file
    | Mysql, _, Some f -> fail "url" ("socket= is the path of MySQL's socket, from /: " ^ f ^ ".")
    | _ -> None
  in
  let tls =
    match get "sslmode" with
    | Some "disable" -> `Off
    | Some "require" -> `Require
    | Some "verify-ca" -> `Verify_ca
    | Some "verify-full" -> `Verify
    | Some m -> fail "url" ("sslmode is disable, require, verify-ca or verify-full, not " ^ m ^ ".")
    | None -> if socket <> None || is_loopback host then `Off else `Verify
  in
  let client =
    match get "sslcert", get "sslkey" with
    | None, None -> None
    | Some c, Some k -> Some (c, k)
    | _ -> fail "url" "sslcert and sslkey go together: the certificate of the client, and its key."
  in
  if client <> None && tls = `Off then fail "url" "sslcert is a certificate for TLS, which sslmode=disable turns off.";
  let connect_timeout =
    match get "connect_timeout" with
    | None -> 10.
    | Some s -> (match float_of_string_opt s with Some x when x > 0. && x <= 3600. -> x | _ -> fail "url" ("connect_timeout is a number of seconds: " ^ s ^ "."))
  in
  (* A statement still running after timeout seconds is cancelled on the server. *)
  let timeout =
    match get "timeout" with
    | None -> None
    | Some s -> (match float_of_string_opt s with Some x when x > 0. && x <= 86400. -> Some x | _ -> fail "url" ("timeout is a number of seconds: " ^ s ^ "."))
  in
  { kind; host; port; socket; user; password; database = (if database = "" && kind = Postgres then user else database); tls;
    ca = get "sslrootcert"; client; app = Option.value (get "application_name") ~default:"cesia"; connect_timeout; timeout }

(* -- Errors -- *)

(* MySQL's numbers made PostgreSQL's codes, which std/sql gives for all: an app retries the same way on each. *)
let mysql_codes =
  [ 1062, "23505"; 1586, "23505"; 1169, "23505"; 1451, "23503"; 1452, "23503"; 1216, "23503"; 1217, "23503";
    1048, "23502"; 1364, "23502"; 1263, "23502"; 3819, "23514"; 4025, "23514"; 1213, "40P01"; 1205, "55P03";
    1020, "40001"; 1264, "22003"; 1690, "22003"; 1406, "22001"; 1146, "42P01"; 1054, "42703"; 1064, "42601";
    1149, "42601"; 1045, "28P01"; 1044, "42501"; 1142, "42501"; 1049, "3D000"; 3024, "57014"; 1969, "57014";
    1317, "57014"; 2013, "08006"; 2006, "08006"; 1050, "42P07"; 1051, "42P01"; 1366, "22P02"; 1292, "22007";
    1265, "22001"; 1792, "25006"; 1290, "25006"; 1180, "40000"; 1181, "40000"; 1105, "XX000"; 1210, "07001" ]

(* The constraint that MySQL names in its message: for key 'users.email', or for MariaDB 'email'; a foreign key's
   CONSTRAINT `fk` . *)
let mysql_constraint message =
  let between a b start = match Native.find_from message a start with
    | -1 -> None
    | k -> let s = k + String.length a in (match String.index_from_opt message s b with Some e -> Some (String.sub message s (e - s)) | None -> None)
  in
  match between "for key '" '\'' 0 with
  | Some k -> Some (match String.rindex_opt k '.' with Some d -> String.sub k (d + 1) (String.length k - d - 1) | None -> k)
  | None -> between "CONSTRAINT `" '`' 0

let of_pg fields =
  let get k = List.assoc_opt k fields in
  let code = Option.value (get "C") ~default:"XX000" and message = Option.value (get "M") ~default:"" in
  let message = match get "D" with Some d when code <> "23505" -> message ^ " (" ^ d ^ ")" | _ -> message in
  Failed (code, message, get "n")

let of_mysql n state message =
  let code = match List.assoc_opt n mysql_codes with Some c -> c | None -> if state = "HY000" || state = "" then "mysql-" ^ string_of_int n else state in
  Failed (code, message, if String.starts_with ~prefix:"23" code then mysql_constraint message else None)

(* -- Connections -- *)

type backend = P of Pg.conn | M of My.conn

type conn = {
  id : int;
  cfg : config;
  b : backend;
  w : W.t;
  mutable broken : bool;
  mutable closed : bool;
  mutable cursor : bool;  (** a stream is open on it *)
  mutable pending : (bool * string) option;
      (** a transaction that std/sql began and that no statement used yet: for reads only or not, and its isolation level,
          "" for the server's; it goes out with its first statement *)
}

let wire = function P c -> c.Pg.w | M c -> c.My.w

(* -- Transactions -- *)

(* The texts that begin the transaction std/sql asked, which then counts as begun. A transaction begins at its first
   statement, so that a "set transaction isolation level" before it can still set its isolation, which MySQL wants before
   START TRANSACTION, and so that PostgreSQL's BEGIN goes in the round trip of that statement. *)
let lead c =
  match c.pending with
  | None -> []
  | Some (read, level) ->
    c.pending <- None;
    (match c.b with
     | P _ -> [ "begin" ^ (if level = "" then "" else " isolation level " ^ level) ^ if read then " read only" else "" ]
     | M _ ->
       (if level = "" then [] else [ "set transaction isolation level " ^ level ])
       @ [ (if read then "start transaction read only" else "start transaction") ])

(* The transaction begun before a statement that can't carry its start: one round trip. *)
let begun ctx c =
  match lead c with
  | [] -> ()
  | l -> (match c.b with P p -> Pg.simple p ctx (String.concat "; " l) | M m -> My.simples m ctx l)

let network () =
  match !Cesia_sys.Net.current with Some n -> n | None -> fail "08001" "This program has no network."

(* A socket to the server: TCP checked by net=HOST:PORT, a Unix socket by write= on its path. *)
let dial ctx cfg =
  let net = network () in
  let poll = Cesia_sys.Net.poll net in
  match cfg.socket with
  | Some path ->
    Runtime.check_perm ctx Write (Some path);
    let fd = Unix.socket ~cloexec:true Unix.PF_UNIX Unix.SOCK_STREAM 0 in
    Unix.set_nonblock fd;
    (match Unix.connect fd (Unix.ADDR_UNIX path) with
     | () -> W.create poll fd
     | exception Unix.Unix_error ((Unix.EINPROGRESS | Unix.EAGAIN), _, _) ->
       let w = W.create poll fd in
       W.wait w ctx ~write:true;
       (match Unix.getsockopt_error fd with None -> w | Some e -> W.close w; fail "08001" ("Can't connect to " ^ path ^ ": " ^ Unix.error_message e ^ "."))
     | exception Unix.Unix_error (e, _, _) -> Unix.close fd; fail "08001" ("Can't connect to " ^ path ^ ": " ^ Unix.error_message e ^ "."))
  | None ->
    match Cesia_sys.Net.dial net ctx cfg.host cfg.port with
    | Ok fd -> W.create poll fd
    | Error e ->
      (* net's Err: {Kind: "io", Message}, its message kept. *)
      let key = Text "Message" in
      let message =
        match e with
        | Struct { fields; _ } -> (match Trie.find (Trie.vget fields 0) (Trie.hash key) key with Text m -> m | _ -> "")
        | _ -> ""
      in
      fail "08001" (if message = "" then Printf.sprintf "Can't connect to %s:%d." cfg.host cfg.port else message)

let next_id = ref 1

let fresh_id () =
  let id = !next_id in
  incr next_id;
  id

let protocol_errors f =
  match f () with
  | v -> v
  | exception Pg.Server fields -> raise (of_pg fields)
  | exception My.Server (n, state, m) -> raise (of_mysql n state m)
  | exception W.Closed m -> fail "08006" ("The connection to the server is lost: " ^ m ^ ".")
  | exception W.Timeout -> fail "08001" "The server didn't answer in time."

(* A new connection, logged in, within connect_timeout. *)
let open_conn ctx cfg =
  Option.iter (fun ca -> Runtime.check_perm ctx Read (Some ca)) cfg.ca;
  Option.iter (fun (cert, key) -> Runtime.check_perm ctx Read (Some cert); Runtime.check_perm ctx Read (Some key)) cfg.client;
  let w = dial ctx cfg in
  w.deadline <- Unix.gettimeofday () +. cfg.connect_timeout;
  let host = match cfg.socket with Some p -> p | None -> cfg.host in
  match
    protocol_errors (fun () ->
        match cfg.kind with
        | Postgres ->
          P (Pg.connect ctx w ~host ~port:cfg.port
               { Pg.user = cfg.user; password = cfg.password; database = cfg.database; tls = cfg.tls; ca = cfg.ca; client = cfg.client; app = cfg.app })
        | Mysql ->
          M (My.connect ctx w ~host
               { My.user = cfg.user; password = cfg.password; database = cfg.database; tls = cfg.tls; ca = cfg.ca; client = cfg.client;
                 secure_local = cfg.socket <> None }))
  with
  | b ->
    let w = wire b in
    w.deadline <- infinity;
    let c = { id = fresh_id (); cfg; b; w; broken = false; closed = false; cursor = false; pending = None } in
    (match b with
     | M m -> (try My.simple m ctx "set time_zone = '+00:00'" with e -> W.close w; raise e)
     | P _ -> ());
    c
  | exception e -> W.close w; raise e

let close_conn ctx c =
  if not c.closed then begin
    c.closed <- true;
    if c.broken || c.cursor then W.close c.w
    else match c.b with P p -> Pg.terminate p ctx | M m -> My.quit m ctx
  end

(* Is a free connection still there? Bytes or an end waiting on an idle socket mean the server said goodbye. *)
let alive c =
  (not (c.broken || c.closed || c.w.dead))
  && c.w.rpos = c.w.rlen
  &&
  let b = Bytes.create 1 in
  match Unix.recv c.w.fd b 0 1 [ Unix.MSG_PEEK ] with
  | _ -> false
  | exception Unix.Unix_error ((Unix.EAGAIN | Unix.EWOULDBLOCK), _, _) -> true
  | exception Unix.Unix_error _ -> false

(* -- Cancel -- *)

(* Asks the server to stop what a connection runs: PostgreSQL's CancelRequest on a connection of its own, MySQL's KILL
   QUERY on a connection logged in as the same user. *)
let cancel ctx c =
  match c.b with
  | P p ->
    let w = dial ctx c.cfg in
    w.deadline <- Unix.gettimeofday () +. 5.;
    (try
       let b = Buffer.create 16 in
       W.add_i32 b 16; W.add_i32 b 80877102; W.add_i32 b p.Pg.pid; Buffer.add_string b p.Pg.secret;
       Buffer.add_buffer w.out b;
       W.flush w ctx;
       (* The server closes it once done. *)
       (try W.fill w ctx with _ -> ())
     with _ -> ());
    W.close w
  | M m ->
    (match open_conn ctx { c.cfg with connect_timeout = 5. } with
     | k ->
       (match k.b with M km -> (try My.simple km ctx ("kill query " ^ string_of_int m.My.thread) with _ -> ()) | P _ -> ());
       close_conn ctx k
     | exception _ -> ())

(* Runs f on a connection, under the statement timeout of its pool: past it, the server is asked to stop, and the call
   gives 57014 once the connection is in step again. A fiber stopped while it waits leaves its connection broken. *)
let timed ctx c f =
  match c.cfg.timeout with
  | None ->
    (match protocol_errors f with
     | v -> v
     | exception (Failed (("08006" | "08001"), _, _) as e) -> c.broken <- true; raise e
     | exception (Failed _ as e) -> raise e
     (* A value to convert is found before anything goes out: the connection is as it was. *)
     | exception ((Pg.Convert _ | My.Convert _) as e) -> raise e
     | exception e -> c.broken <- true; raise e)
  | Some seconds ->
    c.w.deadline <- Unix.gettimeofday () +. seconds;
    let reset () = c.w.deadline <- infinity in
    match f () with
    | v -> reset (); v
    | exception W.Timeout ->
      reset ();
      cancel ctx c;
      (* What the server sends once it stopped: read with a deadline of its own, else the connection goes. *)
      c.w.deadline <- Unix.gettimeofday () +. 5.;
      (match
         (match c.b with
          | P p -> ignore (Pg.until_ready p ctx None)
          | M m -> My.drain_answer m ctx)
       with
       | () -> reset ()
       | exception _ -> reset (); c.broken <- true);
      fail "57014" (Printf.sprintf "The statement ran past the timeout of %g seconds, and was cancelled." seconds)
    | exception Pg.Server fields -> reset (); raise (of_pg fields)
    | exception My.Server (n, state, m) -> reset (); raise (of_mysql n state m)
    | exception W.Closed m -> reset (); c.broken <- true; fail "08006" ("The connection to the server is lost: " ^ m ^ ".")
    | exception ((Pg.Convert _ | My.Convert _) as e) -> reset (); raise e
    (* What std/sql refuses before anything goes out, or the server's error already read: the connection is as it was. *)
    | exception (Failed (code, _, _) as e) -> reset (); if code = "08006" || code = "08001" then c.broken <- true; raise e
    | exception e -> reset (); c.broken <- true; raise e

(* -- The pool -- *)

type pool = {
  pcfg : config;
  size : int;
  wait : float;
  mutable free : conn list;
  mutable opened : int;
  mutable shut : bool;
  mutable waiters : (unit -> unit) list;
}

let rec take ctx p deadline =
  if p.shut then fail "closed" "This database is closed."
  else
    match p.free with
    | c :: rest ->
      p.free <- rest;
      if alive c then c
      else begin
        c.broken <- true;
        close_conn ctx c;
        p.opened <- p.opened - 1;
        take ctx p deadline
      end
    | [] when p.opened < p.size ->
      p.opened <- p.opened + 1;
      (match open_conn ctx p.pcfg with
       | c -> c
       | exception e -> p.opened <- p.opened - 1; raise e)
    | [] ->
      (* The wait counts from the first time no connection is free: 0. until then, so that a free one reads no clock. *)
      let now = Unix.gettimeofday () in
      let deadline = if deadline = 0. then now +. p.wait else deadline in
      let left = deadline -. now in
      if left <= 0. then fail "pool" (Printf.sprintf "No connection came free within %g seconds." p.wait)
      else begin
        let mine = ref ignore in
        (match
           Fiber.suspend ctx (fun resume ->
               let parked = ref true in
               let wake () = if !parked then (parked := false; resume ()) in
               mine := wake;
               p.waiters <- p.waiters @ [ wake ];
               let (_ : unit -> unit) =
                 ctx.w.timer left (fun () ->
                     if !parked then begin
                       p.waiters <- List.filter (fun w -> w != wake) p.waiters;
                       wake ()
                     end)
               in
               ())
         with
         | () -> ()
         | exception e ->
           p.waiters <- List.filter (fun w -> w != !mine) p.waiters;
           (match p.free, p.waiters with
            | _ :: _, wake :: rest -> p.waiters <- rest; wake ()
            | _ -> ());
           raise e);
        take ctx p deadline
      end

(* A connection back in its pool: a transaction left open is rolled back, a broken one closed. *)
let give ctx p c =
  c.pending <- None;
  if not (p.shut || c.broken || c.closed || c.cursor) then begin
    let open_tx = match c.b with P pc -> pc.Pg.status <> 'I' | M m -> m.My.status land 1 <> 0 in
    if open_tx then
      match timed ctx c (fun () -> match c.b with P pc -> Pg.simple pc ctx "rollback" | M m -> My.simple m ctx "rollback") with
      | () -> ()
      | exception _ -> c.broken <- true
  end;
  if p.shut || c.broken || c.closed || c.cursor then begin
    close_conn ctx c;
    p.opened <- p.opened - 1
  end
  else p.free <- c :: p.free;
  match p.waiters with
  | wake :: rest -> p.waiters <- rest; wake ()
  | [] -> ()

let shut ctx p =
  p.shut <- true;
  List.iter (close_conn ctx) p.free;
  p.opened <- p.opened - List.length p.free;
  p.free <- [];
  let waiting = p.waiters in
  p.waiters <- [];
  List.iter (fun wake -> wake ()) waiting
