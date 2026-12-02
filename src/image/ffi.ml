(* C functions called from OCaml through the C layer of src/sys: [cesia_call] for a call of at most six words, integers
   or doubles, which allocates nothing and passes OCaml texts as pointers; libffi for the variadic functions of libvips,
   whose options end with a NULL. *)

external call : int -> int -> Bytes.t -> string array -> int -> unit = "cesia_call" [@@noalloc]
external dlopen : string -> int = "cesia_dlopen"
external dlsym : int -> string -> int = "cesia_dlsym"
external dlerror : unit -> string = "cesia_dlerror"
external cstring : int -> string = "cesia_cstring"
external bytes_at : int -> int -> string = "cesia_bytes"
external strdup : string -> int = "cesia_strdup"
external free : int -> unit = "cesia_free"
external peek : int -> int -> int64 = "cesia_peek"
external poke : int -> int64 -> unit = "cesia_poke"
external ffi_load : unit -> int = "cesia_ffi_load"
external ffi_type : int -> int -> int = "cesia_ffi_type"
external ffi_cif : int -> int -> int array -> int -> int = "cesia_ffi_cif"
external ffi_invoke : int -> int -> Bytes.t -> int -> int -> unit = "cesia_ffi_invoke"

exception Missing_symbol of string

(* Six words of arguments, then the result, as cesia_call reads them. One program thread calls: the parent's fibers
   take turns, and the worker runs one request at a time. *)
let slots = Bytes.make 56 '\000'
let texts = Array.make 6 ""
let set k x = Bytes.set_int64_ne slots (k * 8) (Int64.of_int x)
let raw () = Bytes.get_int64_ne slots 48
let shape n mask = ((1 lsl n) - 1 + mask) * 2

(* [run f n tm]: f of n integer words; a bit k of [tm] passes texts.(k), an OCaml text, as a pointer. *)
let run f n tm =
  call f (shape n 0) slots texts tm;
  for k = 0 to 5 do if tm land (1 lsl k) <> 0 then texts.(k) <- "" done;
  raw ()

(* Results: a word (a pointer, a size), or a C int, whose high half the register may hold anything in. *)
let word r = Int64.to_int r
let int32 r = Int32.to_int (Int64.to_int32 r)
let c0 f = word (run f 0 0)
let c1 f a = set 0 a; word (run f 1 0)
let c2 f a b = set 0 a; set 1 b; word (run f 2 0)
let c3 f a b c = set 0 a; set 1 b; set 2 c; word (run f 3 0)
let c4 f a b c d = set 0 a; set 1 b; set 2 c; set 3 d; word (run f 4 0)
let c5 f a b c d e = set 0 a; set 1 b; set 2 c; set 3 d; set 4 e; word (run f 5 0)
let c6 f a b c d e g = set 0 a; set 1 b; set 2 c; set 3 d; set 4 e; set 5 g; word (run f 6 0)

(* [t1 f s]: f called with the OCaml text s, which C reads ended by its 0 byte, as OCaml keeps one past every text. *)
let t1 f s = texts.(0) <- s; word (run f 1 1)
let t2 f s b = texts.(0) <- s; set 1 b; word (run f 2 1)
let t3 f a s c = set 0 a; texts.(1) <- s; set 2 c; word (run f 3 2)

(* memcpy(address, s, length s): the one copy of a source into the shared memory. *)
let memcpy = ref 0
let copy_in address s = ignore (t3 !memcpy address s (String.length s))

(* libffi: a variadic call, its signature prepared once. *)
type arg = I of int  (** a C int *) | L of int  (** 64 bits: a size *) | P of int  (** a pointer *) | D of float | S of string

let table = ref 0
let cifs : (string, int) Hashtbl.t = Hashtbl.create 64
let code = function I _ -> 'i' | L _ -> 'l' | P _ | S _ -> 'p' | D _ -> 'd'
let ffi_code = function 'i' -> 6 | 'l' -> 8 | 'p' -> 11 | 'd' -> 10 | _ -> 0

(* Names of options, kept in C for the program's life: a few dozen. *)
let interned : (string, int) Hashtbl.t = Hashtbl.create 64
let name s = match Hashtbl.find_opt interned s with
  | Some p -> P p
  | None -> let p = strdup s in Hashtbl.replace interned s p; P p

let load_ffi () =
  if !table = 0 then table := ffi_load ();
  !table <> 0

(* [vcall f ~fixed args]: f(args), whose first [fixed] arguments are its fixed ones; a C int result. *)
let vcall ?(ret = 'i') f ~fixed args =
  if !table = 0 then raise (Missing_symbol "libffi");
  let args = Array.of_list args in
  let n = Array.length args in
  let key = String.make 1 ret ^ string_of_int fixed ^ String.init n (fun k -> code args.(k)) in
  let cif =
    match Hashtbl.find_opt cifs key with
    | Some c -> c
    | None ->
      let c = ffi_cif !table (ffi_type !table (ffi_code ret)) (Array.map (fun a -> ffi_type !table (ffi_code (code a))) args) fixed in
      if c = 0 then raise (Missing_symbol ("a signature " ^ key));
      Hashtbl.replace cifs key c;
      c
  in
  let b = Bytes.make ((n + 1) * 8) '\000' in
  let temps = ref [] in
  Array.iteri
    (fun k a ->
       let w =
         match a with
         | I x | L x | P x -> Int64.of_int x
         | D x -> Int64.bits_of_float x
         | S s -> let p = strdup s in temps := p :: !temps; Int64.of_int p
       in
       Bytes.set_int64_ne b (k * 8) w)
    args;
  ffi_invoke cif f b 0 0;
  List.iter free !temps;
  let r = Bytes.get_int64_ne b (n * 8) in
  if ret = 'i' then int32 r else Int64.to_int r

(* A C buffer of 8-byte cells, for the results C writes through pointers: VipsImage **out, size_t *len. *)
let cells n = strdup (String.make ((8 * n) - 1) '\000')
let cell p k = Int64.to_int (peek (p + (8 * k)) 8)
let set_cell p k x = poke (p + (8 * k)) (Int64.of_int x)

let sym lib s =
  let a = dlsym lib s in
  if a = 0 then raise (Missing_symbol s);
  a
