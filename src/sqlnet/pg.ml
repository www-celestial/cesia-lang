(* PostgreSQL's protocol 3.0 (https://www.postgresql.org/docs/current/protocol.html), written here: the startup, TLS,
   the logins (SCRAM-SHA-256 with channel binding, MD5, a password in clear only over TLS or this machine), the extended
   query with statements prepared once per connection and cached by text, rows decoded from the binary format into
   Cesia's values, pipelines, COPY, LISTEN/NOTIFY and the cancel of a running query. *)
open Cesia
open Types
module W = Wire

exception Server of (string * string) list  (** an ErrorResponse: its fields by code, C the SQLSTATE, M the message *)

(* What a column is: its name, its type, the format the server sends it in. *)
(* [whole]: a numeric whose declared scale makes it an integer, numeric(p) or numeric(p, s) with s <= 0, read as an Int,
   past 63 bits an Err as for any integer; any other numeric, a numeric without precision included, is a Text, exact,
   whatever its value: a column's type never depends on a row. *)
type column = { cname : string; oid : int; binary : bool; whole : bool }

(* A numeric's type modifier, as RowDescription gives it: -1 without precision, else ((p << 16) | s) + 4, s on 11 bits
   with its sign since PostgreSQL 15. *)
let whole_typmod t =
  t >= 4
  &&
  ((((t - 4) land 0x7FF) lxor 1024) - 1024) <= 0

type statement = {
  sname : string;  (** its name on the server, "" for none *)
  stext : string;
  params : int array;  (** the type of each parameter, as the server inferred it *)
  cols : column array;
  mutable keys : (keys, string) result option;  (** of its rows, the names made public names *)
  mutable used : int;  (** when it was last used, to drop the oldest from a full cache *)
}

type conn = {
  w : W.t;
  pid : int;  (** of the backend, for its cancel *)
  secret : string;
  host : string;
  port : int;
  cache : (string, statement) Hashtbl.t;
  mutable last : statement option;
  mutable counter : int;  (** names of statements, and the clock of the cache *)
  mutable status : char;  (** of the last ReadyForQuery: I idle, T in a transaction, E in a failed one *)
  mutable broken : bool;
  mutable notices : (string * string * int) list;  (** notifications heard, the last first: channel, payload, sender *)
  mutable version : string;  (** server_version, as the server said it at the start *)
}

let max_message = 1 lsl 30
let max_cache = 256

(* The next message: its type, the offset of its body in the buffer and its length; the buffer moves past it. The body is
   valid until the next read. *)
let next c ctx =
  let w = c.w in
  W.need w ctx 5;
  let typ = Bytes.get w.rbuf w.rpos and len = W.get_i32 w.rbuf (w.rpos + 1) in
  if len < 4 || len > max_message then W.broken w "the server sent a message that is no PostgreSQL";
  W.need w ctx (1 + len);
  let body = w.rpos + 5 in
  w.rpos <- w.rpos + 1 + len;
  typ, body, len - 4

let cstring b at =
  let stop = Bytes.index_from b at '\000' in
  Bytes.sub_string b at (stop - at), stop + 1

(* The fields of an ErrorResponse or a NoticeResponse. *)
let fields b at =
  let rec go at acc =
    match Bytes.get b at with
    | '\000' -> List.rev acc
    | code -> let v, next = cstring b (at + 1) in go next ((String.make 1 code, v) :: acc)
  in
  go at []

let add_cstring out s = Buffer.add_string out s; Buffer.add_char out '\000'

(* A message: its type, then its length and body. *)
let message c typ body =
  let out = c.w.out in
  Buffer.add_char out typ;
  W.add_i32 out (4 + String.length body);
  Buffer.add_string out body

let frame typ f =
  let b = Buffer.create 64 in
  f b;
  typ, Buffer.contents b

let send c (typ, body) = message c typ body

(* Messages that may come at any time: notices, parameters, notifications. *)
let aside c typ b at =
  match typ with
  | 'N' | 'S' -> true
  | 'A' ->
    let pid = W.get_i32 b at in
    let channel, next = cstring b (at + 4) in
    let payload, _ = cstring b next in
    c.notices <- (channel, payload, pid) :: c.notices;
    true
  | _ -> false

(* Reads to ReadyForQuery, the end of every exchange, keeping the first error. *)
let rec until_ready c ctx error =
  let typ, at, _ = next c ctx in
  match typ with
  | 'Z' -> c.status <- Bytes.get c.w.rbuf at; error
  | 'E' -> until_ready c ctx (if error = None then Some (fields c.w.rbuf at) else error)
  | _ -> until_ready c ctx error

let ready c ctx = match until_ready c ctx None with None -> () | Some f -> raise (Server f)

(* -- Startup -- *)

type login = { user : string; password : string option; database : string; tls : [ `Off | `Require | `Verify_ca | `Verify ]; ca : string option; client : (string * string) option; app : string }

let startup_body l =
  let b = Buffer.create 128 in
  W.add_i32 b 196608;
  List.iter
    (fun (k, v) -> add_cstring b k; add_cstring b v)
    [ "user", l.user; "database", l.database; "client_encoding", "UTF8"; "DateStyle", "ISO, YMD"; "TimeZone", "UTC";
      "IntervalStyle", "iso_8601"; "extra_float_digits", "3"; "application_name", l.app ];
  Buffer.add_char b '\000';
  Buffer.contents b

let raw c s = Buffer.add_string c.w.out s

let int32_text x = let b = Buffer.create 4 in W.add_i32 b x; Buffer.contents b

(* SCRAM-SHA-256 (RFC 5802, 7677), with channel binding tls-server-end-point over TLS: the server proves it knows the
   password too, and a man in the middle with another certificate can't relay the login. *)
let scram c ctx password mechanisms =
  let plus = List.mem "SCRAM-SHA-256-PLUS" mechanisms && c.w.tls <> None in
  if not (plus || List.mem "SCRAM-SHA-256" mechanisms) then
    raise (Server [ "C", "28000"; "M", "the server offers no login this client knows: " ^ String.concat ", " mechanisms ]);
  let binding = if plus then W.server_end_point c.w else None in
  let plus = plus && binding <> None in
  let nonce = Hash.base64 (Hash.sha256 (string_of_float (Unix.gettimeofday ()) ^ string_of_int (Random.bits ()) ^ string_of_int (Random.bits ()))) in
  let header = if plus then "p=tls-server-end-point,," else if c.w.tls <> None then "y,," else "n,," in
  let first_bare = "n=,r=" ^ nonce in
  let first = header ^ first_bare in
  let mech = if plus then "SCRAM-SHA-256-PLUS" else "SCRAM-SHA-256" in
  send c (frame 'p' (fun b -> add_cstring b mech; W.add_i32 b (String.length first); Buffer.add_string b first));
  W.flush c.w ctx;
  let server_first =
    match next c ctx with
    | 'R', at, len when W.get_i32 c.w.rbuf at = 11 -> Bytes.sub_string c.w.rbuf (at + 4) (len - 4)
    | 'E', at, _ -> raise (Server (fields c.w.rbuf at))
    | _ -> W.broken c.w "SCRAM: the server answered out of turn"
  in
  let attrs s = List.filter_map (fun kv -> if String.length kv > 2 && kv.[1] = '=' then Some (kv.[0], String.sub kv 2 (String.length kv - 2)) else None) (String.split_on_char ',' s) in
  let a = attrs server_first in
  let refuse m = raise (Server [ "C", "28000"; "M", "SCRAM: " ^ m ]) in
  let r = match List.assoc_opt 'r' a with Some r when String.starts_with ~prefix:nonce r -> r | _ -> refuse "the server's nonce" in
  let salt = match Option.bind (List.assoc_opt 's' a) Hash.unbase64 with Some s -> s | None -> refuse "the salt" in
  let iterations = match Option.bind (List.assoc_opt 'i' a) int_of_string_opt with Some i when i >= 4096 && i <= 10_000_000 -> i | _ -> refuse "the iterations" in
  let salted = Hash.pbkdf2_256 password salt iterations in
  let client_key = Hash.hmac256 salted "Client Key" in
  let stored = Hash.sha256 client_key in
  let cbind = Hash.base64 (header ^ Option.value binding ~default:"") in
  let final_bare = "c=" ^ cbind ^ ",r=" ^ r in
  let auth = first_bare ^ "," ^ server_first ^ "," ^ final_bare in
  let proof = Hash.xor client_key (Hash.hmac256 stored auth) in
  let final = final_bare ^ ",p=" ^ Hash.base64 proof in
  send c ('p', final);
  W.flush c.w ctx;
  let server_key = Hash.hmac256 salted "Server Key" in
  let expected = "v=" ^ Hash.base64 (Hash.hmac256 server_key auth) in
  match next c ctx with
  | 'R', at, len when W.get_i32 c.w.rbuf at = 12 ->
    let got = Bytes.sub_string c.w.rbuf (at + 4) (len - 4) in
    if not (Cesia_sys.Crypto.same_bytes got expected) then refuse "the server doesn't know the password: it may not be the server"
  | 'E', at, _ -> raise (Server (fields c.w.rbuf at))
  | _ -> W.broken c.w "SCRAM: the server answered out of turn"

let md5_hex s = Digest.to_hex (Digest.string s)

(* The login, to the first ReadyForQuery: the key of the backend for its cancel, if it gave one. *)
let login c ctx l =
  let password () =
    match l.password with
    | Some p -> p
    | None -> raise (Server [ "C", "28P01"; "M", "the server asks for a password, and the URL gives none" ])
  in
  let key = ref None in
  let rec go () =
    let typ, at, len = next c ctx in
    let b = c.w.rbuf in
    match typ with
    | 'R' ->
      (match W.get_i32 b at with
       | 0 -> go ()
       | 3 ->
         (* A password in clear: only over TLS, or on this machine. *)
         if c.w.tls = None && not (List.mem c.host [ "localhost"; "127.0.0.1"; "::1" ] || String.contains c.host '/') then
           raise (Server [ "C", "28000"; "M", "the server asks for the password in clear, over a network without TLS: refused" ]);
         send c (frame 'p' (fun o -> add_cstring o (password ())));
         W.flush c.w ctx;
         go ()
       | 5 ->
         let salt = Bytes.sub_string b (at + 4) 4 in
         let hashed = "md5" ^ md5_hex (md5_hex (password () ^ l.user) ^ salt) in
         send c (frame 'p' (fun o -> add_cstring o hashed));
         W.flush c.w ctx;
         go ()
       | 10 ->
         let rec mechs at acc =
           if Bytes.get b at = '\000' then List.rev acc else let m, n = cstring b at in mechs n (m :: acc)
         in
         scram c ctx (password ()) (mechs (at + 4) []);
         go ()
       | n -> raise (Server [ "C", "28000"; "M", Printf.sprintf "the server asks for a login this client doesn't speak (%d)" n ]))
    | 'K' -> key := Some (W.get_i32 b at, Bytes.sub_string b (at + 4) (len - 4)); go ()
    | 'Z' -> c.status <- Bytes.get b at
    | 'E' -> raise (Server (fields b at))
    | 'S' ->
      let name, next = cstring b at in
      if name = "server_version" then c.version <- fst (cstring b next);
      go ()
    | 'N' | 'v' -> go ()
    | _ -> W.broken c.w "the server answered the startup out of turn"
  in
  go ();
  !key

let connect ctx (w : W.t) ~host ~port l =
  let c =
    { w; pid = 0; secret = ""; host; port; cache = Hashtbl.create 16; last = None; counter = 0; status = 'I'; broken = false;
      notices = []; version = "" }
  in
  (match l.tls with
   | `Off -> ()
   | `Require | `Verify_ca | `Verify ->
     raw c (int32_text 8 ^ int32_text 80877103);
     W.flush w ctx;
     W.need w ctx 1;
     let answer = Bytes.get w.rbuf w.rpos in
     w.rpos <- w.rpos + 1;
     (* Bytes after the answer, before TLS, would be read as TLS's: a server that sends some is lying (CVE-2021-23222). *)
     if w.rlen > w.rpos then W.broken w "the server sent bytes before TLS";
     (match answer with
      | 'S' ->
        (match W.start_tls w ctx ~host ~verify:(l.tls <> `Require) ~name:(l.tls = `Verify) ~ca:l.ca ?client:l.client () with
         | Ok () -> ()
         | Error m -> raise (Server [ "C", "08001"; "M", m ]))
      | _ -> raise (Server [ "C", "08001"; "M", "the server doesn't do TLS, which the URL asks for (sslmode=disable sends all in clear)" ])));
  raw c (int32_text (4 + String.length (startup_body l)) ^ startup_body l);
  W.flush w ctx;
  let key = login c ctx l in
  match key with
  | Some (pid, secret) -> { c with pid; secret }
  | None -> c

(* -- Values -- *)

(* Days from 1970-01-01 to a civil date, and back (Howard Hinnant's algorithms). *)
let days_from_civil y m d =
  let y = if m <= 2 then y - 1 else y in
  let era = (if y >= 0 then y else y - 399) / 400 in
  let yoe = y - (era * 400) in
  let doy = (((153 * (if m > 2 then m - 3 else m + 9)) + 2) / 5) + d - 1 in
  let doe = (yoe * 365) + (yoe / 4) - (yoe / 100) + doy in
  (era * 146097) + doe - 719468

let civil z =
  let z = z + 719468 in
  let era = (if z >= 0 then z else z - 146096) / 146097 in
  let doe = z - (era * 146097) in
  let yoe = (doe - (doe / 1460) + (doe / 36524) - (doe / 146096)) / 365 in
  let y = yoe + (era * 400) in
  let doy = doe - ((365 * yoe) + (yoe / 4) - (yoe / 100)) in
  let mp = ((5 * doy) + 2) / 153 in
  let d = doy - (((153 * mp) + 2) / 5) + 1 in
  let m = if mp < 10 then mp + 3 else mp - 9 in
  (if m <= 2 then y + 1 else y), m, d

let epoch2000 = days_from_civil 2000 1 1

(* How the drivers make a date.Date: given by std/sql, which holds the struct. *)
let date_maker : (int -> int -> int -> int -> int -> t -> t) ref = ref (fun y m d h mi s -> ignore (h, mi, s); Text (Printf.sprintf "%04d-%02d-%02d" y m d))

let timestamp micros =
  let secs = if micros >= 0 then micros / 1_000_000 else - ((- micros + 999_999) / 1_000_000) in
  let frac = micros - (secs * 1_000_000) in
  let days = if secs >= 0 then secs / 86400 else - ((- secs + 86399) / 86400) in
  let rest = secs - (days * 86400) in
  let y, m, d = civil (days + epoch2000) in
  let s = rest mod 60 in
  !date_maker y m d (rest / 3600) (rest / 60 mod 60) (if frac = 0 then Int s else Float (float_of_int s +. (float_of_int frac /. 1e6)))

let hex_digit n = "0123456789abcdef".[n]

let uuid b at =
  let s = Bytes.create 36 in
  let k = ref 0 in
  for i = 0 to 15 do
    if i = 4 || i = 6 || i = 8 || i = 10 then (Bytes.set s !k '-'; incr k);
    let x = Char.code (Bytes.get b (at + i)) in
    Bytes.set s !k (hex_digit (x lsr 4));
    Bytes.set s (!k + 1) (hex_digit (x land 15));
    k := !k + 2
  done;
  Bytes.unsafe_to_string s

(* numeric in binary: digits of base 10000 and a weight, written out as the text PostgreSQL would give. *)
let numeric b at =
  let ndigits = W.get_i16 b at and weight = W.get_i16 b (at + 2) and sign = Bytes.get_uint16_be b (at + 4)
  and dscale = W.get_i16 b (at + 6) in
  match sign with
  | 0xC000 -> "NaN"
  | 0xD000 -> "Infinity"
  | 0xF000 -> "-Infinity"
  | _ ->
    let digit k = if k >= 0 && k < ndigits then W.get_i16 b (at + 8 + (2 * k)) else 0 in
    let out = Buffer.create 32 in
    if sign = 0x4000 then Buffer.add_char out '-';
    if weight < 0 then Buffer.add_char out '0'
    else
      for k = 0 to weight do
        let d = digit k in
        if k = 0 then Buffer.add_string out (string_of_int d) else Buffer.add_string out (Printf.sprintf "%04d" d)
      done;
    if dscale > 0 then begin
      Buffer.add_char out '.';
      let frac = Buffer.create 16 in
      let k = ref (weight + 1) in
      while Buffer.length frac < dscale do
        Buffer.add_string frac (Printf.sprintf "%04d" (digit !k));
        incr k
      done;
      Buffer.add_string out (Buffer.sub frac 0 dscale)
    end;
    Buffer.contents out

exception Too_big of string

let json_parse : (ctx -> string -> t) ref = ref (fun _ s -> Text s)

(* The binary formats this driver reads; any other type comes in text. *)
let rec binary_oid = function
  | 16 | 17 | 18 | 19 | 20 | 21 | 23 | 25 | 26 | 114 | 700 | 701 | 1042 | 1043 | 1082 | 1114 | 1184 | 1700 | 2950 | 3802 -> true
  | oid -> (match element_of oid with 0 -> false | e -> binary_oid e)

and element_of = function
  | 1000 -> 16 | 1001 -> 17 | 1005 -> 21 | 1007 -> 23 | 1016 -> 20 | 1009 -> 25 | 1015 -> 1043 | 1014 -> 1042
  | 1021 -> 700 | 1022 -> 701 | 1182 -> 1082 | 1115 -> 1114 | 1185 -> 1184 | 1231 -> 1700 | 2951 -> 2950
  | 3807 -> 3802 | 199 -> 114 | 1028 -> 26 | 1002 -> 18 | 1003 -> 19
  | _ -> 0

(* A cell of [len] bytes at [at]. *)
let rec decode ctx col b at len =
  if not col.binary then Text (Bytes.sub_string b at len)
  else
    match col.oid with
    | 16 -> if Bytes.get b at <> '\000' then True else False
    | 21 -> Int (W.get_i16 b at)
    | 23 -> Int (W.get_i32 b at)
    | 26 -> Int (W.get_i32 b at land 0xFFFFFFFF)
    | 20 ->
      let x = Bytes.get_int64_be b at in
      let i = Int64.to_int x in
      if Int64.of_int i <> x then raise (Too_big col.cname);
      Int i
    | 700 -> Float (Int32.float_of_bits (Bytes.get_int32_be b at))
    | 701 -> Float (Int64.float_of_bits (Bytes.get_int64_be b at))
    | 2950 -> Text (uuid b at)
    | 1082 ->
      let days = W.get_i32 b at in
      if days = 0x7FFFFFFF then Text "infinity"
      else if days = -0x80000000 then Text "-infinity"
      else let y, m, d = civil (days + epoch2000) in !date_maker y m d 0 0 (Int 0)
    | 1114 | 1184 ->
      let x = Bytes.get_int64_be b at in
      if x = Int64.max_int then Text "infinity" else if x = Int64.min_int then Text "-infinity" else timestamp (Int64.to_int x)
    | 1700 ->
      (* By the column's declared scale, never by the value: NaN, which no Int holds, stays a Text. *)
      let t = numeric b at in
      if col.whole then (match int_of_string_opt t with Some i -> Int i | None when t = "NaN" -> Text t | None -> raise (Too_big col.cname))
      else Text t
    | 3802 -> !json_parse ctx (Bytes.sub_string b (at + 1) (len - 1))
    | 114 -> !json_parse ctx (Bytes.sub_string b at len)
    | oid when element_of oid <> 0 -> array ctx { col with oid = element_of oid } b at
    | _ -> Text (Bytes.sub_string b at len)

(* An array in binary: its dimensions, then each element, NULL as -1; nested lists for each dimension past the first. *)
and array ctx col b at =
  let ndim = W.get_i32 b at in
  if ndim = 0 then Arrays.list [||]
  else begin
    let dims = Array.init ndim (fun d -> W.get_i32 b (at + 12 + (8 * d))) in
    let pos = ref (at + 12 + (8 * ndim)) in
    let rec level d =
      Arrays.list
        (Array.init dims.(d) (fun _ ->
             if d < ndim - 1 then level (d + 1)
             else begin
               let len = W.get_i32 b !pos in
               pos := !pos + 4;
               if len < 0 then Missing
               else begin
                 let v = decode ctx col b !pos len in
                 pos := !pos + len;
                 v
               end
             end))
    in
    level 0
  end

(* -- Parameters -- *)

let float_text x =
  if Float.is_nan x then "NaN"
  else if x = Float.infinity then "Infinity"
  else if x = Float.neg_infinity then "-Infinity"
  else Printf.sprintf "%.17g" x

exception Convert of int  (** the parameter at this position is no value this driver writes: std/sql converts it *)

let json_text : (ctx -> t -> string) ref = ref (fun _ _ -> "null")

(* A list as an array literal of PostgreSQL's text format: {1,2,NULL}, {"a b","c\"d"}, nested lists as rows. *)
let rec array_literal ctx k b (v : t) =
  match v with
  | Array a ->
    let a = Value.trim a in
    Buffer.add_char b '{';
    for i = 0 to (a.rows * a.cols) - 1 do
      if i > 0 then Buffer.add_char b ',';
      array_literal ctx k b (Value.elt a i)
    done;
    Buffer.add_char b '}'
  | Missing -> Buffer.add_string b "NULL"
  | Int i -> Buffer.add_string b (string_of_int i)
  | Float x -> Buffer.add_string b (float_text x)
  | True -> Buffer.add_char b 't'
  | False -> Buffer.add_char b 'f'
  | Text s ->
    Buffer.add_char b '"';
    String.iter (fun c -> if c = '"' || c = '\\' then Buffer.add_char b '\\'; Buffer.add_char b c) s;
    Buffer.add_char b '"'
  | Dict _ -> let j = !json_text ctx v in array_literal ctx k b (Text j)
  | _ -> raise (Convert k)

(* A parameter in Bind: its bytes, or NULL; by the type the server inferred. *)
let encode ctx b k oid (v : t) =
  let bytes s = W.add_i32 b (String.length s); Buffer.add_string b s in
  match v with
  | Missing -> W.add_i32 b (-1)
  | Int i ->
    (match oid with
     | 20 -> W.add_i32 b 8; Buffer.add_int64_be b (Int64.of_int i)
     | 23 when i >= -0x80000000 && i <= 0x7FFFFFFF -> W.add_i32 b 4; W.add_i32 b i
     | 21 when i >= -0x8000 && i <= 0x7FFF -> W.add_i32 b 2; W.add_i16 b i
     | 701 -> W.add_i32 b 8; Buffer.add_int64_be b (Int64.bits_of_float (float_of_int i))
     | _ -> bytes (string_of_int i))
  | Float x -> (match oid with 701 -> W.add_i32 b 8; Buffer.add_int64_be b (Int64.bits_of_float x) | _ -> bytes (float_text x))
  | True | False ->
    (match oid with
     | 16 -> W.add_i32 b 1; Buffer.add_char b (if v = True then '\001' else '\000')
     | _ -> bytes (if v = True then "true" else "false"))
  | Text s -> bytes s
  | Array _ when element_of oid <> 0 -> let l = Buffer.create 64 in array_literal ctx k l v; bytes (Buffer.contents l)
  | Array _ | Dict _ -> bytes (!json_text ctx v)
  | _ -> raise (Convert k)

(* The format of each parameter, which encode chooses by the same types: binary for numbers and bytes, text else. *)
let param_binary oid (v : t) =
  match v, oid with
  | Int i, 23 -> i >= -0x80000000 && i <= 0x7FFFFFFF
  | Int i, 21 -> i >= -0x8000 && i <= 0x7FFF
  | Int _, (20 | 701) | Float _, 701 | (True | False), 16 | Text _, 17 -> true
  | _ -> false

(* Whether encode writes v as it is, without Convert: checked for every row of a batch before any of it goes out, so that
   a batch whose values std/sql must convert first leaves nothing half sent on the connection. *)
let rec plain_element (v : t) =
  match v with
  | Missing | Int _ | Float _ | True | False | Text _ | Dict _ -> true
  | Array a -> let a = Value.trim a in let ok = ref true in for i = 0 to (a.rows * a.cols) - 1 do if not (plain_element (Value.elt a i)) then ok := false done; !ok
  | _ -> false

let plain_params (params : t array) =
  Array.iteri
    (fun k (v : t) ->
       match v with
       | Missing | Int _ | Float _ | True | False | Text _ | Dict _ -> ()
       | Array _ -> if not (plain_element v) then raise (Convert k)
       | _ -> raise (Convert k))
    params

(* -- Placeholders -- *)

(* The text with each ? made $1, $2...: outside quotes, quoted names, comments and dollar quotes, as PostgreSQL's lexer
   sees them; ?? is a ?, for the operators of jsonb (?, ?|, ?&), as in JDBC. A text without ? goes as it is, $1 and all. *)
let placeholders text =
  if not (String.contains text '?') then text
  else begin
    let n = String.length text and out = Buffer.create (String.length text + 16) and count = ref 0 in
    let ident c = match c with 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '\x80' .. '\xff' -> true | _ -> false in
    let rec normal k =
      if k < n then
        match text.[k] with
        | '?' when k + 1 < n && text.[k + 1] = '?' -> Buffer.add_char out '?'; normal (k + 2)
        | '?' -> incr count; Buffer.add_char out '$'; Buffer.add_string out (string_of_int !count); normal (k + 1)
        | '\'' ->
          (* E'...' takes backslash escapes; '...' doubles its quotes. *)
          let escapes = k > 0 && (text.[k - 1] = 'E' || text.[k - 1] = 'e') && (k < 2 || not (ident text.[k - 2])) in
          Buffer.add_char out '\''; quoted '\'' escapes (k + 1)
        | '"' -> Buffer.add_char out '"'; quoted '"' false (k + 1)
        | '-' when k + 1 < n && text.[k + 1] = '-' ->
          let stop = match String.index_from_opt text k '\n' with Some e -> e | None -> n in
          Buffer.add_substring out text k (stop - k); normal stop
        | '/' when k + 1 < n && text.[k + 1] = '*' -> Buffer.add_string out "/*"; comment 1 (k + 2)
        | '$' when k + 1 < n && not (text.[k + 1] >= '0' && text.[k + 1] <= '9') && (k = 0 || not (ident text.[k - 1])) ->
          (* $tag$ ... $tag$, the tag empty or a name. *)
          let rec tag_end j = if j < n && ident text.[j] && text.[j] <> '$' then tag_end (j + 1) else j in
          let e = tag_end (k + 1) in
          if e < n && text.[e] = '$' then begin
            let tag = String.sub text k (e - k + 1) in
            match Native.find_from text tag (e + 1) with
            | -1 -> Buffer.add_substring out text k (n - k)
            | close -> Buffer.add_substring out text k (close + String.length tag - k); normal (close + String.length tag)
          end
          else (Buffer.add_char out '$'; normal (k + 1))
        | c -> Buffer.add_char out c; normal (k + 1)
    and quoted q escapes k =
      if k < n then begin
        let c = text.[k] in
        Buffer.add_char out c;
        if escapes && c = '\\' && k + 1 < n then (Buffer.add_char out text.[k + 1]; quoted q escapes (k + 2))
        else if c = q then (if k + 1 < n && text.[k + 1] = q then (Buffer.add_char out q; quoted q escapes (k + 2)) else normal (k + 1))
        else quoted q escapes (k + 1)
      end
    and comment depth k =
      if k < n then
        if k + 1 < n && text.[k] = '*' && text.[k + 1] = '/' then (Buffer.add_string out "*/"; if depth = 1 then normal (k + 2) else comment (depth - 1) (k + 2))
        else if k + 1 < n && text.[k] = '/' && text.[k + 1] = '*' then (Buffer.add_string out "/*"; comment (depth + 1) (k + 2))
        else (Buffer.add_char out text.[k]; comment depth (k + 1))
    in
    normal 0;
    Buffer.contents out
  end

(* -- Statements -- *)

let fresh_name c =
  c.counter <- c.counter + 1;
  "c" ^ string_of_int c.counter

(* A statement kept: the least recently used half goes when the cache is full, closed on the server at the next exchange. *)
let remember c text s =
  if Hashtbl.length c.cache >= max_cache then begin
    let all = Hashtbl.fold (fun _ s acc -> s :: acc) c.cache [] in
    let sorted = List.sort (fun a b -> compare a.used b.used) all in
    List.iteri
      (fun k s ->
         if k < max_cache / 2 then begin
           Hashtbl.remove c.cache s.stext;
           send c (frame 'C' (fun b -> Buffer.add_char b 'S'; add_cstring b s.sname))
         end)
      sorted;
    c.last <- None
  end;
  Hashtbl.replace c.cache text s

(* The columns of a RowDescription at [at]. *)
let described b at =
  let n = W.get_i16 b at in
  let pos = ref (at + 2) in
  Array.init n (fun _ ->
      let name, next = cstring b !pos in
      let oid = W.get_i32 b (next + 6) in
      let numeric = oid = 1700 || oid = 1231 in
      pos := next + 18;
      { cname = name; oid; binary = binary_oid oid; whole = numeric && whole_typmod (W.get_i32 b (next + 12)) })

(* Prepares statements, each once: Parse and Describe of each, one Sync, so that any number of them take one round trip,
   then what the server inferred of each. A statement that fails stops the others after it, none of them kept. *)
let prepare_many c ctx texts =
  let checked text =
    if String.contains text '\000' then raise (Server [ "C", "statements"; "M", (Messages.sql_zero_byte "a statement").text ]);
    match Lex.one ~mysql:false text with Ok t -> t | Error _ -> raise (Server [ "C", "statements"; "M", Messages.sql_statements.text ])
  in
  let ones = List.map (fun text -> text, checked text) texts in
  let sent = ref [] in
  List.iter
    (fun (text, one) ->
       let name = fresh_name c in
       send c (frame 'P' (fun b -> add_cstring b name; add_cstring b (placeholders one); W.add_i16 b 0));
       send c (frame 'D' (fun b -> Buffer.add_char b 'S'; add_cstring b name));
       sent := (text, name) :: !sent)
    ones;
  let named = List.rev !sent in
  send c ('S', "");
  W.flush c.w ctx;
  let waiting = ref named and params = ref [||] and made = ref [] and error = ref None in
  let finish cols =
    match !waiting with
    | (text, name) :: rest ->
      let s = { sname = name; stext = text; params = !params; cols; keys = None; used = c.counter } in
      remember c text s;
      made := s :: !made;
      params := [||];
      waiting := rest
    | [] -> W.broken c.w "the server described more statements than were sent"
  in
  let rec go () =
    let typ, at, _ = next c ctx in
    let b = c.w.rbuf in
    match typ with
    | '1' -> go ()
    | 't' ->
      let n = W.get_i16 b at in
      params := Array.init n (fun k -> W.get_i32 b (at + 2 + (4 * k)));
      go ()
    | 'T' -> finish (described b at); go ()
    | 'n' -> finish [||]; go ()
    | 'E' -> error := Some (fields b at); go ()
    | 'Z' -> c.status <- Bytes.get b at
    | _ -> if aside c typ b at then go () else go ()
  in
  go ();
  match !error with Some f -> raise (Server f) | None -> List.rev !made

let prepare c ctx text = match prepare_many c ctx [ text ] with [ s ] -> s | _ -> W.broken c.w "a statement was not described"

let statement c ctx text =
  match c.last with
  | Some s when s.stext == text -> s
  | _ ->
    let s = match Hashtbl.find_opt c.cache text with Some s -> s | None -> prepare c ctx text in
    c.counter <- c.counter + 1;
    s.used <- c.counter;
    c.last <- Some s;
    s

(* Bind and Execute of a prepared statement with its parameters, results in the formats it chose. *)
let execute_message out rows =
  Buffer.add_string out "E\000\000\000\009\000";
  W.add_i32 out rows

(* The parameters a statement takes, before anything of a run goes out. *)
let counted s (params : t array) =
  let n = Array.length params in
  if n <> Array.length s.params then
    raise (Server [ "C", "07001"; "M", Printf.sprintf "the statement takes %d parameters, %d were given" (Array.length s.params) n ])

let bind_execute ?(rows = 0) ?(execute = true) ctx c s (params : t array) =
  counted s params;
  let n = Array.length params in
  let b = c.w.out in
  let body = Buffer.create (16 + (n * 12)) in
  add_cstring body "";
  add_cstring body s.sname;
  W.add_i16 body n;
  Array.iteri (fun k v -> W.add_i16 body (if param_binary s.params.(k) v then 1 else 0)) params;
  W.add_i16 body n;
  Array.iteri (fun k v -> encode ctx body k s.params.(k) v) params;
  let ncols = Array.length s.cols in
  W.add_i16 body ncols;
  Array.iter (fun col -> W.add_i16 body (if col.binary then 1 else 0)) s.cols;
  Buffer.add_char b 'B';
  W.add_i32 b (4 + Buffer.length body);
  Buffer.add_buffer b body;
  if execute then execute_message b rows

let sync c = Buffer.add_string c.w.out "S\000\000\000\004"

(* The rows changed, from the tag of CommandComplete: INSERT 0 5, UPDATE 3, DELETE 1, SELECT 4, COPY 9. *)
let changed tag =
  match String.rindex_opt tag ' ' with
  | Some k -> (match int_of_string_opt (String.sub tag (k + 1) (String.length tag - k - 1)) with Some n -> n | None -> 0)
  | None -> 0

(* Reads the answer of one Bind/Execute: each row's cells to [add], to CommandComplete; then to ReadyForQuery when
   [synced]. The rows changed, or raises the server's error once the exchange ended. *)
let read_result c ctx s ~add ~synced =
  let changes = ref 0 and error = ref None and too_big = ref None in
  let rec go () =
    let typ, at, _ = next c ctx in
    let b = c.w.rbuf in
    match typ with
    | 'D' ->
      let n = W.get_i16 b at in
      let pos = ref (at + 2) in
      for k = 0 to n - 1 do
        let len = W.get_i32 b !pos in
        pos := !pos + 4;
        if len < 0 then add Missing
        else begin
          (match decode ctx s.cols.(k) b !pos len with
           | v -> add v
           | exception Too_big name -> if !too_big = None then too_big := Some name; add Missing);
          pos := !pos + len
        end
      done;
      go ()
    | '2' -> go ()
    | 'C' -> changes := changed (fst (cstring b at)); if synced then go ()
    | 'I' | 's' -> if synced then go ()
    | 'E' -> error := Some (fields b at); if synced then go ()
    | 'Z' -> c.status <- Bytes.get b at
    | _ -> ignore (aside c typ b at); go ()
  in
  go ();
  (match !error with Some f -> raise (Server f) | None -> ());
  (match !too_big with Some name -> raise (Server [ "C", "22003"; "M", "the integer of " ^ name ^ " is past 63 bits" ]) | None -> ());
  !changes

(* A statement whose result changed since it was prepared, as after ALTER TABLE: prepared again, once, outside a failed
   transaction. *)
let stale f =
  List.assoc_opt "C" f = Some "0A000"
  && (match List.assoc_opt "R" f with Some "RevalidateCachedQuery" -> true | _ -> false)

let forget c s =
  Hashtbl.remove c.cache s.stext;
  c.last <- None;
  send c (frame 'C' (fun b -> Buffer.add_char b 'S'; add_cstring b s.sname))

(* A statement without parameters, unnamed, inside a batch: Parse, Bind, Execute. *)
let add_plain c text =
  send c (frame 'P' (fun b -> add_cstring b ""; add_cstring b text; W.add_i16 b 0));
  Buffer.add_string c.w.out "B\000\000\000\012\000\000\000\000\000\000\000\000";
  execute_message c.w.out 0

(* One statement with its parameters, in one round trip once it is prepared: its rows' cells to [add], at most [rows] of
   them, 0 for all. [lead ()], called once the parameters are known good, gives statements to run before it in the same
   round trip, as the BEGIN of a transaction: an error in them skips the statement, as the extended protocol does to
   Sync. *)
let rec execute ?(rows = 0) ?(again = true) ?(lead = fun () -> []) c ctx text params ~add =
  let s = statement c ctx text in
  let out = c.w.out in
  let mark = Buffer.length out in
  bind_execute ~rows ctx c s params;
  let led =
    match lead () with
    | [] -> false
    | l ->
      let bind = Buffer.sub out mark (Buffer.length out - mark) in
      Buffer.truncate out mark;
      List.iter (add_plain c) l;
      Buffer.add_string out bind;
      true
  in
  sync c;
  W.flush c.w ctx;
  match read_result c ctx s ~add ~synced:true with
  | n -> s, n
  | exception Server f when again && (not led) && stale f && c.status = 'I' ->
    forget c s; execute ~rows ~again:false c ctx text params ~add
  | exception Server f when again && (not led) && List.assoc_opt "C" f = Some "26000" && c.status = 'I' ->
    (* The server forgot the statements of this connection, as after DISCARD ALL: prepared again. *)
    Hashtbl.reset c.cache;
    c.last <- None;
    execute ~rows ~again:false c ctx text params ~add

(* After a batch that failed inside a transaction: back to its savepoint, so that the transaction goes on without it. *)
let back_to c ctx name =
  if c.status = 'E' then begin
    send c (frame 'Q' (fun b -> add_cstring b (Printf.sprintf "rollback to savepoint %s; release savepoint %s" name name)));
    W.flush c.w ctx;
    try ready c ctx with Server _ -> ()
  end

(* Pipeline: different statements in one round trip, all or none, as pgx's Batch: those the connection hasn't prepared
   yet are prepared first, together, in one more; then Bind and Execute of each and one Sync, so that outside a
   transaction they make one of their own, and inside one a savepoint, which a failure rolls back. The statements, the
   cells of each one's rows, and the rows each changed (or read, for a SELECT), in order. *)
let rec steps ?(again = true) ctx c (texts : string array) (params : t array array) =
  Array.iter plain_params params;
  (* The statements already kept first, made the most recent, so that preparing the others can't drop them. *)
  let fresh = ref [] in
  Array.iter
    (fun text ->
       match Hashtbl.find_opt c.cache text with
       | Some s -> c.counter <- c.counter + 1; s.used <- c.counter
       | None -> if not (List.mem text !fresh) then fresh := text :: !fresh)
    texts;
  if !fresh <> [] then ignore (prepare_many c ctx (List.rev !fresh));
  let ss = Array.map (fun text -> statement c ctx text) texts in
  Array.iteri (fun k s -> counted s params.(k)) ss;
  let inside = c.status <> 'I' in
  if inside then add_plain c "savepoint cesia_pipeline";
  Array.iteri (fun k s -> bind_execute ctx c s params.(k); if Buffer.length c.w.out > 65536 then W.flush c.w ctx) ss;
  if inside then add_plain c "release savepoint cesia_pipeline";
  sync c;
  W.flush c.w ctx;
  let changes = Array.make (Array.length ss) 0 and error = ref None and too_big = ref None in
  let cells = Array.init (Array.length ss) (fun _ -> Vec.create ()) in
  let add k v = Vec.add_last cells.(k) v in
  (* The step whose answer comes: -1 for the savepoint, n for its release. *)
  let k = ref (if inside then -1 else 0) in
  let rec go () =
    let typ, at, _ = next c ctx in
    let b = c.w.rbuf in
    match typ with
    | 'D' when !k >= 0 && !k < Array.length ss ->
      let s = ss.(!k) in
      let n = W.get_i16 b at in
      let pos = ref (at + 2) in
      for j = 0 to n - 1 do
        let len = W.get_i32 b !pos in
        pos := !pos + 4;
        if len < 0 then add !k Missing
        else begin
          (match decode ctx s.cols.(j) b !pos len with
           | v -> add !k v
           | exception Too_big name -> if !too_big = None then too_big := Some name; add !k Missing);
          pos := !pos + len
        end
      done;
      go ()
    | 'C' | 'I' ->
      if typ = 'C' && !k >= 0 && !k < Array.length ss then changes.(!k) <- changed (fst (cstring b at));
      incr k;
      go ()
    | 'E' -> if !error = None then error := Some (fields b at); go ()
    | 'Z' -> c.status <- Bytes.get b at
    | _ -> ignore (aside c typ b at); go ()
  in
  go ();
  match !error with
  | Some f when again && c.status = 'I' && (stale f || List.assoc_opt "C" f = Some "26000") ->
    (* Prepared again, once, as execute does: the server dropped or changed what it had. *)
    if List.assoc_opt "C" f = Some "26000" then Hashtbl.reset c.cache else Array.iter (fun s -> if Hashtbl.mem c.cache s.stext then forget c s) ss;
    c.last <- None;
    steps ~again:false ctx c texts params
  | Some f ->
    if inside then back_to c ctx "cesia_pipeline";
    raise (Server f)
  | None ->
    (match !too_big with Some name -> raise (Server [ "C", "22003"; "M", "the integer of " ^ name ^ " is past 63 bits" ]) | None -> ());
    ss, cells, changes

(* A stream: Bind of the unnamed portal, whose rows Execute brings by batches; Sync ends it, the transaction of its own
   too outside one. *)
type portal = { ps : statement; mutable started : bool; mutable finished : bool; mutable rows_changed : int }

let open_portal ctx c text params =
  let s = statement c ctx text in
  bind_execute ~execute:false ctx c s params;
  { ps = s; started = false; finished = false; rows_changed = 0 }

(* Up to n more rows of the portal, cells to [add]: true once it has no more. *)
let fetch ctx c p n ~add =
  let out = c.w.out in
  (* The first goes after the Bind that open_portal wrote. *)
  execute_message out n;
  p.started <- true;
  Buffer.add_string out "H\000\000\000\004";
  W.flush c.w ctx;
  let error = ref None in
  let rec go () =
    let typ, at, _ = next c ctx in
    let b = c.w.rbuf in
    match typ with
    | 'D' ->
      let ncols = W.get_i16 b at in
      let pos = ref (at + 2) in
      for k = 0 to ncols - 1 do
        let len = W.get_i32 b !pos in
        pos := !pos + 4;
        if len < 0 then add Missing
        else begin
          add (try decode ctx p.ps.cols.(k) b !pos len with Too_big name -> error := Some [ "C", "22003"; "M", "the integer of " ^ name ^ " is past 63 bits" ]; Missing);
          pos := !pos + len
        end
      done;
      go ()
    | '2' -> go ()
    | 's' -> false
    | 'C' -> p.rows_changed <- changed (fst (cstring b at)); true
    | 'I' -> true
    | 'E' -> error := Some (fields b at); true
    | _ -> ignore (aside c typ b at); go ()
  in
  let finished = go () in
  if finished || !error <> None then begin
    p.finished <- true;
    sync c;
    W.flush c.w ctx;
    ignore (until_ready c ctx None)
  end;
  match !error with Some f -> raise (Server f) | None -> finished

(* Ends a stream before its end: Sync closes the portal. *)
let close_portal ctx c p =
  if not p.finished then begin
    p.finished <- true;
    if not p.started then Buffer.clear c.w.out;
    sync c;
    W.flush c.w ctx;
    ignore (until_ready c ctx None)
  end

(* -- COPY -- *)

(* A COPY begun, which the server answers by what it is: `In for FROM STDIN, which waits for CopyData; `Out for TO STDOUT,
   whose data comes; `Done with the rows of another, as TO a file of the server, already run. *)
let copy_begin ctx c text =
  (match Lex.one ~mysql:false text with Ok _ -> () | Error _ -> raise (Server [ "C", "statements"; "M", Messages.sql_statements.text ]));
  send c (frame 'Q' (fun b -> add_cstring b text));
  W.flush c.w ctx;
  let rec go n =
    let typ, at, _ = next c ctx in
    match typ with
    | 'G' -> `In
    | 'H' -> `Out
    | 'E' -> let f = fields c.w.rbuf at in ignore (until_ready c ctx None); raise (Server f)
    | 'C' -> go (changed (fst (cstring c.w.rbuf at)))
    | 'Z' -> c.status <- Bytes.get c.w.rbuf at; `Done n
    | _ -> ignore (aside c typ c.w.rbuf at); go n
  in
  go 0

(* Bytes of the data, in CopyData messages of at most 64 kB. *)
let copy_put ctx c data =
  let n = String.length data in
  let rec go at =
    if at < n then begin
      let size = min 65536 (n - at) in
      Buffer.add_char c.w.out 'd';
      W.add_i32 c.w.out (4 + size);
      Buffer.add_substring c.w.out data at size;
      if Buffer.length c.w.out >= 262144 then W.flush c.w ctx;
      go (at + size)
    end
  in
  go 0

(* The end of the data: CopyDone, or CopyFail with why, which rolls the COPY back. The rows copied. *)
let copy_end ctx c failure =
  (match failure with
   | None -> send c ('c', "")
   | Some why -> send c (frame 'f' (fun b -> add_cstring b why)));
  W.flush c.w ctx;
  let n = ref 0 and error = ref None in
  let rec go () =
    let typ, at, _ = next c ctx in
    match typ with
    | 'C' -> n := changed (fst (cstring c.w.rbuf at)); go ()
    | 'E' -> if !error = None then error := Some (fields c.w.rbuf at); go ()
    | 'Z' -> c.status <- Bytes.get c.w.rbuf at
    | _ -> ignore (aside c typ c.w.rbuf at); go ()
  in
  go ();
  match !error with Some f -> raise (Server f) | None -> !n

(* The next bytes of a COPY TO, about [most] of them, whole CopyData messages: Ok of them, or the rows copied once done. *)
let copy_next ctx c most =
  let out = Buffer.create (min most 65536) in
  let rec go () =
    if Buffer.length out >= most then `Data (Buffer.contents out)
    else begin
      let typ, at, len = next c ctx in
      match typ with
      | 'd' -> Buffer.add_subbytes out c.w.rbuf at len; go ()
      | 'c' -> go ()
      | 'C' ->
        let n = changed (fst (cstring c.w.rbuf at)) in
        ignore (until_ready c ctx None);
        if Buffer.length out > 0 then `Last (Buffer.contents out, n) else `Done n
      | 'E' -> let f = fields c.w.rbuf at in ignore (until_ready c ctx None); raise (Server f)
      | _ -> ignore (aside c typ c.w.rbuf at); go ()
    end
  in
  go ()

(* A row in COPY's text format: tab between values, \N for NULL, backslash escapes; a list an array literal, a map its
   JSON. *)
let copy_row ctx b (row : t array) =
  Array.iteri
    (fun k (v : t) ->
       if k > 0 then Buffer.add_char b '\t';
       let escaped s =
         String.iter
           (fun ch ->
              match ch with
              | '\\' -> Buffer.add_string b "\\\\"
              | '\t' -> Buffer.add_string b "\\t"
              | '\n' -> Buffer.add_string b "\\n"
              | '\r' -> Buffer.add_string b "\\r"
              | ch -> Buffer.add_char b ch)
           s
       in
       match v with
       | Missing -> Buffer.add_string b "\\N"
       | Int i -> Buffer.add_string b (string_of_int i)
       | Float x -> Buffer.add_string b (float_text x)
       | True -> Buffer.add_char b 't'
       | False -> Buffer.add_char b 'f'
       | Text s -> escaped s
       | Array _ -> let l = Buffer.create 64 in array_literal ctx k l v; escaped (Buffer.contents l)
       | Dict _ -> escaped (!json_text ctx v)
       | _ -> raise (Convert k))
    row;
  Buffer.add_char b '\n'

(* -- LISTEN -- *)

(* Waits for notifications on a connection that listens: those heard already, else the next ones. *)
let wait_notices ctx c =
  let rec go () =
    match c.notices with
    | [] ->
      let typ, at, _ = next c ctx in
      (match typ with
       | 'E' -> raise (Server (fields c.w.rbuf at))
       | _ -> ignore (aside c typ c.w.rbuf at));
      (* What else is already here comes with it. *)
      if c.w.rlen > c.w.rpos then go_more () else go ()
    | _ -> let l = List.rev c.notices in c.notices <- []; l
  and go_more () =
    if c.w.rlen - c.w.rpos >= 5 && c.w.rlen - c.w.rpos >= 1 + W.get_i32 c.w.rbuf (c.w.rpos + 1) then begin
      let typ, at, _ = next c ctx in
      (match typ with 'E' -> raise (Server (fields c.w.rbuf at)) | _ -> ignore (aside c typ c.w.rbuf at));
      go_more ()
    end
    else go ()
  in
  go ()

let quote_name name = "\"" ^ String.concat "\"\"" (String.split_on_char '"' name) ^ "\""

let simple c ctx text =
  send c (frame 'Q' (fun b -> add_cstring b text));
  W.flush c.w ctx;
  ready c ctx

let terminate c ctx =
  (try send c ('X', ""); W.flush c.w ctx with _ -> ());
  W.close c.w
