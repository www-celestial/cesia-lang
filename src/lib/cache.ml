open Ast

(* Below this, the sources parse faster than their entry is found, read and checked. *)
let least = 512

type store = { build : string; map : string -> (int * (int -> int -> string)) option; write : string -> string -> unit }

let store = ref None

(* The digests of the sources, only once an entry is there to check, or one is written. *)
type slot = { name : string; kept : store; nesting : int; digests : string list Lazy.t; paths : string list }
type place = { first : int; count : int; natives : int option; used : int array; package : int -> int array }
type use = { upath : string; ualias : string; upos : Pos.t; unames : string list; uimports : string list }

(* An entry that isn't what it should be: it is not used. *)
exception Bad

(* A source of the binary itself changes only with the build: it needs no digest, and its length comes from a table, as
   reading it would bring the binary's pages around it into the process. The name of an entry holds the build, so that
   two versions of Cesia used in turn keep each its own entry instead of writing over the other's at each run. *)
let slot ~key ~nesting ~fixed sources =
  let size (_, s) = match fixed s with Some k -> k | None -> String.length s in
  match !store with
  | Some kept when List.fold_left (fun n src -> n + size src) 0 sources >= least ->
    let digest (_, src) = if Option.is_some (fixed src) then "" else Digest.BLAKE128.string src in
    let name = Digest.BLAKE128.to_hex (Digest.BLAKE128.string (kept.build ^ "\000" ^ key)) in
    Some { name; kept; nesting; digests = lazy (List.map digest sources); paths = List.map fst sources }
  | _ -> None

(* The module numbers of a binding, relative to the package: (0, 0) the core, (1, j) its file j or, at j = count, its
   natives, (u + 2, j) the module j from the end of the package of its use u. A package of std/ keeps its natives last,
   and its Cesia code, which loads only for a file that names something of it, goes before them: counted from the end, a
   module has the same place whether or not another package of the run loaded that code first. *)
let rel p m =
  if m = 0 then 0, 0
  else if m >= p.first && m < p.first + p.count then 1, m - p.first
  else if p.natives = Some m then 1, p.count
  else
    let rec dep u =
      if u >= Array.length p.used then raise Exit
      else
        let modules = if p.used.(u) < 0 then [||] else p.package p.used.(u) in
        match Array.find_index (Int.equal m) modules with
        | Some j -> u + 2, Array.length modules - 1 - j
        | None -> dep (u + 1)
    in
    dep 0

(* Each module is placed once: every module a package names comes before its own last one. *)
let memo p =
  let seen = Array.make (p.first + p.count + 1) None in
  fun m ->
    if m < 0 || m >= Array.length seen then rel p m
    else match seen.(m) with Some r -> r | None -> let r = rel p m in seen.(m) <- Some r; r

let abs p u j =
  match u with
  | 0 when j = 0 -> 0
  | 1 when j >= 0 && j < p.count -> p.first + j
  | 1 when j = p.count -> (match p.natives with Some n -> n | None -> raise Bad)
  | _ when u >= 2 && u - 2 < Array.length p.used ->
    let modules = p.package p.used.(u - 2) in
    let n = Array.length modules in
    if j >= 0 && j < n then modules.(n - 1 - j) else raise Bad
  | _ -> raise Bad

(* An entry: these 8 bytes, the checksum of its head, the length of its head, its head, which holds the length of its
   tail, then its tail: the record of each function whose body is read at its first need, which only that need reads and
   checks. *)
let magic = "Cesia\000L5"

(* The checksum of an entry: XXH64 of Yann Collet, seed 0, as zstd and lz4 check their frames. It finds a damaged or cut
   entry, as BLAKE2b-128 did, 7 times faster here (4.1 GB/s against 0.57: 32 µs for the 133 KB of std/plot); neither
   keeps out someone who can write the folder, who can write an entry and its sum, and the folder is the person's own.
   The digests of the sources stay BLAKE2b's: they say that the code that runs is the code on the disk. *)
let p1 = 0x9E3779B185EBCA87L and p2 = 0xC2B2AE3D27D4EB4FL and p3 = 0x165667B19E3779F9L
and p4 = 0x85EBCA77C2B2AE63L and p5 = 0x27D4EB2F165667C5L

let[@inline] rotl x r = Int64.logor (Int64.shift_left x r) (Int64.shift_right_logical x (64 - r))
let[@inline] round acc x = Int64.mul (rotl (Int64.add acc (Int64.mul x p2)) 31) p1
let[@inline] merge acc v = Int64.add (Int64.mul (Int64.logxor acc (round 0L v)) p1) p4

let checksum s off len =
  let stop = off + len and p = ref off in
  let h =
    if len < 32 then p5
    else begin
      let v1 = ref (Int64.add p1 p2) and v2 = ref p2 and v3 = ref 0L and v4 = ref (Int64.neg p1) in
      while !p + 32 <= stop do
        v1 := round !v1 (String.get_int64_le s !p);
        v2 := round !v2 (String.get_int64_le s (!p + 8));
        v3 := round !v3 (String.get_int64_le s (!p + 16));
        v4 := round !v4 (String.get_int64_le s (!p + 24));
        p := !p + 32
      done;
      let h = Int64.add (Int64.add (rotl !v1 1) (rotl !v2 7)) (Int64.add (rotl !v3 12) (rotl !v4 18)) in
      merge (merge (merge (merge h !v1) !v2) !v3) !v4
    end
  in
  let h = ref (Int64.add h (Int64.of_int len)) in
  while !p + 8 <= stop do
    h := Int64.add (Int64.mul (rotl (Int64.logxor !h (round 0L (String.get_int64_le s !p))) 27) p1) p4;
    p := !p + 8
  done;
  if !p + 4 <= stop then begin
    let x = Int64.logand (Int64.of_int32 (String.get_int32_le s !p)) 0xFFFFFFFFL in
    h := Int64.add (Int64.mul (rotl (Int64.logxor !h (Int64.mul x p1)) 23) p2) p3;
    p := !p + 4
  end;
  while !p < stop do
    h := Int64.mul (rotl (Int64.logxor !h (Int64.mul (Int64.of_int (Char.code s.[!p])) p5)) 11) p1;
    incr p
  done;
  let h = !h in
  let h = Int64.mul (Int64.logxor h (Int64.shift_right_logical h 33)) p2 in
  let h = Int64.mul (Int64.logxor h (Int64.shift_right_logical h 29)) p3 in
  Int64.logxor h (Int64.shift_right_logical h 32)

(* Writing. The texts of the head are written once, at its start, and so are those that only a record uses, at the start
   of the record: a text is named by its number, even in the table of the head, odd in that of its record. *)
module Out = struct
  (* A place is written as its distance from the one before, most often a byte, and so is the number of a node: the
     parser numbers the nodes as it ends them, so a node and the one written after it are most often close. *)
  type out = {
    mutable b : Bytes.t;
    mutable n : int;
    strings : (string, int) Hashtbl.t;
    own : (string, int) Hashtbl.t;  (* the texts of the record being written; [strings] itself in the head *)
    tail : Buffer.t;
    rel : int -> int * int;
    mutable last : int;
    mutable last_id : int;
  }

  let grow o k =
    let b = Bytes.create (2 * (Bytes.length o.b + k)) in
    Bytes.blit o.b 0 b 0 o.n;
    o.b <- b

  let[@inline] byte o c =
    if o.n = Bytes.length o.b then grow o 1;
    Bytes.set o.b o.n (Char.chr c);
    o.n <- o.n + 1
  let rec uint o n = if n land lnot 127 = 0 then byte o n else (byte o (n land 127 lor 128); uint o (n lsr 7))
  let int o n = uint o ((n lsl 1) lxor (n asr 62))
  let bool o x = byte o (if x then 1 else 0)
  let pos o p = int o (p - o.last); o.last <- p

  let raw o s =
    let k = String.length s in
    uint o k;
    if o.n + k > Bytes.length o.b then grow o k;
    Bytes.blit_string s 0 o.b o.n k;
    o.n <- o.n + k

  let number t s = match Hashtbl.find_opt t s with Some i -> i | None -> let i = Hashtbl.length t in Hashtbl.add t s i; i

  let str o s =
    match Hashtbl.find_opt o.strings s with
    | Some i -> uint o (2 * i)
    | None when o.own == o.strings -> uint o (2 * number o.strings s)
    | None -> uint o ((2 * number o.own s) + 1)

  let i64 o x =
    if o.n + 8 > Bytes.length o.b then grow o 8;
    Bytes.set_int64_le o.b o.n x;
    o.n <- o.n + 8

  let opt f o = function None -> byte o 0 | Some x -> byte o 1; f o x
  let arr f o a = uint o (Array.length a); Array.iter (f o) a
  let list f o l = uint o (List.length l); List.iter (f o) l

  let binding o = function
    | Unresolved -> byte o 0
    | Local i -> byte o 1; uint o i
    | Cell { m; k; stable } ->
      let u, j = o.rel m in
      byte o (if stable then 3 else 2);
      uint o u;
      uint o j;
      uint o k

  let name o (n : name) = str o n.text; binding o n.b
  let binop o op =
    byte o (match op with Add -> 0 | Sub -> 1 | Mul -> 2 | Div -> 3 | Pow -> 4 | Eq -> 5 | Ne -> 6 | Lt -> 7 | Le -> 8 | Gt -> 9 | Ge -> 10)

  let ptype o t =
    pos o t.tpos; opt str o t.tpkg; str o t.tname; bool o t.topt; bool o t.tbang; binding o t.tb

  let rec expr o (x : expr) = int o (x.id - o.last_id); o.last_id <- x.id; pos o x.pos; node o x.e

  and block o b = arr expr o b

  and node o = function
    | Lint n -> byte o 0; int o n
    | Lfloat x -> byte o 1; i64 o (Int64.bits_of_float x)
    | Lbool x -> byte o 2; bool o x
    | Lmissing -> byte o 3
    | Ltext s -> byte o 4; str o s
    | Interp parts ->
      byte o 5;
      arr (fun o -> function Lit s -> byte o 0; str o s | Hole e -> byte o 1; expr o e) o parts
    | Var n -> byte o 6; name o n
    | Bin (op, a, b) -> byte o 7; binop o op; expr o a; expr o b
    | Neg a -> byte o 8; expr o a
    | Not a -> byte o 9; expr o a
    | And (a, b) -> byte o 10; expr o a; expr o b
    | Or (a, b) -> byte o 11; expr o a; expr o b
    | Call c ->
      byte o 12;
      expr o c.callee;
      arr (fun o (a : arg) -> opt str o a.aname; expr o a.value) o c.args;
      bool o c.self_tail
    | Assign (n, v) -> byte o 13; name o n; expr o v
    | If (c, a, b) -> byte o 14; expr o c; block o a; block o b
    | While { cond; body; has_break } -> byte o 15; expr o cond; block o body; bool o has_break
    | Break -> byte o 16
    | Return r -> byte o 17; opt expr o r.rvalue; bool o r.tail
    | Lambda f -> byte o 18; func false o f
    | Fn_def (n, f) -> byte o 19; name o n; func false o f
    | Range (a, b) -> byte o 20; expr o a; expr o b
    | In_op (a, b) -> byte o 21; expr o a; expr o b
    | Array_lit rows -> byte o 22; arr block o rows
    | Comp { cbody; cvar; csrc; cguard } -> byte o 23; expr o cbody; name o cvar; expr o csrc; opt expr o cguard
    | Index (b, ixs, u) -> byte o 24; expr o b; arr index o ixs; bool o u
    | Field (b, s) -> byte o 25; expr o b; str o s
    | Struct_lit { sname; sfields } -> byte o 26; opt str o sname; arr (fun o (s, e) -> str o s; expr o e) o sfields
    | End_index -> byte o 27
    | For { var; iter; fbody; f_break } -> byte o 28; name o var; expr o iter; block o fbody; bool o f_break
    | Set { root; path; value } ->
      byte o 29;
      name o root;
      let step o s =
        pos o s.sp;
        match s.sk with Sindex (ixs, u) -> byte o 0; arr index o ixs; bool o u | Sfield f -> byte o 1; str o f
      in
      arr step o path;
      expr o value
    | Destructure (p, v) -> byte o 30; pat o p; expr o v
    | Match { subject; arms } ->
      byte o 31; expr o subject; arr (fun o a -> pat o a.pt; opt expr o a.guard; expr o a.abody) o arms
    | Use { upath; ualias; unamed } -> byte o 32; str o upath; str o ualias; list (fun o i -> str o i.local; str o i.orig; pos o i.ipos) o unamed
    | Interface i -> byte o 33; iface o i
    | Question a -> byte o 34; expr o a
    | Hook h -> byte o 35; str o (Bytes.to_string h.live)
    | Bang a -> byte o 36; expr o a

  and index o = function All -> byte o 0 | Ix e -> byte o 1; expr o e

  and pat o = function
    | Pname n -> byte o 0; name o n
    | Pwild -> byte o 1
    | Plit e -> byte o 2; expr o e
    | Parray ps -> byte o 3; arr pat o ps
    | Pstruct fs -> byte o 4; arr (fun o (s, p) -> str o s; pat o p) o fs
    | Pcons c -> byte o 5; opt str o c.cpkg; str o c.cname; arr pat o c.cargs; pos o c.cpos

  and param o p = str o p.pname; opt expr o p.default; opt ptype o p.ptype

  and iface o i = str o i.iname; arr (fun o (s, ps, r) -> str o s; arr param o ps; opt ptype o r) o i.imethods

  (* A body is read at its first need, but that of a file, which runs at once, and that of a struct, which the load
     reads. The names of its variables and those that can be read unset go with it, to its record in the tail, with its
     places counted from its header; the header says where the record is, its length and its checksum. A function
     inside goes to a record of its own, written before. *)
  and func now o f =
    str o f.fname; arr param o f.params; opt ptype o f.ret; uint o f.nnodes; pos o f.fpos; uint o f.nvars;
    arr (fun o (a, b) -> uint o a; uint o b) o f.captures; bool o f.has_return; bool o f.has_self_tail; int o f.kept;
    arr int o f.cell_of; arr int o f.export_of; opt (arr binding) o f.no_number;
    let rest o = arr str o f.var_names; arr bool o f.maybe_undef; block o (Lazy.force f.body) in
    if now || Resolve.struct_fields f <> None then (byte o 0; rest o)
    else begin
      let r = { o with b = Bytes.create 256; n = 0; own = Hashtbl.create 16 } in
      rest r;
      let texts = Array.make (Hashtbl.length r.own) "" in
      Hashtbl.iter (fun s j -> texts.(j) <- s) r.own;
      let t = { r with b = Bytes.create 256; n = 0 } in
      arr raw t texts;
      let record = Bytes.sub_string t.b 0 t.n ^ Bytes.sub_string r.b 0 r.n in
      byte o 1;
      uint o (Buffer.length o.tail);
      uint o (String.length record);
      i64 o (checksum record 0 (String.length record));
      Buffer.add_string o.tail record
    end

  let use o u = str o u.upath; str o u.ualias; pos o u.upos; list str o u.unames; list str o u.uimports

  (* A hoisted function or an interface is the one of a definition of the file: it is kept as its place in the body, so
     that it stays the same value once read. They come in the order of the body. *)
  let layout o (fn : func) (l : layout) =
    let at = ref 0 and body = Lazy.force fn.body in
    let place found =
      while !at < Array.length body && not (found body.(!at).e) do incr at done;
      if !at = Array.length body then raise Exit;
      uint o !at
    in
    arr (fun o (k, f) -> uint o k; place (function Fn_def (_, g) -> g == f | _ -> false)) o l.hoisted;
    list (fun o (s, n, static, k) -> str o s; str o n; bool o static; uint o k) o l.methods;
    at := 0;
    list (fun o (k, i) -> uint o k; place (function Interface j -> j == i | _ -> false)) o l.interfaces

end

(* Function [f] in the tree [fn] of its file resolved again: the one defined at its place, of its name and sizes. *)
let find (fn : func) (f : func) =
  let exception Found of func in
  let rec func (g : func) =
    if g.fpos = f.fpos && String.equal g.fname f.fname && g.nnodes = f.nnodes && g.nvars = f.nvars then raise (Found g);
    Array.iter (fun (p : param) -> Option.iter expr p.default) g.params;
    Array.iter expr (Lazy.force g.body)
  and expr (e : expr) = match e.e with Lambda g | Fn_def (_, g) -> func g | _ -> Resolve.children expr e in
  match func fn with () -> None | exception Found g -> Some g

let ready (f : func) = ignore (Lazy.force f.body); f

(* Reading, with every count and number checked against what is left: a wrong entry raises, never more. *)
module In = struct
  (* The entry the records are copied from: [part], the place of its tail and its size, and [drop], which removes it. *)
  type src = { part : int -> int -> string; tail : int; size : int; drop : unit -> unit }

  (* [file] names the file whose tree is read, and [again] gives it resolved again from its source, for a body whose
     record doesn't read. *)
  type inp = { s : string; mutable p : int; strs : string array; mutable own : string array; mutable abs : int -> int -> int;
               mutable last : int; mutable last_id : int; mutable file : string; src : src; mutable again : unit -> func }

  let[@inline] byte d =
    let c = Char.code d.s.[d.p] in
    d.p <- d.p + 1;
    c

  let rec more d acc shift =
    let c = byte d in
    if c < 128 then acc lor (c lsl shift)
    else if shift > 56 then raise Bad
    else more d (acc lor ((c land 127) lsl shift)) (shift + 7)

  let[@inline] uint d = let c = byte d in if c < 128 then c else more d (c land 127) 7

  let[@inline] int d = let z = uint d in (z lsr 1) lxor -(z land 1)
  let pos d = let p = d.last + int d in d.last <- p; p
  let[@inline] bool d = match byte d with 0 -> false | 1 -> true | _ -> raise Bad
  let count d = let n = uint d in if n < 0 || n > String.length d.s - d.p then raise Bad else n

  let str d = let z = uint d in if z land 1 = 0 then d.strs.(z lsr 1) else d.own.(z lsr 1)
  let raw d = let n = count d in let s = String.sub d.s d.p n in d.p <- d.p + n; s

  (* The texts at the start of an entry, into an array made of "" then filled: one made of a young text, past 256, would
     cost a young collection. *)
  let texts d = let n = count d in let a = Array.make n "" in for i = 0 to n - 1 do a.(i) <- raw d done; a

  (* So is an array past 256 made of any young value, as Array.init makes it: a file of more than 256 statements or
     functions paid three young collections at each load, each promoting all that was read. One that long is read in
     pieces of 256, young, which Array.concat joins into the major heap with no collection. *)
  let long n f =
    let rec pieces left acc =
      if left = 0 then Array.concat (List.rev acc)
      else let k = min 256 left in let p = Array.init k (fun _ -> f ()) in pieces (left - k) (p :: acc)
    in
    pieces n []

  let i64 d = let x = String.get_int64_le d.s d.p in d.p <- d.p + 8; x
  let opt f d = match byte d with 0 -> None | 1 -> Some (f d) | _ -> raise Bad
  let arr f d = let n = count d in if n <= 256 then Array.init n (fun _ -> f d) else long n (fun () -> f d)
  let list f d = let n = count d in List.init n (fun _ -> f d)

  let binding d =
    match byte d with
    | 0 -> Unresolved
    | 1 -> Local (uint d)
    | (2 | 3) as t ->
      let u = uint d in
      let j = uint d in
      let k = uint d in
      Cell { m = d.abs u j; k; stable = t = 3 }
    | _ -> raise Bad

  let name d = let text = str d in let b = binding d in { text; b }
  let binops = [| Add; Sub; Mul; Div; Pow; Eq; Ne; Lt; Le; Gt; Ge |]
  let binop d = let i = byte d in if i < Array.length binops then binops.(i) else raise Bad

  let ptype d =
    let tpos = pos d in
    let tpkg = opt str d in
    let tname = str d in
    let topt = bool d in
    let tbang = bool d in
    let tb = binding d in
    { tpos; tpkg; tname; topt; tbang; tb }

  let rec expr d =
    let id = d.last_id + int d in
    d.last_id <- id;
    let pos = pos d in
    let e = node d in
    { id; pos; e }

  (* Most blocks hold one or two expressions: an array written out costs no call of the runtime. *)
  and block d =
    match count d with
    | 0 -> [||]
    | 1 -> [| expr d |]
    | 2 -> let a = expr d in let b = expr d in [| a; b |]
    | n when n <= 256 ->
      let a = expr d in
      let b = Array.make n a in
      for i = 1 to n - 1 do b.(i) <- expr d done;
      b
    | n -> long n (fun () -> expr d)

  and two d = let a = expr d in let b = expr d in a, b

  and node d =
    match byte d with
    | 0 -> Lint (int d)
    | 1 -> Lfloat (Int64.float_of_bits (i64 d))
    | 2 -> Lbool (bool d)
    | 3 -> Lmissing
    | 4 -> Ltext (str d)
    | 5 -> Interp (arr (fun d -> match byte d with 0 -> Lit (str d) | 1 -> Hole (expr d) | _ -> raise Bad) d)
    | 6 -> Var (name d)
    | 7 -> let op = binop d in let a, b = two d in Bin (op, a, b)
    | 8 -> Neg (expr d)
    | 9 -> Not (expr d)
    | 10 -> let a, b = two d in And (a, b)
    | 11 -> let a, b = two d in Or (a, b)
    | 12 ->
      let callee = expr d in
      let args = arr (fun d -> let aname = opt str d in let value = expr d in ({ aname; value } : arg)) d in
      let self_tail = bool d in
      Call { callee; args; self_tail }
    | 13 -> let n = name d in Assign (n, expr d)
    | 14 -> let c = expr d in let a = block d in let b = block d in If (c, a, b)
    | 15 -> let cond = expr d in let body = block d in let has_break = bool d in While { cond; body; has_break }
    | 16 -> Break
    | 17 -> let rvalue = opt expr d in let tail = bool d in Return { rvalue; tail }
    | 18 -> Lambda (func d)
    | 19 -> let n = name d in Fn_def (n, func d)
    | 20 -> let a, b = two d in Range (a, b)
    | 21 -> let a, b = two d in In_op (a, b)
    | 22 -> Array_lit (arr block d)
    | 23 ->
      let cbody = expr d in
      let cvar = name d in
      let csrc = expr d in
      let cguard = opt expr d in
      Comp { cbody; cvar; csrc; cguard }
    | 24 -> let b = expr d in let ixs = arr index d in let u = bool d in Index (b, ixs, u)
    | 25 -> let b = expr d in Field (b, str d)
    | 26 ->
      let sname = opt str d in
      let sfields = arr (fun d -> let s = str d in s, expr d) d in
      Struct_lit { sname; sfields }
    | 27 -> End_index
    | 28 ->
      let var = name d in
      let iter = expr d in
      let fbody = block d in
      let f_break = bool d in
      For { var; iter; fbody; f_break }
    | 29 ->
      let root = name d in
      let step d =
        let sp = pos d in
        let sk =
          match byte d with
          | 0 -> let ixs = arr index d in Sindex (ixs, bool d)
          | 1 -> Sfield (str d)
          | _ -> raise Bad
        in
        { sp; sk }
      in
      let path = arr step d in
      let value = expr d in
      Set { root; path; value }
    | 30 -> let p = pat d in Destructure (p, expr d)
    | 31 ->
      let subject = expr d in
      let arm d = let pt = pat d in let guard = opt expr d in let abody = expr d in { pt; guard; abody } in
      let arms = arr arm d in
      Match { subject; arms }
    | 32 -> let upath = str d in let ualias = str d in
      Use { upath; ualias; unamed = list (fun d -> let local = str d in let orig = str d in { local; orig; ipos = pos d; read = true }) d }
    | 33 -> Interface (iface d)
    | 34 -> Question (expr d)
    | 35 -> Hook { live = Bytes.of_string (str d) }
    | 36 -> Bang (expr d)
    | _ -> raise Bad

  and index d = match byte d with 0 -> All | 1 -> Ix (expr d) | _ -> raise Bad

  and pat d =
    match byte d with
    | 0 -> Pname (name d)
    | 1 -> Pwild
    | 2 -> Plit (expr d)
    | 3 -> Parray (arr pat d)
    | 4 -> Pstruct (arr (fun d -> let s = str d in s, pat d) d)
    | 5 ->
      let cpkg = opt str d in
      let cname = str d in
      let cargs = arr pat d in
      let cpos = pos d in
      Pcons { cpkg; cname; cargs; cpos }
    | _ -> raise Bad

  and param d =
    let pname = str d in
    let default = opt expr d in
    let ptype = opt ptype d in
    { pname; default; ptype }

  and iface d =
    let iname = str d in
    let imethods = arr (fun d -> let s = str d in let ps = arr param d in s, ps, opt ptype d) d in
    { iname; imethods }

  and func d =
    let fname = str d in
    let params = arr param d in
    let ret = opt ptype d in
    let nnodes = uint d in
    let fpos = pos d in
    let nvars = uint d in
    let captures = arr (fun d -> let a = uint d in a, uint d) d in
    let has_return = bool d in
    let has_self_tail = bool d in
    let kept = int d in
    let cell_of = arr int d in
    let export_of = arr int d in
    let no_number = opt (arr binding) d in
    match byte d with
    | 0 ->
      let var_names = arr str d in
      let maybe_undef = arr bool d in
      let body = Lazy.from_val (block d) in
      { fname; params; ret; body; nnodes; fpos; nvars; var_names; captures; maybe_undef; has_return; has_self_tail; kept;
        cell_of; export_of; no_number; named = false }
    | 1 ->
      let at = uint d in
      let len = uint d in
      let sum = i64 d in
      let later = { d with s = ""; p = 0 } in
      let rec f =
        { fname; params; ret; body = lazy (fetch later f at len sum); nnodes; fpos; nvars; var_names = [||]; captures;
          maybe_undef = [||]; has_return; has_self_tail; kept; cell_of; export_of; no_number; named = false }
      in
      f
    | _ -> raise Bad

  (* A body read at its first need: its record copied from the entry, checked, then read, which fills the names of its
     variables and those that can be read unset. A record that doesn't read as it was written, or a body needed on another
     domain than the main one, which never happens, is taken from the file resolved again from the source that the load
     read, and the entry goes: the run goes on as without it. *)
  and fetch d f at len sum =
    match
      if not (Domain.is_main_domain ()) || at < 0 || len < 0 || at > d.src.size - d.src.tail - len then raise Bad;
      let r = { d with s = d.src.part (d.src.tail + at) len } in
      if not (Int64.equal (checksum r.s 0 len) sum) then raise Bad;
      r.own <- texts r;
      let var_names = arr str r in
      let maybe_undef = arr bool r in
      let body = block r in
      if r.p <> len || Array.length var_names <> f.nvars || Array.length maybe_undef <> f.nvars then raise Bad;
      var_names, maybe_undef, body
    with
    | var_names, maybe_undef, body -> f.var_names <- var_names; f.maybe_undef <- maybe_undef; body
    | exception (Bad | Invalid_argument _ | Failure _ | Stack_overflow) ->
      d.src.drop ();
      match find (d.again ()) f with
      | Some g -> f.var_names <- g.var_names; f.maybe_undef <- g.maybe_undef; Lazy.force g.body
      | None | (exception (Pos.Load_error _ | Bad | Invalid_argument _ | Failure _ | Not_found)) ->
        let m = Messages.cache_damaged in
        raise (Pos.Load_error { file = d.file; pos = f.fpos; kind = "load"; text = m.text; hint = m.hint })

  let use d =
    let upath = str d in
    let ualias = str d in
    let upos = pos d in
    let unames = list str d in
    let uimports = list str d in
    { upath; ualias; upos; unames; uimports }

  let layout d (fn : func) cell_names =
    let body = Lazy.force fn.body in
    let at d = let i = uint d in if i < Array.length body then body.(i).e else raise Bad in
    let hoisted = arr (fun d -> let k = uint d in match at d with Fn_def (_, f) -> k, f | _ -> raise Bad) d in
    let methods = list (fun d -> let s = str d in let n = str d in let static = bool d in s, n, static, uint d) d in
    let interfaces = list (fun d -> let k = uint d in match at d with Interface i -> k, i | _ -> raise Bad) d in
    { cell_names; hoisted; methods; interfaces }

end

(* The questions of a resolve, each once, with its answer. *)
type question = Lookup of string | Space of int * string * string

type log = { found : (question, binding option) Hashtbl.t; types : (binding, bool) Hashtbl.t }

let log () = { found = Hashtbl.create 64; types = Hashtbl.create 16 }

let lookup log f text =
  let b = f text in
  Hashtbl.replace log.found (Lookup text) b;
  b

let space log i alias f name =
  let b = f name in
  Hashtbl.replace log.found (Space (i, alias, name)) b;
  b

let is_type log f b =
  let t = f b in
  Hashtbl.replace log.types b t;
  t

type saved = { d : In.inp; uses : use list array; paths : string list }

let uses saved = saved.uses

(* Nothing of an entry is decoded before the checksum of its head and what it was made from, the build, the nesting limit
   and the digest of each source, are those expected. Its tail is not read: each record is, at its first need. *)
let read slot =
  match slot.kept.map slot.name with
  | None -> None
  | Some (size, part) ->
    try
      let top = if size < 24 then raise Bad else part 0 24 in
      let n = Int64.to_int (String.get_int64_le top 16) in
      if not (String.starts_with ~prefix:magic top) || n < 0 || n > size - 24 then raise Bad;
      let s = part 24 n in
      if not (Int64.equal (String.get_int64_le top 8) (checksum s 0 n)) then raise Bad;
      let open In in
      let dropped = ref false in
      let drop () = if not !dropped then (dropped := true; slot.kept.write slot.name "") in
      let src = { part; tail = 24 + n; size; drop } in
      let none =
        { s; p = 0; strs = [||]; own = [||]; abs = (fun _ _ -> raise Bad); last = 0; last_id = 0; file = ""; src;
          again = (fun () -> raise Bad) }
      in
      let d = { none with strs = texts none } in
      (* The length of its tail: an entry cut or grown is not used, even where no record would read the difference. *)
      if 24 + n + uint d <> size then raise Bad;
      let same = String.equal (str d) slot.kept.build && uint d = slot.nesting && list str d = Lazy.force slot.digests in
      if same then Some { d; uses = arr (list use) d; paths = slot.paths } else None
    with Bad | Invalid_argument _ | Failure _ | Stack_overflow -> None

(* The packages of the modules used, as they are now: the array of the natives of a package of std/ is replaced later in
   a run, when its Cesia code loads or a test runs a file of std/, while a body is read at its first call and an entry
   is written when the run ends, and the names of a package keep the modules it had when it was resolved. *)
let now place =
  let now = Hashtbl.create 16 in
  Array.iter (fun m -> if m >= 0 then Hashtbl.replace now m (Array.copy (place.package m))) place.used;
  { place with package = Hashtbl.find now }

type index = { inert : bool; files : (string array * int array) array }

let asked saved place ~lookup ~spaces ~is_type =
  let open In in
  let d = saved.d in
  d.abs <- abs (now place);
  let rec asked n =
    n = 0
    ||
    let same =
      match byte d with
      | 0 -> let text = str d in opt binding d = lookup text
      | 1 ->
        let i = uint d in
        let alias = str d in
        let name = str d in
        let b = opt binding d in
        (match List.assoc_opt alias spaces.(i) with Some look -> look name = b | None -> false)
      | 2 -> let b = binding d in bool d = is_type b
      | _ -> raise Bad
    in
    same && asked (n - 1)
  in
  let kind d = match byte d with k when k <= 4 -> k | _ -> raise Bad in
  let file _ = let names = arr str d in let kinds = arr kind d in if Array.length kinds <> Array.length names then raise Bad; names, kinds in
  try if not (asked (count d)) then None else let inert = bool d in let n = count d in
    if n <> List.length saved.paths then None else Some { inert; files = Array.init n file }
  with Bad | Invalid_argument _ | Failure _ | Stack_overflow -> None

let decode saved (ix : index) ~again =
  let open In in
  let d = saved.d in
  (* The files resolved again, once, for the first record that doesn't read. *)
  let fresh = ref [||] in
  let again i () = (if Array.length !fresh = 0 then fresh := Array.of_list (again ())); (!fresh).(i) in
  let file i path = d.file <- path; d.again <- again i; let fn = func d in fn, layout d fn (fst ix.files.(i)) in
  try if count d = List.length saved.paths then Some (List.mapi file saved.paths) else None
  with Bad | Invalid_argument _ | Failure _ | Stack_overflow -> None


(* What each cell of a file holds: 0 a variable, 1 a function, 2 a struct, 3 an interface, 4 a function that gives no
   number, as [quiet] says. *)
let kinds quiet (l : layout) =
  let k = Array.make (Array.length l.cell_names) 0 in
  Array.iter (fun (i, f) -> k.(i) <- (if Resolve.struct_fields f <> None then 2 else if quiet f then 4 else 1)) l.hoisted;
  List.iter (fun (i, _) -> k.(i) <- 3) l.interfaces;
  k

(* The literals of a sum, difference or product of numbers, each Int under 2^20: three or fewer can't pass 63 bits. *)
let rec leaves (e : expr) =
  match e.e with
  | Lint n when n < 1 lsl 20 -> 1
  | Lfloat _ -> 1
  | Neg a -> leaves a
  | Bin ((Add | Sub | Mul), a, b) -> leaves a + leaves b
  | _ -> 4

(* Can the top level of a file run later than its use, at the first code that names its package, or never, with nothing a
   program sees changed: it uses packages, defines functions, structs and interfaces, and gives its variables values that
   can't fail and are the same whenever they are made: literals; lists of rows of one length, records and maps of literal
   keys of them; functions; the functions, natives and interfaces of any package; the variables of other packages, which
   their top level gave once (a function that assigns a name makes a variable of its own); its own given before; numbers
   that [leaves] bounds. A call, a text with holes, a loop or a variable of another file of the package make it run at its
   use. *)
let inert place (fn : func) =
  let given = Hashtbl.create 16 in
  let rec value (e : expr) =
    match e.e with
    | Lint _ | Lfloat _ | Lbool _ | Lmissing | Ltext _ | Lambda _ -> true
    | Neg _ | Bin _ -> leaves e <= 3
    | Var { b = Local i; _ } -> Hashtbl.mem given i
    | Var { b = Cell { m; stable; _ }; _ } -> stable || m < place.first || m >= place.first + place.count
    | Array_lit rows -> Array.for_all (fun r -> Array.length r = Array.length rows.(0) && Array.for_all value r) rows
    | Struct_lit { sname = None; sfields } -> Array.for_all (fun (_, v) -> value v) sfields
    | Call { callee = { e = Var { text = "#dict"; b = Cell { m = 0; _ } }; _ }; args; _ } ->
      Array.for_all (fun (a : arg) -> a.aname = None && value a.value) args
      && List.for_all (fun (a : arg) -> match a.value.e with Lint _ | Ltext _ | Lbool _ -> true | _ -> false)
           (List.filteri (fun i _ -> i mod 2 = 0) (Array.to_list args))
    | _ -> false
  in
  let statement (e : expr) =
    match e.e with
    | Use _ | Fn_def _ | Interface _ -> true
    | Assign ({ b = Local i; _ }, v) -> value v && (Hashtbl.replace given i (); true)
    | _ -> false
  in
  Array.for_all statement (Lazy.force fn.body)

let encode slot place log uses trees quiet =
  let open Out in
  let strings = Hashtbl.create 1024 in
  let o =
    { b = Bytes.create 65536; n = 0; strings; own = strings; tail = Buffer.create 65536; rel = memo place; last = 0;
      last_id = 0 }
  in
  try
    str o slot.kept.build;
    uint o slot.nesting;
    list str o (Lazy.force slot.digests);
    arr (list use) o uses;
    uint o (Hashtbl.length log.found + Hashtbl.length log.types);
    Hashtbl.iter
      (fun q b ->
         match q with
         | Lookup text -> byte o 0; str o text; opt binding o b
         | Space (i, alias, name) -> byte o 1; uint o i; str o alias; str o name; opt binding o b)
      log.found;
    Hashtbl.iter (fun b t -> byte o 2; binding o b; bool o t) log.types;
    bool o (List.for_all (fun (fn, _) -> inert place fn) trees);
    list (fun o (_, l) -> arr str o l.cell_names; arr (fun o k -> byte o k) o (kinds quiet l)) o trees;
    list (fun o (fn, l) -> func true o fn; layout o fn l) o trees;
    let rest = Bytes.sub_string o.b 0 o.n in
    let all = Array.make (Hashtbl.length o.strings) "" in
    Hashtbl.iter (fun s i -> all.(i) <- s) o.strings;
    o.n <- 0;
    arr raw o all;
    uint o (Buffer.length o.tail);
    let head = Bytes.sub_string o.b 0 o.n ^ rest in
    let top = Bytes.create 16 in
    Bytes.set_int64_le top 0 (checksum head 0 (String.length head));
    Bytes.set_int64_le top 8 (Int64.of_int (String.length head));
    slot.kept.write slot.name (String.concat "" [ magic; Bytes.to_string top; head; Buffer.contents o.tail ])
  with Exit -> ()

(* The entries to write, by name: the trees don't change once resolved, so they are written when the run ends, off its
   way. A package loaded again, in another world of the same process, replaces its own. *)
let waiting : (string, unit -> unit) Hashtbl.t = Hashtbl.create 16

let write slot place log uses trees ~quiet =
  let place = now place in
  Hashtbl.replace waiting slot.name (fun () -> encode slot place log uses trees quiet)
let pending () = Hashtbl.length waiting > 0

let save () =
  let all = Hashtbl.fold (fun _ f acc -> f :: acc) waiting [] in
  Hashtbl.reset waiting;
  List.iter (fun f -> f ()) all
