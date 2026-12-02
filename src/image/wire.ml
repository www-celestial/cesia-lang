(* The messages between the parent and its worker: a length of 4 bytes, then values, each a tag and its bytes. The parent
   trusts nothing the worker says: every read is bounded by the message, every length by what is left of it. *)

type v = Int of int | Float of float | Text of string | Bool of bool | None

exception Bad of string

let add_u32 b n = Buffer.add_int32_le b (Int32.of_int n)

let add b = function
  | Int n -> Buffer.add_char b 'i'; Buffer.add_int64_le b (Int64.of_int n)
  | Float x -> Buffer.add_char b 'f'; Buffer.add_int64_le b (Int64.bits_of_float x)
  | Text s -> Buffer.add_char b 't'; add_u32 b (String.length s); Buffer.add_string b s
  | Bool x -> Buffer.add_char b (if x then 'T' else 'F')
  | None -> Buffer.add_char b 'n'

(* A message: its values, after their count and the length of the whole. *)
let message vs =
  let b = Buffer.create 256 in
  add_u32 b 0;
  add_u32 b (List.length vs);
  List.iter (add b) vs;
  let s = Buffer.to_bytes b in
  Bytes.set_int32_le s 0 (Int32.of_int (Bytes.length s - 4));
  Bytes.unsafe_to_string s

let most = 1 lsl 24  (* bytes of a message: the bytes of images go through the shared memory, never here *)

(* The values of a message body, at most [most] bytes. *)
let values s =
  let n = String.length s and at = ref 0 in
  let need k = if !at + k > n then raise (Bad "a message cut short") in
  let u32 () = need 4; let x = Int32.to_int (String.get_int32_le s !at) land 0xFFFFFFFF in at := !at + 4; x in
  let i64 () = need 8; let x = String.get_int64_le s !at in at := !at + 8; x in
  let count = u32 () in
  if count > n then raise (Bad "too many values");
  List.init count (fun _ ->
      need 1;
      let tag = s.[!at] in
      incr at;
      match tag with
      | 'i' -> Int (Int64.to_int (i64 ()))
      | 'f' -> Float (Int64.float_of_bits (i64 ()))
      | 't' -> let k = u32 () in need k; let t = String.sub s !at k in at := !at + k; Text t
      | 'T' -> Bool true
      | 'F' -> Bool false
      | 'n' -> None
      | _ -> raise (Bad "an unknown value"))

let show = function
  | Int n -> string_of_int n
  | Float x -> string_of_float x
  | Text s -> Printf.sprintf "%S" s
  | Bool b -> string_of_bool b
  | None -> "missing"
