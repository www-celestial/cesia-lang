open Cesia
open Types

(* The functions of OpenSSL, by their addresses, which std/tls finds by c.Symbol: only a program allowed to call OpenSSL
   has them. *)
type api = { clear : int; read : int; write : int; error : int; shutdown : int; free : int; bio_read : int; bio_write : int; control : int; memory : int }

type conn = { ssl : int; incoming : int; outgoing : int }

let api = ref None

(* The connections open, by a number never given twice: once one is closed, the fibers that still have its number find
   nothing, where the address of an SSL object may already be another's. *)
let conns : (int, conn) Hashtbl.t = Hashtbl.create 64
let next = ref 0

(* One buffer for the bytes of every connection, so that one at rest holds none: the 64 KB
   that a write takes at once fit in it, sealed. *)
let size = 67584
let room = lazy (C.room size)

(* What a BIO may keep of its memory once it is empty: past it, it is given back. *)
let small = 8192

let i32 x = ((x land 0xFFFFFFFF) lxor 0x80000000) - 0x80000000
let control a bio command arg p = C.call_ints a.control [| bio; command; arg; p |]
let pending a bio = control a bio 10 0 0

let shrink a bio =
  let at = Lazy.force room in
  ignore (control a bio 115 0 at);
  (* BUF_MEM: its length, its data, and at 16 the bytes it holds. A new one takes its place, BIO_set_mem_buf. *)
  let buffer = Int64.to_int (String.get_int64_ne (C.bytes_at at 8) 0) in
  if String.get_int64_ne (C.bytes_at (buffer + 16) 8) 0 > Int64.of_int small then
    ignore (control a bio 114 1 (C.call_ints a.memory [||]))

(* What OpenSSL has to send. *)
let drain a c =
  match pending a c.outgoing with
  | 0 -> ""
  | n ->
    let at = Lazy.force room in
    let piece () = C.bytes_at at (max 0 (i32 (C.call_ints a.bio_read [| c.outgoing; at; size |]))) in
    let s =
      if n <= size then piece ()
      else begin
        let out = Buffer.create n in
        while Buffer.length out < n do Buffer.add_string out (piece ()) done;
        Buffer.contents out
      end
    in
    if n > small then shrink a c.outgoing;
    s

let feed a c s = if s <> "" then ignore (C.call_text a.bio_write c.incoming s (String.length s))

(* The bytes OpenSSL deciphered, as many records as the buffer holds, or the number of SSL_get_error. *)
let opened a c =
  ignore (C.call_ints a.clear [||]);
  let at = Lazy.force room in
  let rec go had =
    let n = i32 (C.call_ints a.read [| c.ssl; at + had; size - had |]) in
    if n <= 0 then had, n
    else if size - had - n >= 16384 && pending a c.incoming > 0 then go (had + n)
    else had + n, n
  in
  let r = match go 0 with 0, n -> Int (i32 (C.call_ints a.error [| c.ssl; n |])) | had, _ -> Text (C.bytes_at at had) in
  (* At once, not at the next read, which a program at rest may not make. *)
  if pending a c.incoming = 0 then shrink a c.incoming;
  r

let sealed a c s =
  ignore (C.call_ints a.clear [||]);
  if i32 (C.call_text a.write c.ssl s (String.length s)) <= 0 then Missing else Text (drain a c)

let id ctx name = function Int id -> id | v -> Runtime.fail ctx Type (Messages.need_number name (Value.describe v))

(* Missing for a connection that was closed. *)
let on name f =
  Native.nat name 2 2 (fun ctx a ->
      let s = Native.text_arg ctx name a.(1) in
      Runtime.pay_bytes ctx (String.length s);
      match !api, Hashtbl.find_opt conns (id ctx name a.(0)) with
      | Some api, Some c ->
        let r = f api c s in
        (match r with Text t -> Runtime.pay_bytes ctx (String.length t) | _ -> ());
        r
      | _ -> Missing)

let bind ctx (a : Types.t array) =
  let p k = C.address_of ctx a.(k) in
  api := Some { clear = p 0; read = p 1; write = p 2; error = p 3; shutdown = p 4; free = p 5; bio_read = p 6; bio_write = p 7; control = p 8; memory = p 9 };
  Missing

let hold ctx (a : Types.t array) =
  incr next;
  Hashtbl.replace conns !next { ssl = C.address_of ctx a.(0); incoming = C.address_of ctx a.(1); outgoing = C.address_of ctx a.(2) };
  Int !next

(* Frees a connection's objects, once: false for one already closed. *)
let release ctx (a : Types.t array) =
  let id = id ctx "release" a.(0) in
  match !api, Hashtbl.find_opt conns id with
  | Some api, Some c -> Hashtbl.remove conns id; ignore (C.call_ints api.free [| c.ssl |]); True
  | _ -> False

let natives =
  [ "bind", Native.nat "bind" 10 10 bind;
    "hold", Native.nat "hold" 3 3 hold;
    "release", Native.nat "release" 1 1 release;
    "feed", on "feed" (fun a c s -> feed a c s; Text "");
    "opened", on "opened" (fun a c s -> feed a c s; opened a c);
    "sealed", on "sealed" sealed;
    "drained", on "drained" (fun a c _ -> Text (drain a c));
    "goodbye", on "goodbye" (fun a c _ ->
        ignore (C.call_ints a.clear [||]);
        ignore (C.call_ints a.shutdown [| c.ssl |]);
        Text (drain a c)) ]
