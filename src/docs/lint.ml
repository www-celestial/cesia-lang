(* The checks of cesia check (src/lib/check.ml before, now in the plugin that cesia check loads). Each message here has a
   page of docs/errors/ with its code. The checks come from the linters that catch these mistakes in other languages:
   pyflakes and ruff (MIT), Clippy (MIT/Apache-2.0), go vet and staticcheck (BSD/MIT), ESLint's recommended rules (MIT),
   TypeScript's strict options (Apache-2.0) and pylint (GPL), each named where it is written; their designs are read, the
   code is Cesia's own. *)
open Types
open Ast

(* What is known of a value without running: a kind, missing, a struct built by name, or a result. *)
type found = Kind of string | Absent | Built of int * int * string | Result

(* The function or native that a call names, when it is one of a module: a call through a variable is not known. *)
let target w (e : expr) =
  match e.e with
  | Var { b = Cell { m; k; stable = true }; _ } when m < Array.length w.modules && k < Array.length w.modules.(m).cells ->
    Some (m, k, w.modules.(m).cells.(k))
  | _ -> None

(* The constructor of the struct of std/result that a call builds, if it builds one. *)
let built_result w (c : call) =
  match target w c.callee with
  | Some (_, _, Fun { proto; _ }) ->
    (match proto.func.fname, Resolve.struct_fields proto.func with
     | ("Ok" | "Err"), Some [| (("Value" | "Error"), _) |] -> Some proto.func.fname
     | _ -> None)
  | _ -> None

(* The ways out of a function: each value it can end with, by its last expression or a return, the nested functions left
   out. *)
let ways_out (f : func) =
  let out = ref [] in
  let rec last (b : block) = if Array.length b > 0 then tail b.(Array.length b - 1)
  and tail (e : expr) =
    match e.e with
    | If (_, a, b) -> last a; last b
    | Match { arms; _ } -> Array.iter (fun a -> tail a.abody) arms
    | Return { rvalue = Some v; _ } -> tail v
    | Return _ | For _ | While _ | Assign _ | Set _ | Destructure _ | Fn_def _ | Use _ | Interface _ | Hook _ | Break -> ()
    | _ -> out := e :: !out
  in
  let rec returns (e : expr) =
    (match e.e with Return { rvalue = Some v; _ } -> tail v | _ -> ());
    Resolve.children returns e
  in
  last (Lazy.force f.body);
  Array.iter returns (Lazy.force f.body);
  !out

(* Does a call give a result: a native that says so, or a function whose type ends with !, or one with a way out that is
   Ok(...), Err(...) or a call that gives one. [known] holds what is found of each function, and false while it is looked at. *)
let rec gives w known (c : call) =
  match target w c.callee with
  | Some (_, _, Native n) -> n.gives_result
  | Some (m, k, Fun { proto; _ }) ->
    built_result w c <> None
    || (match Hashtbl.find_opt known (m, k) with
        | Some b -> b
        | None ->
          Hashtbl.replace known (m, k) false;
          let f = proto.func in
          let b =
            match f.ret with
            | Some t -> t.tbang
            | None when Resolve.struct_fields f <> None -> false
            | None -> List.exists (fun (e : expr) -> match e.e with Call c -> gives w known c | _ -> false) (ways_out f)
          in
          Hashtbl.replace known (m, k) b;
          b)
  | _ -> false

(* What a value surely is, when the code says it. *)
let rec found w (e : expr) =
  match e.e with
  | Lint _ -> Some (Kind "Int")
  | Lfloat _ -> Some (Kind "Float")
  | Ltext _ | Interp _ -> Some (Kind "Text")
  | Lbool _ -> Some (Kind "Bool")
  | Lmissing -> Some Absent
  | Array_lit _ | Comp _ -> Some (Kind "Array")
  | Struct_lit { sname = None; _ } -> Some (Kind "Dict")
  | Lambda _ -> Some (Kind "Function")
  | Neg x -> found w x
  | Call c ->
    (match target w c.callee with
     | Some (_, _, Native n) when n.gives_result -> Some Result
     | Some (m, k, Fun { proto; _ }) ->
       (match Resolve.struct_fields proto.func, proto.func.ret with
        | Some _, _ -> Some (Built (m, k, proto.func.fname))
        | None, Some { tbang = true; _ } -> Some Result
        | None, Some { tname; tpkg = None; topt = false; tb = Unresolved; _ } when List.mem tname Resolve.kinds -> Some (Kind tname)
        | _ -> None)
     | _ -> None)
  (* f(x)? and f(x)! give the value of the Ok, whose type f's says before its !: Int! is an Ok of an Int. *)
  | Question { e = Call c; _ } | Bang { e = Call c; _ } ->
    (match target w c.callee with
     | Some (_, _, Fun { proto; _ }) ->
       (match proto.func.ret with
        | Some { tbang = true; tname; tpkg = None; topt = false; tb = Unresolved; _ } when List.mem tname Resolve.kinds -> Some (Kind tname)
        | Some { tbang = true; topt = false; tb = Cell { m; k; _ }; _ } when m < Array.length w.modules && k < Array.length w.modules.(m).cells ->
          (match w.modules.(m).cells.(k) with
           | Fun { proto = s; _ } when Resolve.struct_fields s.func <> None -> Some (Built (m, k, s.func.fname))
           | _ -> None)
        | _ -> None)
     | _ -> None)
  | _ -> None

let shown_found = function
  | Kind k -> Messages.article k
  | Absent -> "missing"
  | Built (_, _, name) -> Messages.article name
  | Result -> "a result"

(* Does a value of what was found fit a type: [Some false] only when it surely doesn't. *)
let fits w (t : ptype) found =
  let struct_type = match t.tb with
    | Cell { m; k; _ } when m < Array.length w.modules && k < Array.length w.modules.(m).cells ->
      (match w.modules.(m).cells.(k) with Fun { proto; _ } when Resolve.struct_fields proto.func <> None -> Some (m, k) | _ -> None)
    | _ -> None
  in
  match found, t.tb with
  | Absent, _ -> t.topt
  | _, Unresolved when List.mem t.tname Resolve.kinds ->
    (match found with
     | Kind k -> k = t.tname || (t.tname = "Number" && (k = "Int" || k = "Float")) || (t.tname = "Float" && k = "Int")
                 || (k = "Number" && (t.tname = "Int" || t.tname = "Float"))
     | _ -> false)
  | Built (m, k, _), _ -> (match struct_type with Some (sm, sk) -> sm = m && sk = k | None -> true)
  | _, _ -> struct_type = None

let type_shown (t : ptype) =
  let name = match t.tpkg with Some alias -> alias ^ "." ^ t.tname | None -> t.tname in
  Messages.article name ^ if t.topt then " or missing" else ""

(* The arguments of a call to a known function, struct or native: their number and names, then the types of literals. *)
let arguments w add (e : expr) (c : call) =
  match target w c.callee with
  | Some (_, _, Fun { proto; env = [||] }) ->
    let f = proto.func in
    (match Infer.bind_args f c.args with
     | Error m -> add e.pos false m
     | Ok slots ->
       Array.iteri
         (fun k slot ->
            match slot, f.params.(k).ptype with
            | Some (v : expr), Some t ->
              (match found w v with
               | Some x when not (fits w t x) ->
                 (* f(x)! is shown at f, as f(x) is. *)
                 let at = match v.e with Question a | Bang a -> a.pos | _ -> v.pos in
                 add at false (Messages.wrong_type f.fname f.params.(k).pname (type_shown t) (shown_found x))
               | _ -> ())
            | _ -> ())
         slots)
  | Some (_, _, Native n) ->
    let placed = ref 0 and bad = ref None in
    Array.iteri
      (fun i (a : arg) ->
         let k = match a.aname with
           | None -> i
           | Some name -> (match Array.find_index (String.equal name) n.params with Some k -> k | None -> bad := Some name; i)
         in
         placed := max !placed (k + 1))
      c.args;
    (match !bad with
     | Some name -> add e.pos false (Messages.unknown_arg n.nname name)
     | None ->
       if !placed < n.min_args || !placed > n.max_args then
         let want = if n.min_args = n.max_args then Printf.sprintf "%d arguments" n.min_args
           else Printf.sprintf "%d to %d arguments" n.min_args n.max_args in
         add e.pos false (Messages.arg_count n.nname want !placed))
  | _ -> ()

(* The name of what a call names, with its package when it is another one: sys.Read. *)
let label w host (c : call) =
  match target w c.callee with
  | Some (m, _, cell) ->
    let md = w.modules.(m) in
    let name = match cell with Native n -> n.nname | Fun { proto; _ } -> proto.func.fname | _ -> "" in
    let package =
      if md.path = "" then Filename.basename md.mname
      else if Filename.basename (Filename.dirname md.path) = "std" then Filename.remove_extension (Filename.basename md.path)
      else Filename.basename (Filename.dirname md.path)
    in
    if md.host = host || String.contains name '.' then name else package ^ "." ^ name
  | None -> ""

(* How a value is used: kept or passed on, used as a plain value, or dropped. *)
type use = Kept | Plain | Dropped

(* Results left unhandled, the arguments of calls, and the types of the values a typed function ends with. *)
(* A value with no effect, which its statement drops: ESLint's no-unused-expressions, go vet's unusedresult. *)
let rec pure (e : expr) =
  match e.e with
  | Lint _ | Lfloat _ | Lbool _ | Lmissing | Ltext _ | Var _ | End_index -> true
  | Bin (_, a, b) | And (a, b) | Or (a, b) | Range (a, b) | In_op (a, b) -> pure a && pure b
  | Neg a | Not a | Field (a, _) -> pure a
  | Index (a, ixs, _) -> pure a && Array.for_all (function All -> true | Ix x -> pure x) ixs
  | Interp ps -> Array.for_all (function Lit _ -> true | Hole x -> pure x) ps
  | Array_lit rows -> Array.for_all (Array.for_all pure) rows
  | Struct_lit { sfields; _ } -> Array.for_all (fun (_, x) -> pure x) sfields
  | _ -> false

let dropped (e : expr) =
  Codes.hinted "This value is computed and dropped."
    (match e.e with Bin (Eq, _, _) -> "== compares: to give a value, write x = 1, with one =." | _ -> "Use it, give it a name, or take it out.")

let rec walk w add known host (u : use) (e : expr) =
  (* missing as the value of an arm or a branch that only acts is how one says "nothing here". *)
  if u = Dropped && pure e && e.e <> Lmissing then add e.pos true (dropped e);
  let go = walk w add known host in
  let block u (b : block) =
    Array.iteri (fun i x -> go (if i = Array.length b - 1 then u else Dropped) x) b
  in
  match e.e with
  | Call c ->
    arguments w add e c;
    if u <> Kept && built_result w c = None && gives w known c then
      add e.pos true ((if u = Plain then Messages.result_plain else Messages.result_dropped) (label w host c));
    go Kept c.callee;
    (* A native wants a plain value, but io.Print, which shows an Ok or an Err as well, and fiber.Send, which passes it on. *)
    let native = match target w c.callee with Some (_, _, Native n) -> n.nname <> "Print" && n.nname <> "Send" | _ -> false in
    Array.iter (fun (a : arg) -> go (if native then Plain else Kept) a.value) c.args
  (* == and != compare whole values: a result to an expected one is no mistake. *)
  | Bin ((Eq | Ne), a, b) -> go Kept a; go Kept b
  | Bin (_, a, b) | And (a, b) | Or (a, b) | Range (a, b) | In_op (a, b) -> go Plain a; go Plain b
  | Neg a | Not a -> go Plain a
  | Field (a, ("Value" | "Error")) -> go Kept a
  | Field (a, _) -> go Plain a
  | Index (b, ixs, _) -> go Plain b; Array.iter (function Ix x -> go Plain x | All -> ()) ixs
  | Interp parts -> Array.iter (function Hole x -> go Plain x | Lit _ -> ()) parts
  | If (c, a, b) -> go Plain c; block u a; block u b
  | While { cond; body; _ } -> go Plain cond; block Dropped body
  | For { iter; fbody; _ } -> go Plain iter; block Dropped fbody
  | Comp { cbody; csrc; cguard; _ } -> go Plain csrc; go Kept cbody; Option.iter (go Plain) cguard
  | Match { subject; arms } ->
    go Kept subject;
    Array.iter (fun a -> Option.iter (go Plain) a.guard; go u a.abody) arms
  (* A label's hidden function (Parser.noted) reads what it labels and its annotation's marks, so that a wrong label is
     refused at load: those reads drop no value. The label's own value, the call it gives, is checked as any other. *)
  | Fn_def (n, f) when String.starts_with ~prefix:"#@" n.text -> Array.iter (go Kept) (Lazy.force f.body)
  | Lambda f | Fn_def (_, f) -> func w add known host f
  | Use { unamed; _ } -> List.iter (fun i -> if not i.read then add i.ipos true (Messages.import_unread i.local)) unamed
  | _ -> Resolve.children (go Kept) e

(* A function: its body, whose last value goes out, and its result type. *)
and func w add known host (f : func) =
  Array.iter (fun (p : param) -> Option.iter (walk w add known host Kept) p.default) f.params;
  let body = Lazy.force f.body in
  Array.iteri (fun i x -> walk w add known host (if i = Array.length body - 1 then Kept else Dropped) x) body;
  match f.ret with
  | None -> ()
  | Some t ->
    let errs = ref false in
    List.iter
      (fun (v : expr) ->
         let inner = match v.e with Call c -> (match built_result w c, c.args with Some k, [| a |] -> Some (k, a.value) | _ -> None) | _ -> None in
         let wrong x = add v.pos false (Messages.wrong_result f.fname (if t.tbang then "an Ok of " ^ type_shown t ^ ", or an Err" else type_shown t) x) in
         match inner, t.tbang with
         | Some ("Err", _), _ -> errs := true
         | Some (_, x), true -> (match found w x with Some fx when not (fits w t fx) -> wrong (shown_found fx) | _ -> ())
         | Some _, false -> wrong "an Ok"
         | None, true -> (match found w v with Some (Kind _ | Absent | Built _ as fx) -> wrong (shown_found fx) | _ -> ())
         | None, false -> (match found w v with Some fx when not (fits w t fx) -> wrong (shown_found fx) | _ -> ()))
      (ways_out f);
    let rec question (e : expr) = (match e.e with Question _ -> errs := true | _ -> ()); Resolve.children question e in
    Array.iter question (Lazy.force f.body);
    if !errs && not t.tbang then add t.tpos true (Messages.missing_bang f.fname (match t.tpkg with Some a -> a ^ "." ^ t.tname | None -> t.tname))


(* Two expressions that are the same code, their places aside; false for what can't be told, as a function. *)
let rec same (a : expr) (b : expr) =
  match a.e, b.e with
  | Lint x, Lint y -> x = y
  | Lfloat x, Lfloat y -> Float.equal x y
  | Lbool x, Lbool y -> x = y
  | Lmissing, Lmissing | Break, Break | End_index, End_index -> true
  | Ltext x, Ltext y -> String.equal x y
  | Var x, Var y -> x.text = y.text && x.b = y.b
  | Bin (o, a1, a2), Bin (p, b1, b2) -> o = p && same a1 b1 && same a2 b2
  | Neg x, Neg y | Not x, Not y | Question x, Question y | Bang x, Bang y -> same x y
  | And (a1, a2), And (b1, b2) | Or (a1, a2), Or (b1, b2) | Range (a1, a2), Range (b1, b2) | In_op (a1, a2), In_op (b1, b2) ->
    same a1 b1 && same a2 b2
  | Field (x, f), Field (y, g) -> f = g && same x y
  | Index (x, xs, _), Index (y, ys, _) ->
    same x y && Array.length xs = Array.length ys
    && Array.for_all2 (fun i j -> match i, j with All, All -> true | Ix p, Ix q -> same p q | _ -> false) xs ys
  | Call c, Call d ->
    same c.callee d.callee && Array.length c.args = Array.length d.args
    && Array.for_all2 (fun (x : arg) (y : arg) -> x.aname = y.aname && same x.value y.value) c.args d.args
  | Interp p, Interp q ->
    Array.length p = Array.length q && Array.for_all2 (fun x y -> match x, y with Lit s, Lit t -> s = t | Hole x, Hole y -> same x y | _ -> false) p q
  | Array_lit r, Array_lit t -> Array.length r = Array.length t && Array.for_all2 blocks r t
  | Struct_lit s, Struct_lit t ->
    s.sname = t.sname && Array.length s.sfields = Array.length t.sfields && Array.for_all2 (fun (k, x) (l, y) -> k = l && same x y) s.sfields t.sfields
  | Assign (n, x), Assign (m, y) -> n.text = m.text && n.b = m.b && same x y
  | Return r, Return t -> (match r.rvalue, t.rvalue with None, None -> true | Some x, Some y -> same x y | _ -> false)
  | If (c, x, y), If (d, u, v) -> same c d && blocks x u && blocks y v
  | _ -> false

and blocks x y = Array.length x = Array.length y && Array.for_all2 same x y

let rec pat_names f = function
  | Pname n -> f n
  | Pwild | Plit _ -> ()
  | Parray ps | Pcons { cargs = ps; _ } -> Array.iter (pat_names f) ps
  | Pstruct fs -> Array.iter (fun (_, q) -> pat_names f q) fs

let literal (e : expr) = match e.e with Lint _ | Lfloat _ | Lbool _ | Ltext _ | Lmissing -> true | Neg { e = Lint _ | Lfloat _; _ } -> true | _ -> false

(* What a condition surely is, when the code says it: a literal, two literals compared, or go vet's bools, x != 1 or
   x != 2, always true, and x == 1 and x == 2, always false. *)
let rec constant (e : expr) =
  match e.e with
  | Lbool b -> Some b
  | Not x -> Option.map not (constant x)
  | Bin (op, a, b) when literal a && literal b ->
    (match a.e, b.e with
     | (Lint x, Lint y) -> Some (match op with Eq -> x = y | Ne -> x <> y | Lt -> x < y | Le -> x <= y | Gt -> x > y | Ge -> x >= y | _ -> raise Exit)
     | (Ltext x, Ltext y) when op = Eq || op = Ne -> Some ((x = y) = (op = Eq))
     | _ -> None)
  | Or ({ e = Bin (Ne, x, a); _ }, { e = Bin (Ne, y, b); _ }) when same x y && literal a && literal b && not (same a b) -> Some true
  | And ({ e = Bin (Eq, x, a); _ }, { e = Bin (Eq, y, b); _ }) when same x y && literal a && literal b && not (same a b) -> Some false
  | _ -> None

let constant e = try constant e with Exit -> None

(* Does a statement always leave its block: return, break, sys.Exit, or an if whose both branches do. *)
let rec leaves w (e : expr) =
  match e.e with
  | Return _ | Break -> true
  | If (_, a, b) -> Array.exists (leaves w) a && Array.exists (leaves w) b
  | Call c -> (match target w c.callee with Some (_, _, Native n) -> n.nname = "Exit" | _ -> false)
  | _ -> false

(* Does an expression read the variable [i] of its function, nested functions counted by what they capture. *)
let reads_local i (e : expr) =
  let found = ref false in
  let rec go (e : expr) =
    match e.e with
    | Var { b = Local j; _ } when j = i -> found := true
    | Set { root = { b = Local j; _ }; _ } when j = i -> found := true
    | Lambda f | Fn_def (_, f) -> if Array.exists (fun (o, _) -> o = i) f.captures then found := true
    | _ -> Resolve.children go e
  in
  go e;
  !found

let rec has_leave (e : expr) =
  match e.e with
  | Return _ | Break -> true
  | Lambda _ | Fn_def _ -> false
  | _ ->
    let found = ref false in
    Resolve.children (fun x -> if has_leave x then found := true) e;
    !found

let catch_all (p : pat) = match p with Pwild | Pname _ -> true | _ -> false

let message = Codes.hinted

(* The fixes found here, for the marks to take: by file, line, column and message. *)
let fix_at path (pos : Pos.t) (m : Messages.t) title safe edits =
  Hashtbl.replace Codes.found_fixes (path, Pos.line pos, Pos.col pos, m.text) { Codes.title; safe; edits }

(* The character column of [word] on [line] of [src], from column [from] on, as a word of its own. *)
let column_of src line from word =
  match Codes.line_text src line with
  | None -> None
  | Some l ->
    let n = String.length l and k = String.length word in
    let is_name c = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c = '_' || c >= '\128' in
    let rec skip i = if i < n && Char.code l.[i] land 0xC0 = 0x80 then skip (i + 1) else i in
    let rec byte i c = if c >= from || i >= n then i else byte (skip (i + 1)) (c + 1) in
    let rec look i =
      if i + k > n then None
      else if String.sub l i k = word && (i = 0 || not (is_name l.[i - 1])) && (i + k = n || not (is_name l.[i + k])) then
        Some (from + Native.points_between l (byte 0 1) i)
      else look (i + 1)
    in
    look (byte 0 1)

let rename src path pos (m : Messages.t) name by title safe =
  match column_of src (Pos.line pos) (Pos.col pos) name with
  | Some c -> fix_at path pos m title safe [ { Codes.line = Pos.line pos; col = c; end_line = Pos.line pos; end_col = c + String.length name; insert = by } ]
  | None -> ()

(* The checks of a function, then those of the functions in it. [outer] holds the variables of the file and of the
   functions around, which an assignment here would hide. *)
let rec check_fn w add path src outer ~top (f : func) =
  let body = Lazy.force f.body in
  let n = f.nvars in
  let read = Array.make n 0 and bound = Array.make n None in
  let np = Array.length f.params in
  let note_bind ?(loop = false) i pos = if i < n && bound.(i) = None then bound.(i) <- Some (pos, loop) in
  let nested = ref [] in
  let say pos warning m = add path pos warning m in
  (* The place of a name on the line of a statement: an assignment's own place is its =. *)
  let at_name (pos : Pos.t) name =
    match Option.bind src (fun src -> column_of src (Pos.line pos) 1 name) with Some c -> Pos.make (Pos.line pos) c | None -> pos
  in
  (* ESLint's no-dupe-args. *)
  Array.iteri
    (fun k (p : param) ->
       if Array.exists (fun (q : param) -> q.pname = p.pname) (Array.sub f.params 0 k) then
         say f.fpos false (message (Printf.sprintf "The parameter \"%s\" is written twice." p.pname) "Give each parameter its own name."))
    f.params;
  let rec go (e : expr) =
    (match e.e with
     | Var { b = Local i; _ } when i < n -> read.(i) <- read.(i) + 1
     | Set { root = { b = Local i; _ }; _ } when i < n -> read.(i) <- read.(i) + 1
     | Assign ({ b = Local i; text }, v) when i < n ->
       note_bind i e.pos;
       (* Clippy's self_assignment, ESLint's no-self-assign. *)
       (match v.e with
        | Var { b = Local j; _ } when j = i -> say (at_name e.pos text) true (message (Printf.sprintf "\"%s\" is assigned to itself." text) "Take it out, or assign the value meant.")
        | _ -> ())
     | Destructure (pt, _) -> pat_names (fun (x : name) -> match x.b with Local i when i < n -> note_bind i e.pos | _ -> ()) pt
     | For { var = { b = Local i; _ }; _ } when i < n -> note_bind ~loop:true i e.pos
     | Lambda g | Fn_def (_, g) ->
       Array.iter (fun (o, _) -> if o < n then read.(o) <- read.(o) + 1) g.captures;
       nested := g :: !nested
     | _ -> ());
    (match e.e with
     | Lambda _ | Fn_def _ -> ()
     | _ -> Resolve.children go e);
    expression e
  and expression (e : expr) =
    match e.e with
    | If (c, a, b) ->
      (match constant c with
       | Some v -> say c.pos true (message (Printf.sprintf "This condition is always %b." v) "Take out the if, or the branch that never runs.")
       | None -> ());
      if Array.length a = 0 && Array.length b = 0 then say e.pos true (message "This if has an empty body." "Fill it, or take it out.");
      (* Clippy's if_same_then_else. *)
      if Array.length a > 0 && blocks a b then say e.pos true (message "Both branches of this if are the same." "Take out the if, or change the branch that is wrong.");
      (* ESLint's no-dupe-else-if, Clippy's ifs_same_cond. *)
      let rec chain seen (b : block) =
        match b with
        | [| { e = If (c2, _, b2); pos; _ } |] ->
          if List.exists (same c2) seen then
            say pos true (message "This condition is the same as one above it in this chain: its branch never runs." "Change the condition, or take out the branch.");
          chain (c2 :: seen) b2
        | _ -> ()
      in
      chain [ c ] b
    | While { cond; body; has_break } ->
      (match constant cond with
       | Some false -> say cond.pos true (message "This condition is always false." "Take out the loop, or the code it never runs.")
       | _ -> ());
      if Array.length body = 0 && (match cond.e with Call _ | Lbool true -> false | _ -> true) then
        say e.pos true (message "This while has an empty body." "Fill it, or take it out.");
      never_loops e body has_break;
      (* Clippy's while_immutable_condition: a condition of variables of this function alone, that nothing in the loop
         changes, is the same at each turn. *)
      let vars = ref [] and plain = ref true in
      let rec scan (x : expr) =
        match x.e with
        | Var { b = Local i; _ } -> vars := i :: !vars
        | Var _ | Call _ | Field _ | Index _ | Question _ | Bang _ | Lambda _ -> plain := false
        | _ -> Resolve.children scan x
      in
      scan cond;
      let changes i = Array.exists (fun s -> let r = ref false in assigns i r s; !r) body in
      if !plain && !vars <> [] && (not has_break) && not (Array.exists has_leave body) && not (List.exists changes !vars) then
        say cond.pos true (message "Nothing in this loop changes its condition: it runs forever or never." "Change a variable of the condition in the body, or leave with break.")
    | For { fbody; f_break; var; _ } ->
      if Array.length fbody = 0 then say e.pos true (message "This for has an empty body." "Fill it, or take it out.");
      never_loops e fbody f_break;
      ignore var
    | Bin (Div, _, ({ e = Lint 0 | Lfloat 0.; _ })) ->
      say e.pos true (message "This divides by zero." "x / 0 gives inf, or nan for 0 / 0, never a number to count with: check the divisor first.")
    | Bin (((Eq | Ne | Lt | Le | Gt | Ge | Sub) as op), a, b) when pure a && pure b && same a b && not (literal a) ->
      let shown = match op with Eq -> "==" | Ne -> "!=" | Lt -> "<" | Le -> "<=" | Gt -> ">" | Ge -> ">=" | _ -> "-" in
      say e.pos true (message (Printf.sprintf "Both sides of %s are the same." shown) "One of them is probably another name: x == y.")
    | (And (a, b) | Or (a, b)) when pure a && pure b && same a b ->
      say e.pos true (message (Printf.sprintf "Both sides of %s are the same." (match e.e with And _ -> "and" | _ -> "or")) "One of them is probably another name: x == y.")
    | Bin ((Eq | Ne) as op, x, ({ e = Lbool v; _ })) | Bin ((Eq | Ne) as op, ({ e = Lbool v; _ }), x) ->
      (* Clippy's bool_comparison, ruff's E712. *)
      let m = message "A comparison with true or false: write the condition itself." "x == true is x, and x == false is not x." in
      say e.pos true m;
      let positive = (op = Eq) = v in
      (match src, x.e with
       | Some src, (Var _ | Field _ | Call _ | Index _) ->
         let word = Printf.sprintf "%s %b" (if op = Eq then "==" else "!=") v in
         (match Codes.line_text src (Pos.line e.pos) with
          | Some l when List.length (Codes.cut word l) = 2 ->
            (match column_of src (Pos.line e.pos) 1 (if op = Eq then "==" else "!=") with
             | Some c ->
               let line = Pos.line e.pos in
               let drop = { Codes.line; col = c - 1; end_line = line; end_col = c + String.length word; insert = "" } in
               fix_at path e.pos m "Write the condition itself" true
                 (if positive then [ drop ] else [ { Codes.line = Pos.line x.pos; col = Pos.col x.pos; end_line = Pos.line x.pos; end_col = Pos.col x.pos; insert = "not " }; drop ])
             | None -> ())
          | _ -> ())
       | _ -> ())
    | Struct_lit { sfields; _ } ->
      (* ESLint's no-dupe-keys, pyflakes' F601. *)
      Array.iteri
        (fun k (key, _) ->
           if Array.exists (fun (other, _) -> other = key) (Array.sub sfields 0 k) then
             say e.pos true (message (Printf.sprintf "The key \"%s\" is written twice in this literal: the last one wins." key) "Take out one of them."))
        sfields
    | Match { arms; _ } ->
      (* Rust's unreachable_patterns, ESLint's no-duplicate-case. *)
      let open_arm (a : arm) = a.guard = None && catch_all a.pt in
      let rec first_open k = if k >= Array.length arms then None else if open_arm arms.(k) then Some k else first_open (k + 1) in
      (match first_open 0 with
       | Some k when k < Array.length arms - 1 ->
         say arms.(k + 1).abody.pos true (message "This arm never runs: an arm above takes every value it would." "Take it out, or move it above the arm that takes its values.")
       | _ ->
         Array.iteri
           (fun k (a : arm) ->
              match a.pt with
              | Plit v when a.guard = None && Array.exists (fun (b : arm) -> b.guard = None && match b.pt with Plit u -> same u v | _ -> false) (Array.sub arms 0 k) ->
                say a.abody.pos true (message "This arm never runs: an arm above takes every value it would." "Take it out, or move it above the arm that takes its values.")
              | _ -> ())
           arms);
      (* A match with no arm for some values stops the program on one (E0601): Rust asks every case, or a _. *)
      let whole (p : pat) = match p with
        | Pwild | Pname _ -> true
        | Parray ps -> Array.for_all catch_all ps
        | Pstruct fs -> Array.for_all (fun (_, q) -> catch_all q) fs
        | _ -> false
      in
      let plain = Array.to_list arms |> List.filter (fun (a : arm) -> a.guard = None) in
      let cons name = List.exists (fun (a : arm) -> match a.pt with Pcons { cname; cargs; _ } -> cname = name && Array.for_all catch_all cargs | _ -> false) plain in
      let lit v = List.exists (fun (a : arm) -> match a.pt with Plit { e = Lbool b; _ } -> b = v | _ -> false) plain in
      let any_ok = Array.exists (fun (a : arm) -> match a.pt with Pcons { cname = "Ok"; _ } -> true | _ -> false) arms in
      if not (List.exists (fun (a : arm) -> whole a.pt) plain || (cons "Ok" && cons "Err") || (lit true && lit false)) then
        say e.pos true
          (if any_ok && not (cons "Err") then message "This match has no arm for an Err: one would stop the program." "Add an arm result.Err(e) -> ..., or end with _ -> ...."
           else message "This match has no arm for other values: one would stop the program." "Add an arm _ -> ... for the rest.")
    | _ -> ()
  and assigns i r (e : expr) =
    match e.e with
    | Assign ({ b = Local j; _ }, _) | Set { root = { b = Local j; _ }; _ } when j = i -> r := true
    | For { var = { b = Local j; _ }; _ } when j = i -> r := true
    | Destructure (pt, _) -> pat_names (fun (x : name) -> if x.b = Local i then r := true) pt; Resolve.children (assigns i r) e
    | Match { arms; _ } -> Array.iter (fun (a : arm) -> pat_names (fun (x : name) -> if x.b = Local i then r := true) a.pt) arms; Resolve.children (assigns i r) e
    | Lambda _ | Fn_def _ -> ()
    | _ -> Resolve.children (assigns i r) e
  (* Clippy's never_loop: a body that always leaves at its end runs once at most. *)
  and never_loops (e : expr) body _ =
    let k = Array.length body in
    if k > 0 && (match body.(k - 1).e with Break | Return _ -> true | _ -> false) then
      say e.pos true (message "This loop never loops: its body always leaves at its end." "Write it as an if, or end the body without break or return.")
  in
  Array.iter (fun (p : param) -> Option.iter go p.default) f.params;
  Array.iter go body;
  (* The statements of each block: what follows a way out, a value overwritten before it is read, a swap that loses one. *)
  let rec block (b : block) =
    let k = Array.length b in
    let flagged = ref false in
    Array.iteri
      (fun i (s : expr) ->
         (* ESLint's no-unreachable, go vet's unreachable. *)
         if i > 0 && (not !flagged) && leaves w b.(i - 1) then begin
           flagged := true;
           say s.pos true (message "This code never runs: what comes before it always leaves." "Take it out, or move it before the return or the break.")
         end;
         (match s.e with
          | Assign ({ b = Local v; text }, rhs) when v < n && not (reads_local v rhs) ->
            (* staticcheck's SA4006: assigned, then assigned again before any read. *)
            let rec next j =
              if j >= k then ()
              else
                match b.(j).e with
                | Assign ({ b = Local u; _ }, rhs2) when u = v -> if not (reads_local v rhs2) then
                    say (at_name s.pos text) true (message (Printf.sprintf "The value given to \"%s\" here is never read: line %d gives it another first." text (Pos.line b.(j).pos))
                                      "Take out this assignment, or read the value before the next one.")
                | _ -> if not (reads_local v b.(j) || has_leave b.(j)) then next (j + 1)
            in
            next (i + 1)
          | _ -> ());
         (* Clippy's almost_swapped: a = b, then b = a. *)
         (if i > 0 then
            match b.(i - 1).e, s.e with
            | Assign (x, { e = Var y; _ }), Assign (y2, { e = Var x2; _ }) when x.text = x2.text && y.text = y2.text && x.b = x2.b && y.b = y2.b && x.text <> y.text ->
              say (at_name s.pos y.text) true (message (Printf.sprintf "\"%s\" gets back its own value: the line above gave it to \"%s\"." y.text x.text) "To swap two values, write [a, b] = [b, a].")
            | _ -> ());
         sub s)
      b
  and sub (e : expr) =
    match e.e with
    | If (_, a, b) -> block a; block b
    | While { body; _ } -> block body
    | For { fbody; _ } -> block fbody
    | Lambda _ | Fn_def _ -> ()
    | _ -> Resolve.children sub e
  in
  block body;
  if not top then begin
    (* staticcheck's SA4009: a parameter given a value before it is read. *)
    let rec first i seen =
      if i < Array.length body then
        match body.(i).e with
        | Assign ({ b = Local p; text }, rhs) when p < np && not (List.mem p seen) && not (reads_local p rhs) ->
          say (at_name body.(i).pos text) true (message (Printf.sprintf "The parameter \"%s\" is given a value before it is read: what the caller passed is lost." text) "Give the new value another name.")
        | If _ | While _ | For _ | Match _ -> ()
        | _ -> first (i + 1) (List.filter (fun p -> reads_local p body.(i)) (List.init np Fun.id) @ seen)
    in
    first 0 [];
    Array.iteri
      (fun i name ->
         if name <> "_" && name <> "it" && not (String.contains name '#') then
           if i < np then begin
             (* TypeScript's noUnusedParameters, off unless cesia.toml asks it. *)
             if read.(i) = 0 && Array.length body > 0 then say (at_name f.fpos name) true (message (Printf.sprintf "The parameter \"%s\" is never read." name) "Take it out of the parameters, or read it.")
           end
           else
             match bound.(i) with
             | Some (pos, loop) when read.(i) = 0 ->
               let pos = at_name pos name in
               if loop then begin
                 (* ruff's B007. *)
                 let m = message (Printf.sprintf "The loop variable \"%s\" is never read." name) "Write for _ in ... when only the turns count." in
                 say pos true m;
                 Option.iter (fun src -> rename src path pos m name "_" "Name it _" true) src
               end
               else begin
                 (* pyflakes' F841, ESLint's no-unused-vars, TypeScript's noUnusedLocals. *)
                 let m = message (Printf.sprintf "The variable \"%s\" is given a value that is never read." name) "Take it out, or write _ = to keep only what the right side does." in
                 say pos true m;
                 Option.iter (fun src -> rename src path pos m name "_" "Write _ =" false) src
               end
             | Some (pos, _) when List.mem name outer ->
               (* pylint's redefined-outer-name: in Cesia an assignment makes a variable of the function. *)
               say (at_name pos name) true (message (Printf.sprintf "\"%s\" here is a new variable of this function: the \"%s\" outside stays as it is." name name)
                               "Give it another name; to change the one outside, return the new value.")
             | _ -> ())
      f.var_names;
    (* TypeScript's noImplicitReturns: a typed function that can end with missing. *)
    (match f.ret with
     | Some t when (not t.topt) && (not t.tbang) && Resolve.struct_fields f = None && Array.length body > 0 ->
       let last = body.(Array.length body - 1) in
       let falls = match last.e with
         | If (_, _, [||]) -> true
         | For _ | Assign _ | Set _ | Destructure _ -> true
         | While { cond = { e = Lbool true; _ }; has_break = false; _ } -> false
         | While _ -> true
         | _ -> false
       in
       if falls && not (leaves w last) then
         say last.pos true (message (Printf.sprintf "%s can end with missing, which its type %s doesn't take." f.fname t.tname) "Give the if an else, or end the function with a value.")
     | _ -> ())
  end;
  let names = if top then outer else outer @ Array.to_list f.var_names in
  List.iter (fun g -> if Resolve.struct_fields g = None then check_fn w add path src names ~top:false g) (List.rev !nested)

(* The names of a source, each with its place, the code inside its texts too, and whether a dot follows it. *)
let names_of src =
  match Lexer.tokens ~file:"" ~nesting:max_int src with
  | exception Pos.Load_error _ -> []
  | toks ->
    let out = ref [] in
    let rec scan (toks : Lexer.token array) =
      Array.iteri
        (fun i (tk : Lexer.token) ->
           match tk.t with
           | NAME s -> out := (s, tk.pos, i + 1 < Array.length toks && toks.(i + 1).t = DOT) :: !out
           | TEXT parts -> List.iter (function Lexer.Code c -> scan c | Plain _ -> ()) parts
           | _ -> ())
        toks
    in
    scan toks;
    !out

(* The checks of a whole file: a use never read, a private name of its top never used. *)
let file_checks w add path src (fn : func) =
  let names = names_of src in
  let body = Lazy.force fn.body in
  (* pyflakes' F401, ESLint's no-unused-vars, TypeScript's noUnusedLocals: a use whose package is never read. *)
  Array.iter
    (fun (e : expr) ->
       match e.e with
       | Use { ualias; unamed = []; _ } ->
         if not (List.exists (fun (s, p, dot) -> s = ualias && dot && Pos.line p <> Pos.line e.pos) names) then begin
           let m = message (Printf.sprintf "The package \"%s\" is never read." ualias) "Take out its use, or read a name of it." in
           add path e.pos true m;
           match Codes.line_text src (Pos.line e.pos) with
           | Some l when String.starts_with ~prefix:"use " (String.trim l) ->
             fix_at path e.pos m "Take out the use" true [ { Codes.line = Pos.line e.pos; col = 1; end_line = Pos.line e.pos + 1; end_col = 1; insert = "" } ]
           | _ -> ()
         end
       | _ -> ())
    body;
  (* ruff's B007 at the top of a file, where a loop variable is a variable of the file: its name written only there. *)
  let rec loops (e : expr) =
    match e.e with
    | For { var; fbody; _ } ->
      let count = List.length (List.filter (fun (s, _, _) -> s = var.text) names) in
      if count <= 1 && var.text <> "_" && not (Lexer.is_public var.text) then begin
        let pos = match column_of src (Pos.line e.pos) 1 var.text with Some c -> Pos.make (Pos.line e.pos) c | None -> e.pos in
        let m = message (Printf.sprintf "The loop variable \"%s\" is never read." var.text) "Write for _ in ... when only the turns count." in
        add path pos true m;
        rename src path pos m var.text "_" "Name it _" true
      end;
      Array.iter loops fbody
    | If (_, a, b) -> Array.iter loops a; Array.iter loops b
    | While { body; _ } -> Array.iter loops body
    | _ -> ()
  in
  Array.iter loops body;
  (* staticcheck's U1000, Clippy's dead_code: a private name of the top of a file that no file of its folder reads. A test
     file, whose functions cesia test calls, and an annotated definition, which its package reads, are left out. *)
  if not (Package.is_test path) then begin
    let dir = Filename.dirname path in
    let siblings =
      try Array.to_list (Sys.readdir dir) |> List.filter (fun f -> Filename.check_suffix f Package.suffix && f <> Filename.basename path)
      with Sys_error _ -> []
    in
    let others = lazy (List.concat_map (fun f -> try names_of (In_channel.with_open_bin (Filename.concat dir f) In_channel.input_all) with Sys_error _ -> []) siblings) in
    (* What the labels are on, from the names of their hidden functions, #@S@def;kind;part;line (Parser.noted): a label
       may take several lines, so the line above a definition can't tell. *)
    let labelled =
      Array.to_list body
      |> List.filter_map (fun (e : expr) ->
          match e.e with
          | Fn_def (n, _) when String.starts_with ~prefix:"#@" n.text ->
            (match String.split_on_char '@' n.text with [ _; _; d ] -> Some (List.hd (String.split_on_char ';' d)) | _ -> None)
          | _ -> None)
    in
    List.iter
      (fun (text, _, pos, _) ->
         let annotated = List.mem text labelled in
         if text <> "" && (not (Lexer.is_public text)) && Lexer.is_plain_name text && text <> "_" && not annotated then begin
           let count l = List.length (List.filter (fun (s, _, _) -> s = text) l) in
           if count names <= 1 && count (Lazy.force others) = 0 then
             add path pos true (message (Printf.sprintf "\"%s\" is defined and never used." text) "Take it out, or start its name with a capital to make it public.")
         end)
      (Resolve.definitions fn)
  end

(* cesia check: the checks of each file prepared, (path, host, code); [add] keeps what they find. *)
let check w (files : (string * int * func) list) add =
  List.iter
    (fun (path, host, (fn : func)) ->
       Array.iter (walk w (add path) (Hashtbl.create 64) host Dropped) (Lazy.force fn.body);
       let src = Suggest.source w path in
       (* The variables of the file, which an assignment in a function would hide; not its functions, which none would
          mean to assign. *)
       let top = List.filter_map (fun (text, _, _, fn) -> if Lexer.is_plain_name text && not fn then Some text else None) (Resolve.definitions fn) in
       check_fn w add path src top ~top:true fn;
       Option.iter (fun src -> file_checks w add path src fn) src)
    files
