open Cesia
open Types

(* What ngtcp2's callbacks said, by endpoint, until its engine takes it, in order. The bytes of a stream join those it
   already has here, and an acknowledgment replaces the last one: a burst of 32 datagrams gives one event for a stream,
   not 32. By endpoint, as the fiber of an engine may lose its turn before it takes them: another's never sees them. *)
type data = { mutable flags : int; mutable pieces : string list }
type event = Data of int * int * data | Acked of int * int * int ref | Told of Types.t
type box = { mutable events : event list; data : (int * int, data) Hashtbl.t; acked : (int * int, int ref) Hashtbl.t }

let boxes : (int, box) Hashtbl.t = Hashtbl.create 8

let word at = Int64.to_int (C.peek at 8)

(* The user_data of a connection holds its number, then the address of its endpoint's secret. *)
let box_of endpoint =
  match Hashtbl.find_opt boxes endpoint with
  | Some b -> b
  | None ->
    let b = { events = []; data = Hashtbl.create 8; acked = Hashtbl.create 8 } in
    Hashtbl.replace boxes endpoint b;
    b

let box user = box_of (word (user + 8))
let number ctx name = function Int n -> n | v -> Runtime.fail ctx Type (Messages.need_number name (Value.describe v))

let addresses ctx name = function
  | Array { store = I v; _ } -> v
  | v -> Runtime.fail ctx Type (Messages.need_array name (Value.describe v))

let early = 2

(* recv_stream_data: conn, flags, stream, offset, data, length, user_data, the stream's own. *)
let heard value =
  let flags = value 1 and sid = value 2 and n = value 5 and user = value 6 in
  let piece = if n = 0 then "" else C.bytes_at (value 4) n in
  let b = box user in
  let key = word user, sid in
  match Hashtbl.find_opt b.data key with
  | Some d when d.flags land early = flags land early ->
    d.flags <- d.flags lor flags;
    d.pieces <- piece :: d.pieces
  | _ ->
    let d = { flags; pieces = [ piece ] } in
    Hashtbl.replace b.data key d;
    b.events <- Data (fst key, sid, d) :: b.events

(* acked_stream_data_offset: conn, stream, offset, length, user_data, the stream's own. *)
let acked value =
  let sid = value 1 and upto = value 2 + value 3 and user = value 4 in
  let b = box user in
  let key = word user, sid in
  match Hashtbl.find_opt b.acked key with
  | Some last -> last := max !last upto
  | None ->
    let last = ref upto in
    Hashtbl.replace b.acked key last;
    b.events <- Acked (fst key, sid, last) :: b.events

(* One closure of each, however many times std/quic is opened. *)
let once make =
  let made = ref None in
  fun ctx _ -> match !made with Some v -> v | None -> let v = make ctx in made := Some v; v

let heard = once (fun ctx -> C.direct_callback ctx C.[| Ptr; U32; I64; U64; Ptr; U64; Ptr; Ptr |] heard)
let acked = once (fun ctx -> C.direct_callback ctx C.[| Ptr; I64; U64; U64; Ptr; Ptr |] acked)

(* ngtcp2_conn_read_pkt and ngtcp2_conn_writev_stream, by their addresses. *)
let read = ref (fun _ -> 0)
let write = ref (fun _ -> 0)

let bind ctx (a : Types.t array) =
  read := C.(direct ctx (address_of ctx a.(0)) [| Ptr; Ptr; I32; Ptr; Ptr; U64; U64 |] I32);
  write := C.(direct ctx (address_of ctx a.(1)) [| Ptr; Ptr; I32; Ptr; Ptr; U64; Ptr; U32; I64; Ptr; U64; U64 |] I64);
  Missing

let told ctx a =
  let b = box (C.address_of ctx a.(0)) in
  b.events <- Told a.(1) :: b.events;
  Int 0

(* The events of an endpoint, by its secret, taken: what note was given, [connection; stream; flags; bytes] for bytes
   read, [connection; stream; offset] for bytes acknowledged. *)
let taken ctx a =
  let endpoint = number ctx "taken" a.(0) in
  match Hashtbl.find_opt boxes endpoint with
  | None -> Missing
  | Some b ->
    Hashtbl.remove boxes endpoint;
    let value = function
      | Told v -> v
      | Acked (id, sid, upto) -> Arrays.list [| Int id; Int sid; Int !upto |]
      | Data (id, sid, d) ->
        let bytes = match d.pieces with [ one ] -> one | l -> String.concat "" (List.rev l) in
        Runtime.pay_bytes ctx (String.length bytes);
        Arrays.list [| Int id; Int sid; Int d.flags; Text bytes |]
    in
    Arrays.list (Array.of_list (List.rev_map value b.events))

(* The BIO_MSG of datagram k, from 1: its bytes, then their count, at 8. *)
let message at k = at + (40 * (k - 1))

(* Is this datagram a short packet for this connection ID? *)
let is_for cid at =
  let n = String.length cid in
  word (at + 8) > n
  && let head = C.bytes_at (word at) (n + 1) in
  Char.code head.[0] < 128 && String.sub head 1 n = cid

(* absorb(conn, cid, slots, paths, messages, from, upto, room, info, now), addresses as numbers but conn: gives ngtcp2 the
   datagram [from], then those after it for the same connection, by its ID, or all of them with an ID of "" (a client's).
   [the next one, what ngtcp2 said of the last one read]. *)
let absorb ctx a =
  let int k = number ctx "absorb" a.(k) and conn = C.address_of ctx a.(0) and cid = Native.text_arg ctx "absorb" a.(1) in
  let slots = addresses ctx "absorb" a.(2) and paths = addresses ctx "absorb" a.(3) in
  let messages = int 4 and from = int 5 and upto = int 6 and room = int 7 and info = int 8 and now = int 9 in
  let rec go k =
    let at = message messages k in
    let size = word (at + 8) in
    Runtime.pay_bytes ctx size;
    let said = !read [| conn; paths.(k - 1); 1; info; slots.(k - 1); size; now |] in
    let said = ((said land 0xFFFFFFFF) lxor 0x80000000) - 0x80000000 in
    C.poke (at + 8) (Int64.of_int room);
    if said = 0 && k < upto && (cid = "" || is_for cid (message messages (k + 1))) then go (k + 1)
    else Arrays.list [| Int (k + 1); Int said |]
  in
  go from

(* emit(conn, slots, paths, messages, [info; room; written; vector], first, most, flags, stream, address, size, now):
   packets of one stream's bytes, from datagram [first] to [most], while ngtcp2 makes full ones. [the datagrams made,
   the bytes taken or -1 for none accepted, what ngtcp2 said last]. *)
let emit ctx a =
  let int k = number ctx "emit" a.(k) and conn = C.address_of ctx a.(0) in
  let slots = addresses ctx "emit" a.(1) and paths = addresses ctx "emit" a.(2) and given = addresses ctx "emit" a.(4) in
  let messages = int 3 and most = int 6 and flags = int 7 and sid = int 8 and now = int 11 in
  let info = given.(0) and room = given.(1) and written = given.(2) and vector = given.(3) in
  let rec go k made sent address size =
    C.poke vector (Int64.of_int address);
    C.poke (vector + 8) (Int64.of_int size);
    let count = if size > 0 then 1 else 0 in
    let said = !write [| conn; paths.(k - 1); 1; info; slots.(k - 1); room; written; flags; sid; vector; count; now |] in
    let took = if sid >= 0 then word written else -1 in
    let sent = if took >= 0 then max 0 sent + took else sent in
    if said > 0 then begin
      Runtime.pay_bytes ctx said;
      C.poke (message messages k + 8) (Int64.of_int said);
      if took > 0 && took < size && k < most then go (k + 1) (made + 1) sent (address + took) (size - took)
      else Arrays.list [| Int (made + 1); Int sent; Int said |]
    end
    else Arrays.list [| Int made; Int sent; Int said |]
  in
  go (int 5) 0 (-1) (int 9) (int 10)

let natives =
  [ "heard", Native.nat "heard" 0 0 heard;
    "ackedTo", Native.nat "ackedTo" 0 0 acked;
    "bind", Native.nat "bind" 2 2 bind;
    "note", Native.nat "note" 2 2 told;
    "taken", Native.nat "taken" 1 1 taken;
    "absorb", Native.nat "absorb" 10 10 absorb;
    "emit", Native.nat "emit" 12 12 emit ]
