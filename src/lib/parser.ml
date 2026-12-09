open Lexer
open Ast

(* Lines: a newline ends a statement. Ignore: inside () and {}. Row: inside [ ], it separates rows. *)
type mode = Lines | Ignore | Row

type p = {
  toks : token array;
  file : string;
  nesting : int;
  hooks : bool;  (* a hook before each statement *)
  mutable i : int;
  mutable depth : int;
  mutable mode : mode;
  mutable next_id : int;
  mutable loop : bool ref option;  (* the current loop, and whether it contains a break *)
  mutable in_function : bool;
  mutable in_index : int;  (* > 0: [end] means the end of the indexed array *)
  mutable saw_end : bool;
  mutable stmt_at : int;  (* where the current statement starts *)
  mutable bound : (string * Pos.t) list;  (* each name the file gives a value to, and where, reversed *)
  mutable first : expr option;  (* an operand already read, which the next [unary] gives *)
  mutable its : int;  (* the [it] read so far: arguments that read none need no search for one *)
  mutable after_if : int;  (* how the next [expr] takes an [if] after its value: 0 [a if c else b], 1 also a guard, 2 not *)
  mutable guard : (Pos.t * expr) option;  (* the [if c] of [return x if c], read by [expr] *)
  mutable imports : (string * (string * string * import)) list;  (* use x {B as C}: C to x, its path and the import *)
  mutable code : bool;  (* a statement other than a use is read at the top of the file *)
  mutable top : string;  (* the function at the top of the file whose parameters are read, else "" *)
  mutable noted : string list;  (* the labels read: @S@def;kind;part, which [note] checks for one twice on a place *)
  mutable extra : (unit -> expr) list;  (* what annotations add to the file, made at its end ([noted], [targets]) *)
}

let error p pos (m : Messages.t) =
  raise (Pos.Load_error { file = p.file; pos; kind = "syntax"; text = m.text; hint = m.hint })

let[@inline] cur p =
  if p.mode = Ignore then
    while p.toks.(p.i).t == NL do p.i <- p.i + 1 done;
  p.toks.(p.i)

let advance p = p.i <- p.i + 1

let[@inline] skip_nl p =
  while p.toks.(p.i).t == NL do p.i <- p.i + 1 done

let tok_text = function
  | INT i -> string_of_int i
  | FLOAT x -> Value.float_text x
  | TEXT _ -> "a text"
  | NAME n -> "\"" ^ n ^ "\""
  | NL -> "the end of the line"
  | EOF -> "the end of the file"
  | IF -> "if" | ELSE -> "else" | END -> "end" | FOR -> "for" | IN -> "in" | WHILE -> "while"
  | BREAK -> "break" | RETURN -> "return" | DEFN -> "defn" | MATCH -> "match" | STRUCT -> "struct" | INTERFACE -> "interface"
  | AND -> "and" | OR -> "or" | NOT -> "not" | THEN -> "then" | USE -> "use" | TRUE -> "true"
  | FALSE -> "false" | MISSING -> "missing" | PLUS -> "+" | MINUS -> "-" | STAR -> "*" | SLASH -> "/"
  | CARET -> "^" | ASSIGN -> "=" | EQEQ -> "==" | NE -> "!=" | LT -> "<" | LE -> "<=" | GT -> ">" | GE -> ">="
  | PLUSEQ -> "+=" | MINUSEQ -> "-=" | STAREQ -> "*=" | SLASHEQ -> "/=" | ARROW -> "->" | COLON -> ":"
  | SEMI -> ";" | COMMA -> "," | DOT -> "." | DOTDOT -> ".." | QUESTION -> "?" | BANG -> "!" | AT -> "@" | LP -> "(" | RP -> ")" | LB -> "[" | RB -> "]" | LC -> "{" | RC -> "}"

let unexpected p what =
  let t = cur p in
  error p t.pos (Messages.expected what (tok_text t.t))

let expect p tok what =
  if (cur p).t == tok then advance p else unexpected p what

let node p pos e =
  let id = p.next_id in
  p.next_id <- id + 1;
  { id; pos; e }

(* A token that is a whole expression, as 1 or x: no closure for it, as it is most of the code. *)
let literal p (t : token) e = advance p; node p t.pos e

let with_mode p mode f =
  let saved = p.mode in
  p.mode <- mode;
  let r = f () in
  p.mode <- saved;
  r

let[@inline] deeper p f =
  p.depth <- p.depth + 1;
  if p.depth > p.nesting then error p (cur p).pos Messages.too_nested;
  let r = f () in
  p.depth <- p.depth - 1;
  r

let name text = { text; b = Unresolved }

(* A name given a value: a variable, a parameter, a function, a struct, an interface, a loop variable or a pattern name. *)
let bind p text pos = p.bound <- (text, pos) :: p.bound

(* The package and the name that an imported name stands for, marked read: use x {B as C} makes C read x.B. *)
let imported p n = match List.assoc_opt n p.imports with Some (a, _, i) -> i.read <- true; Some a, i.orig | None -> None, n

(* x.B, where the file imports B of x: one spelling per name and file, the one its braces give. *)
let qualified p pos a n =
  List.iter (fun (_, (b, _, i)) -> if String.equal a b && String.equal n i.orig then error p pos (Messages.import_qualified a n i.local)) p.imports

(* A name, or the error that says what was wanted. *)
let[@inline] word p what = match (cur p).t with NAME n -> advance p; n | _ -> unexpected p what

(* A name given a value here. *)
let bound_name p what = let at = (cur p).pos in let n = word p what in bind p n at; n

(* Items up to [close], each read by [item], separated by commas, a comma allowed before [close], which is passed. *)
let comma_list p close item =
  let out = ref [] in
  while (cur p).t != close do
    out := item p :: !out;
    if (cur p).t == COMMA then advance p
    else if (cur p).t != close then unexpected p (Printf.sprintf "\",\" or \"%s\"" (tok_text close))
  done;
  advance p;
  List.rev !out

let hook p pos = node p pos (Hook { live = Bytes.empty })

(* The body of a short form: a single statement. *)
let hooked p pos (e : expr) = if p.hooks then [| hook p pos; e |] else [| e |]

(* Where the token after the [)] matching the current [(] is. *)
let paren_end p =
  let k = ref (p.i + 1) and depth = ref 1 in
  while !depth > 0 && p.toks.(!k).t != EOF do
    (match p.toks.(!k).t with
     | LP -> incr depth
     | RP -> decr depth
     | _ -> ());
    incr k
  done;
  if p.mode = Ignore then
    while p.toks.(!k).t == NL do incr k done;
  !k

let after_paren p = p.toks.(paren_end p).t

(* (r Rect) Area(, the current token being the parenthesis: no expression has two names in a row. A typed parameter has
   them too, in (s Shape) -> or defn (s Shape), but no name and parenthesis after it, except in the body of a defn on one
   line, which [function_expr] tells apart. *)
let is_receiver p =
  (match p.toks.(p.i + 1).t, p.toks.(p.i + 2).t with NAME _, NAME _ -> true | _ -> false)
  &&
  let k = paren_end p in
  (match p.toks.(k).t with NAME _ -> true | _ -> false) && p.toks.(k + 1).t == LP

(* Where a type written at token k ends, Point or geo.Point, either with ? and !: k itself if there is none. *)
let type_end p k =
  let bang j = if p.toks.(j).t == BANG then j + 1 else j in
  let opt j = bang (if p.toks.(j).t == QUESTION then j + 1 else j) in
  match p.toks.(k).t with
  | NAME _ when p.toks.(k + 1).t == DOT -> (match p.toks.(k + 2).t with NAME _ -> opt (k + 3) | _ -> k)
  | NAME _ -> opt (k + 1)
  | _ -> k

(* At token k, the end of the line of a defn header, after its return type if it has one. *)
let ends_header p k = match p.toks.(type_end p k).t with NL | EOF -> true | _ -> false

let next_tok p =
  let k = ref (p.i + 1) in
  if p.mode = Ignore then
    while p.toks.(!k).t == NL do incr k done;
  p.toks.(!k).t

(* Every expression passes here, so no closure: an error ends the parse, and nothing needs the depth back then. *)
let rec expr p =
  let after_if = p.after_if in
  p.after_if <- 0;
  p.depth <- p.depth + 1;
  if p.depth > p.nesting then error p (cur p).pos Messages.too_nested;
  let t = cur p in
  let e =
    match t.t with
    | NAME _ when next_tok p == ARROW -> lambda p
    | LP when after_paren p == ARROW -> lambda p
    | _ -> then_expr p
  in
  let e = if after_if < 2 && (cur p).t == IF then conditional p e after_if else e in
  p.depth <- p.depth - 1;
  e

(* a if c else b, the tree of if c a else b end. With no else, nothing changes from Cesia 1.0: the if starts a statement of
   its own, so the tokens are read again from it; after return or break, an if c that ends its line is a guard ([guarded]). *)
and conditional p yes after_if =
  let t = cur p in
  let back = (p.i, p.its, p.bound, p.first, p.saw_end) in
  advance p;
  let cond = then_expr p in
  if (cur p).t == ELSE then begin
    advance p;
    let no = expr p in
    node p t.pos (If (cond, arm p yes, arm p no))
  end
  else begin
    if after_if = 1 && line_ends p then p.guard <- Some (t.pos, cond)
    else begin
      let i, its, bound, first, saw_end = back in
      p.i <- i; p.its <- its; p.bound <- bound; p.first <- first; p.saw_end <- saw_end
    end;
    yes
  end

and line_ends p = let n = (cur p).t in n == NL || n == EOF

(* return x if c and break if c, when the condition ends the line: the tree of if c return x end. *)
and guarded p s =
  match p.guard with
  | Some (pos, cond) ->
    p.guard <- None;
    node p pos (If (cond, arm p s, [||]))
  | None when (cur p).t == IF ->
    let t = cur p in
    let back = (p.i, p.its, p.bound, p.first, p.saw_end) in
    advance p;
    let cond = then_expr p in
    if line_ends p then node p t.pos (If (cond, arm p s, [||]))
    else begin
      let i, its, bound, first, saw_end = back in
      p.i <- i; p.its <- its; p.bound <- bound; p.first <- first; p.saw_end <- saw_end;
      s
    end
  | None -> s

(* One branch, as [block] makes it: the debugger's hook first when it asks for one. *)
and arm p (e : expr) = if p.hooks then [| hook p e.pos; e |] else [| e |]

(* The head of a block, if c, while c, for x in xs, match x: an if after it starts the body. *)
and head p =
  p.after_if <- 2;
  expr p

(* x then f(a): the value becomes the last positional argument, or takes the place of a lone [it]. *)
and then_expr p =
  let l = ref (operators p) in
  let more = ref true in
  while !more do
    if p.mode = Lines && (cur p).t == NL && following p == THEN then skip_nl p;
    let t = cur p in
    if t.t == THEN then begin
      advance p;
      skip_nl p;
      let rhs = or_expr p in
      l := apply_then p t.pos !l rhs
    end
    else more := false
  done;
  !l

(* The first token after the newlines. *)
and following p =
  let k = ref p.i in
  while p.toks.(!k).t == NL do incr k done;
  p.toks.(!k).t

(* A ? or a ! that ends the right side comes after the pipe: x then f(a)? is f(a, x)?, and leaves the function that holds
   it, never the function it -> f(a, it) that a use of it would make of the whole side. *)
and apply_then p pos value (rhs : expr) =
  let arg v = { aname = None; value = v } in
  match rhs.e with
  | Question inner -> node p rhs.pos (Question (apply_then p pos value inner))
  | Bang inner -> node p rhs.pos (Bang (apply_then p pos value inner))
  | Call call when not (mentions_it call.callee) ->
    let is_it (a : arg) = is_it_alone a.value in
    if Array.exists is_it call.args then begin
      let args = Array.map (fun a -> if is_it a then { a with value } else a) call.args in
      node p pos (Call { call with args })
    end else begin
      let positional, named = List.partition (fun a -> a.aname = None) (Array.to_list call.args) in
      node p pos (Call { call with args = Array.of_list (positional @ [ arg value ] @ named) })
    end
  | _ ->
    let callee = if mentions_it rhs then short_function p rhs else rhs in
    node p pos (Call { callee; args = [| arg value |]; self_tail = false })

and is_it_alone (e : expr) =
  match e.e with
  | Var { text = "it"; _ } -> true
  | _ -> false

(* Without entering nested functions. *)
and mentions_it (e : expr) =
  is_it_alone e
  || begin
    let found = ref false in
    Resolve.children (fun x -> if mentions_it x then found := true) e;
    !found
  end

(* it -> body. The body was parsed in the enclosing function: its ids stay unique there. *)
and short_function p (body : expr) =
  let returned = node p body.pos (Return { rvalue = Some body; tail = true }) in
  let f =
    { fname = "<anonymous>"; params = [| { pname = "it"; default = None; ptype = None } |]; ret = None;
      body = Lazy.from_val [| returned |]; nnodes = p.next_id; fpos = body.pos; nvars = 0; var_names = [||]; captures = [||];
      maybe_undef = [||]; has_return = false; has_self_tail = false; kept = 0; cell_of = [||]; export_of = [||];
      no_number = None; named = false }
  in
  node p body.pos (Lambda f)

(* An argument mentioning [it] without being a lone [it] becomes the function it -> argument. *)
and it_sugar p (args : arg array) =
  Array.map
    (fun (a : arg) ->
       if (not (is_it_alone a.value)) && mentions_it a.value then { a with value = short_function p a.value } else a)
    args

(* The body of a function: its node ids restart from zero. *)
and in_func p fname fpos parse =
  let saved_id = p.next_id and saved_loop = p.loop and saved_fn = p.in_function and saved_top = p.top in
  p.next_id <- 0;
  p.loop <- None;
  p.in_function <- true;
  p.top <- (if saved_fn then "" else fname);
  let params, ret, body = parse () in
  let nnodes = p.next_id in
  p.next_id <- saved_id;
  p.loop <- saved_loop;
  p.in_function <- saved_fn; p.top <- saved_top;
  { fname; params; ret; body = Lazy.from_val body; nnodes; fpos; nvars = 0; var_names = [||]; captures = [||];
    maybe_undef = [||]; has_return = false; has_self_tail = false; kept = 0; cell_of = [||]; export_of = [||];
    no_number = None; named = false }

(* NAME [TYPE] [= default]: a parameter, or a field of a struct in either form. *)
and param p what =
  let ls = labels p in
  let pname = word p what in
  List.iter (fun i -> note p i p.top (if what = "a field name" then "field" else "param") pname) ls;
  let ptype = match (cur p).t with NAME _ -> Some (value_type p) | _ -> None in
  let default = if (cur p).t == ASSIGN then (advance p; Some (expr p)) else None in
  { pname; default; ptype }

(* Point, geo.Point, and ? when it also takes missing. *)
and type_ref p =
  let tpos = (cur p).pos in
  let first = word p "a type" in
  let tpkg, tname =
    if (cur p).t == DOT then (advance p; let n = word p "a type" in qualified p tpos first n; Some first, n)
    else if List.mem first Resolve.kinds then None, first else imported p first in
  let topt = (cur p).t == QUESTION in
  if topt then advance p;
  let tbang = (cur p).t == BANG in
  if tbang then advance p;
  { tpos; tpkg; tname; topt; tbang; tb = Unresolved }

(* The type of a parameter or a field, which gives no Err. *)
and value_type p =
  let t = type_ref p in
  if t.tbang then error p t.tpos Messages.bang_value;
  t

(* (params) or { fields }. *)
and listed ?(binds = false) p opening close what =
  with_mode p Ignore (fun () ->
      expect p opening (Printf.sprintf "\"%s\"" (tok_text opening));
      Array.of_list (comma_list p close (fun p -> let at = (cur p).pos in let q = param p what in if binds then bind p q.pname at; q)))

and params p = listed ~binds:true p LP RP "a parameter name"

and lambda p =
  let pos = (cur p).pos in
  let f =
    in_func p "<anonymous>" pos (fun () ->
        let ps =
          match (cur p).t with
          | NAME pname -> bind p pname (cur p).pos; advance p; [| { pname; default = None; ptype = None } |]
          | _ -> params p
        in
        Array.iter (fun q -> Option.iter (fun t -> error p t.tpos Messages.lambda_type) q.ptype) ps;
        let arrow = cur p in
        expect p ARROW "\"->\"";
        skip_nl p;
        let body = expr p in
        ps, None, hooked p body.pos (node p arrow.pos (Return { rvalue = Some body; tail = true })))
  in
  node p pos (Lambda f)

(* defn name(params) body end, defn (r Rect) name(params) body end, or defn (params) body end, after the keyword. *)
and function_expr p pos =
  with_mode p Lines (fun () ->
      (* A method starts a statement, and its parameters end their line, or its return type does: defn (p Pt) Text(p.X) end
         is a function. *)
      let method_line () =
        let saved = p.i in
        p.i <- paren_end p + 1;
        let k = paren_end p in
        p.i <- saved;
        ends_header p k
      in
      let named =
        match (cur p).t with NAME _ -> true | LP -> p.i - 1 = p.stmt_at && is_receiver p && method_line () | _ -> false
      in
      let self, key, fname = if named then definition_name p else [||], "", "<anonymous>" in
      let f =
        in_func p fname pos (fun () ->
            let ps = Array.append self (params p) in
            let ret = match (cur p).t with NAME _ when ends_header p p.i -> Some (type_ref p) | _ -> None in
            let body = block p (fun t -> t == END) in
            expect p END "end";
            ps, ret, body)
      in
      if named then node p pos (Fn_def (name key, f)) else node p pos (Lambda f))

(* What a definition says before its parameters: (r Rect) Area, Rect.Square or a plain name. Gives the object as a parameter,
   the name inside the core, where a static method has the mark that Lexer.split_method reads, and the name to show. *)
and definition_name p =
  let word what = word p what in
  if (cur p).t == LP then begin
    advance p;
    let pname = bound_name p "a parameter name" in
    let sname = word "the name of a struct" in
    if (cur p).t == DOT then error p (cur p).pos Messages.method_foreign;
    expect p RP "\")\"";
    let shown = sname ^ "." ^ word "a method name" in
    [| { pname; default = None; ptype = None } |], shown, shown
  end
  else begin
    let at = (cur p).pos in
    let n = word "a name" in
    if (cur p).t == DOT then begin
      advance p;
      let at = (cur p).pos in
      let m = word "a method name" in
      if (cur p).t == DOT then error p (cur p).pos Messages.method_foreign;
      if m = "From" then error p at (Messages.from_static n);
      [||], n ^ ":" ^ m, n ^ "." ^ m
    end
    else (bind p n at; [||], n, n)
  end

(* (params) = expression, or (params) Type = expression, after what [definition_name] gives. *)
and short_def p pos (self, key, fname) =
  let f =
    in_func p fname pos (fun () ->
        let ps = Array.append self (params p) in
        let ret = match (cur p).t with NAME _ -> Some (type_ref p) | _ -> None in
        let eq = cur p in
        expect p ASSIGN "\"=\"";
        skip_nl p;
        let body = expr p in
        ps, ret, hooked p body.pos (node p eq.pos (Return { rvalue = Some body; tail = true })))
  in
  node p pos (Fn_def (name key, f))

and or_expr p =
  let l = ref (and_expr p) in
  while (cur p).t == OR do
    let pos = (cur p).pos in
    advance p;
    skip_nl p;
    l := node p pos (Or (!l, and_expr p))
  done;
  !l

and and_expr p =
  let l = ref (not_expr p) in
  while (cur p).t == AND do
    let pos = (cur p).pos in
    advance p;
    skip_nl p;
    l := node p pos (And (!l, not_expr p))
  done;
  !l

(* Most expressions are a lone operand, as a name or a call: read it, and climb the levels of the operators only when one
   follows. *)
and operators p =
  if (cur p).t == NOT then or_expr p
  else begin
    let u = unary p in
    match (cur p).t with
    | OR | AND | EQEQ | NE | LT | LE | GT | GE | IN | DOTDOT | COLON | PLUS | MINUS | STAR | SLASH ->
      p.first <- Some u;
      or_expr p
    | _ -> u
  end

and not_expr p =
  if p.first == None && (cur p).t == NOT then begin
    let pos = (cur p).pos in
    advance p;
    node p pos (Not (deeper p (fun () -> not_expr p)))
  end else compare p

and compare p =
  let l = range p in
  let op =
    match (cur p).t with
    | EQEQ -> Some Eq | NE -> Some Ne | LT -> Some Lt | LE -> Some Le | GT -> Some Gt | GE -> Some Ge
    | _ -> None
  in
  match op with
  | None ->
    if (cur p).t == IN then begin
      let pos = (cur p).pos in
      advance p;
      skip_nl p;
      node p pos (In_op (l, range p))
    end else l
  | Some op ->
    let pos = (cur p).pos in
    advance p;
    skip_nl p;
    node p pos (Bin (op, l, range p))

(* a..b, both included. A key of a dictionary is read apart, so a : here is a range written as before 0.3. *)
and range p =
  let l = additive p in
  match (cur p).t with
  | DOTDOT ->
    let pos = (cur p).pos in
    advance p;
    skip_nl p;
    node p pos (Range (l, additive p))
  | COLON -> error p (cur p).pos Messages.colon_range
  | _ -> l

(* Inside [ ], [a -b] makes two values: space before the sign, none after. *)
and starts_value p =
  p.mode = Row
  && (let t = cur p in
      t.sp && (t.t == MINUS || t.t == PLUS) && not p.toks.(p.i + 1).sp)

and additive p =
  let l = ref (multiplicative p) in
  let more = ref true in
  while !more do
    let t = cur p in
    match t.t with
    | (PLUS | MINUS) when not (starts_value p) ->
      advance p;
      skip_nl p;
      l := node p t.pos (Bin ((if t.t == PLUS then Add else Sub), !l, multiplicative p))
    | _ -> more := false
  done;
  !l

and multiplicative p =
  let l = ref (unary p) in
  let more = ref true in
  while !more do
    let t = cur p in
    match t.t with
    | STAR | SLASH ->
      advance p;
      skip_nl p;
      l := node p t.pos (Bin ((if t.t == STAR then Mul else Div), !l, unary p))
    | _ -> more := false
  done;
  !l

and unary p =
  match p.first with
  | Some u -> p.first <- None; u
  | None ->
  if (cur p).t == MINUS then begin
    let pos = (cur p).pos in
    advance p;
    let a = deeper p (fun () -> unary p) in
    match a.e with
    | Lint i -> node p pos (Lint (-i))
    | Lfloat x -> node p pos (Lfloat (-.x))
    | _ -> node p pos (Neg a)
  end else power p

and power p =
  let base = postfix p in
  if (cur p).t == CARET then begin
    let pos = (cur p).pos in
    advance p;
    skip_nl p;
    node p pos (Bin (Pow, base, deeper p (fun () -> unary p)))
  end else base

and postfix p = postfix_after p (primary p)

(* The calls, indexes, ?, ! and fields after e, as a loop with no closure: postfix runs for every operand of the code. *)
and postfix_after p e =
  let t = cur p in
  match t.t with
  | LP when not t.sp ->
    advance p;
    let before = p.its in
    let args = call_args p in
    let args = if p.its = before then args else it_sugar p args in
    let args = if starts_block p then with_block p args else no_hole p args in
    postfix_after p (node p e.pos (Call { callee = e; args; self_tail = false }))
  | LB when not t.sp ->
    advance p;
    let ixs, uses_end = index_args p in
    postfix_after p (node p t.pos (Index (e, ixs, uses_end)))
  | QUESTION ->
    if t.sp then error p t.pos (Messages.sign_space "?");
    if not p.in_function then error p t.pos Messages.question_file;
    advance p;
    postfix_after p (node p t.pos (Question e))
  (* != is one token, read by the lexer first: a!=b is not-equal, and a! == b unwraps. *)
  | BANG ->
    if t.sp then error p t.pos (Messages.sign_space "!");
    advance p;
    postfix_after p (node p t.pos (Bang e))
  | DOT ->
    advance p;
    let n = word p "a field name" in
    (match e.e with Var { text; _ } -> qualified p e.pos text n | _ -> ());
    postfix_after p (node p t.pos (Field (e, n)))
  | _ -> e

and call_args p =
  with_mode p Ignore (fun () ->
      Array.of_list
        (comma_list p RP (fun p ->
             match (cur p).t with
             | NAME n when next_tok p == ASSIGN -> advance p; advance p; { aname = Some n; value = expr p }
             (* not = true, as text.ByteFindAny takes: the keyword names an argument, as not then = reads as nothing else. *)
             | NOT when next_tok p == ASSIGN -> advance p; advance p; { aname = Some "not"; value = expr p }
             | _ -> { aname = None; value = expr p })))

(* f(args) do x, y: do right after the parenthesis, on its line, and before a name or the line end, so that do stays a plain
   name elsewhere. *)
and starts_block p =
  match p.toks.(p.i).t with NAME "do" -> (match p.toks.(p.i + 1).t with NAME _ | NL -> true | _ -> false) | _ -> false

(* The place of the argument that is _ alone, or -1. *)
and hole p (args : arg array) =
  let at = ref (-1) in
  for k = 0 to Array.length args - 1 do
    match args.(k).value.e with
    | Var { text = "_"; _ } -> if !at >= 0 then error p args.(k).value.pos Messages.hole_twice else at := k
    | _ -> ()
  done;
  !at

and no_hole p args =
  for k = 0 to Array.length args - 1 do
    match args.(k).value.e with Var { text = "_"; _ } -> error p args.(k).value.pos Messages.hole_alone | _ -> ()
  done;
  args

(* f(args) do params, the body, end: the function defn (params) body end, the same tree, which takes the place of the
   argument that is _ alone, or else comes first: the mirror of then, whose value takes the place of it, or else comes
   last. *)
and with_block p args =
  let pos = p.toks.(p.i).pos in
  advance p;
  let f =
    with_mode p Lines (fun () ->
        in_func p Messages.do_block pos (fun () ->
            let rec names acc =
              let at = (cur p).pos in
              let q = param p "a parameter name" in
              bind p q.pname at;
              if (cur p).t == COMMA then (advance p; names (q :: acc)) else List.rev (q :: acc)
            in
            let ps = if (cur p).t == NL then [||] else Array.of_list (names []) in
            if (cur p).t != NL then error p (cur p).pos Messages.block_line;
            let body = block p (fun t -> t == END) in
            expect p END "end";
            ps, None, body))
  in
  let block = node p pos (Lambda f) in
  match hole p args with
  | -1 -> Array.append [| { aname = None; value = block } |] args
  | k -> Array.mapi (fun i (a : arg) -> if i = k then { a with value = block } else a) args

and index_args p =
  with_mode p Ignore (fun () ->
      let saved_end = p.saw_end in
      p.saw_end <- false;
      p.in_index <- p.in_index + 1;
      let out = comma_list p RB (fun p -> if (cur p).t == COLON && (next_tok p == COMMA || next_tok p == RB) then (advance p; All) else Ix (expr p)) in
      p.in_index <- p.in_index - 1;
      let uses_end = p.saw_end in
      p.saw_end <- saved_end;
      Array.of_list out, uses_end)

(* A pattern. {a, b}, {x: p}, [a, b], a name, _, or a literal. *)
and pattern p =
  let t = cur p in
  match t.t with
  | NAME "_" -> advance p; Pwild
  | NAME n when p.toks.(p.i + 1).t == LP && not p.toks.(p.i + 1).sp -> advance p; let a, o = imported p n in constructor p a o t.pos
  | NAME a when p.toks.(p.i + 1).t == DOT && p.toks.(p.i + 3).t == LP && not p.toks.(p.i + 3).sp ->
    (match p.toks.(p.i + 2).t with
     | NAME n -> qualified p t.pos a n; advance p; advance p; advance p; constructor p (Some a) n t.pos
     | _ -> unexpected p "a pattern")
  | NAME n -> bind p n t.pos; advance p; Pname (name n)
  | LB ->
    advance p;
    with_mode p Ignore (fun () -> Parray (Array.of_list (comma_list p RB pattern)))
  | LC ->
    advance p;
    with_mode p Ignore (fun () ->
        Pstruct
          (Array.of_list
             (comma_list p RC (fun p ->
                  let at = (cur p).pos in
                  let n = word p "a field name" in
                  if (cur p).t == COLON then (advance p; n, pattern p) else (bind p n at; n, Pname (name n))))))
  | INT _ | FLOAT _ | TEXT _ | TRUE | FALSE | MISSING | MINUS -> Plit (unary p)
  | _ -> unexpected p "a pattern"

(* After the name of a struct in a pattern, the current token being its parenthesis: its fields. *)
and constructor p cpkg cname cpos =
  advance p;
  with_mode p Ignore (fun () -> Pcons { cpkg; cname; cargs = Array.of_list (comma_list p RP pattern); cpos })

(* The token after the ] or } matching the current token. *)
and after_close p =
  let k = ref (p.i + 1) and depth = ref 1 in
  while !depth > 0 && p.toks.(!k).t != EOF do
    (match p.toks.(!k).t with
     | LB | LC | LP -> incr depth
     | RB | RC | RP -> decr depth
     | _ -> ());
    incr k
  done;
  p.toks.(!k).t

(* After {: fields. *)
and struct_lit p pos =
  with_mode p Ignore (fun () ->
      let saved_index = p.in_index in
      p.in_index <- 0;
      match (cur p).t with
      | TEXT _ | INT _ | FLOAT _ | LP -> dict_lit p pos saved_index
      | _ -> fields_lit p pos saved_index)

(* {"a": 1, 2: "b", (key): 3}: a key is a literal, or an expression in parentheses. *)
and dict_lit p pos saved_index =
  let pairs = comma_list p RC (fun p -> let key = primary p in expect p COLON "\":\""; key, expr p) in
  p.in_index <- saved_index;
  let args = Array.of_list (List.concat_map (fun (key, value) -> [ { aname = None; value = key }; { aname = None; value } ]) pairs) in
  (* Keys that are texts of the code, few and each once, make their keys once, as names do. *)
  let keys = List.filteri (fun i _ -> i mod 2 = 0) (Array.to_list args) in
  let text (a : arg) = match a.value.e with Ltext s -> Some s | _ -> None in
  let names = List.filter_map text keys in
  if List.length names = List.length keys && List.length names <= 32 && List.length (List.sort_uniq String.compare names) = List.length names
  then node p pos (Struct_lit { sname = None; sfields = Array.of_list (List.mapi (fun i n -> n, args.((2 * i) + 1).value) names) })
  else node p pos (Call { callee = node p pos (Var { text = "#dict"; b = Unresolved }); args; self_tail = false })

and fields_lit p pos saved_index =
  let fields = comma_list p RC (fun p -> let n = word p "a field name" in expect p COLON "\":\""; n, expr p) in
  p.in_index <- saved_index;
  node p pos (Struct_lit { sname = None; sfields = Array.of_list fields })

(* struct Name { field, field = default }, or struct Name and a line end, then one field per line until end: a function
   that builds the struct. *)
and struct_def ?(on = false) p pos =
  if p.in_function then error p pos Messages.struct_nested;
  advance p;
  let sname = bound_name p "a struct name" in
  if on then targets p pos sname;
  let f =
    in_func p sname pos (fun () ->
        let ps = if p.toks.(p.i).t == NL then field_lines ~on:(if on then sname else "") p else listed p LC RC "a field name" in
        (* A field that takes missing has it as its default. *)
        let optional q =
          match q.ptype with
          | Some t when t.topt && q.default = None -> { q with default = Some (node p t.tpos Lmissing) }
          | _ -> q
        in
        let ps = Array.map optional ps in
        let sfields = Array.map (fun q -> q.pname, node p pos (Var (name q.pname))) ps in
        let body = node p pos (Struct_lit { sname = Some sname; sfields }) in
        ps, None, [| node p pos (Return { rvalue = Some body; tail = true }) |])
  in
  node p pos (Fn_def (name sname, f))

(* The fields of the block form, each alone on its line, up to end. *)
(* annotation S on [defn, value, struct, field, param] many, after S: the marks #S, #S@many and #S@T of each target. *)
and targets p pos s =
  p.i <- p.i + 1;
  expect p LB "\"[\"";
  let target p = let at = (cur p).pos in match (cur p).t with DEFN -> advance p; "defn" | STRUCT -> advance p; "struct"
    | NAME ("value" | "field" | "param" as t) -> advance p; t | _ -> error p at Messages.note_target in
  let ts = with_mode p Ignore (fun () -> comma_list p RB target) in
  let ts = match (cur p).t with NAME "many" -> advance p; "many" :: ts | _ -> ts in
  p.extra <- List.map (fun t () -> node p pos (Fn_def (name ("#" ^ s ^ t), in_func p "#" pos (fun () -> [||], None, [||]))))
      ("" :: List.map (( ^ ) "@") ts) @ p.extra

(* The labels @S, @pkg.S or @S(args) before a definition, a field or a parameter: the token after each @. *)
and labels p = if (cur p).t != AT then [] else (advance p; let i = p.i in ignore (postfix p); skip_nl p; i :: labels p)

(* The annotation a label names: its package's alias, or none, and its name. *)
and labelled p i =
  match p.toks.(i).t, p.toks.(i + 1).t, p.toks.(i + 2).t with
  | NAME a, DOT, NAME s -> Some a, s | NAME s, _, _ -> imported p s | _ -> error p p.toks.(i).pos Messages.note_form

(* A label on what [def] defines at the top of the file, a [kind] of target, [part] its field or parameter. *)
and note p i def kind part =
  if not (Lexer.is_plain_name def) then error p p.toks.(i).pos Messages.note_place;
  let a, s = labelled p i in
  let k = Printf.sprintf "@%s%s@%s;%s;%s" (Option.fold ~none:"" ~some:(fun a -> a ^ "~") a) s def kind part in
  let many = List.mem k p.noted in
  p.noted <- k :: p.noted;
  p.extra <- (fun () -> noted p i def (k ^ ";" ^ string_of_int (Pos.line p.toks.(i).pos)) (a, s) kind many) :: p.extra

(* A label as a hidden function #@S@def;kind;part;line, () -> S(args), which program.Collected calls. It reads def (a
   variable of the file so lives in its cell while the file runs), then S and S's marks: what S's declaration doesn't
   allow there is refused at load, at the label (Messages.undefined). *)
and noted p i def k (a, s) kind many =
  let at = p.toks.(i).pos in
  let named n = node p at (match a with Some a -> Field (node p at (Var (name a)), n) | None -> Var (name n)) in
  let f = in_func p "@" at (fun () ->
      p.i <- i;
      let e = match postfix p with
        | { e = Call { callee = { e = Var _ | Field ({ e = Var _; _ }, _); _ }; args; _ }; _ } as e when args <> [||] -> e
        | { e = Var _ | Field ({ e = Var _; _ }, _); _ } as e -> node p at (Call { callee = e; args = [||]; self_tail = false })
        | _ -> error p at Messages.note_form in
      let marks = [ s; "#" ^ s; "#" ^ s ^ "@" ^ kind ] @ if many then [ "#" ^ s ^ "@many" ] else [] in
      [||], None, Array.of_list (node p at (Var (name def)) :: List.map named marks @ [ node p at (Return { rvalue = Some e; tail = true }) ])) in
  node p at (Fn_def (name ("#" ^ k), f))

and field_lines ?(on = "") p =
  with_mode p Lines (fun () ->
      let out = ref [] in
      skip_nl p;
      while (cur p).t != END do
        if (cur p).t == EOF then unexpected p "end";
        (match (cur p).t, p.toks.(p.i + 1).t with
         | NAME _, (NL | ASSIGN | COMMA | NAME _ | END) | AT, _ -> out := param p "a field name" :: !out
         | DEFN, NAME ("Collect" | "Wrap" as m) when on <> "" ->
           (match (advance p; function_expr p (cur p).pos).e with
            | Fn_def (_, f) -> p.extra <- (fun () -> node p f.fpos (Fn_def (name (on ^ ":" ^ m), { f with fname = on ^ "." ^ m }))) :: p.extra
            | _ -> ())
         | _ -> error p (cur p).pos Messages.struct_not_field);
        (match (cur p).t with
         | NL -> skip_nl p
         | COMMA | NAME _ -> error p (cur p).pos Messages.struct_line
         | _ -> unexpected p "the end of the line")
      done;
      advance p;
      Array.of_list (List.rev !out))

(* interface Name { Method(params), ... }, or interface Name and a line end, then one method per line until end. *)
and interface_def p pos =
  if p.in_function || p.depth > 1 then error p pos Messages.interface_nested;
  advance p;
  let iname = bound_name p "an interface name" in
  let imethods =
    if p.toks.(p.i).t != NL then
      with_mode p Ignore (fun () ->
          expect p LC "\"{\"";
          comma_list p RC iface_method)
    else
      with_mode p Lines (fun () ->
          let out = ref [] in
          skip_nl p;
          while (cur p).t != END do
            if (cur p).t == EOF then unexpected p "end";
            out := iface_method p :: !out;
            (match (cur p).t with
             | NL -> skip_nl p
             | COMMA | NAME _ -> error p (cur p).pos Messages.interface_line
             | _ -> unexpected p "the end of the line")
          done;
          advance p;
          List.rev !out)
  in
  node p pos (Interface { iname; imethods = Array.of_list imethods })

(* Name(params) and maybe its return type, with no body and no default. *)
and iface_method p =
  match (cur p).t, next_tok p with
  | NAME n, LP ->
    advance p;
    let ps = listed p LP RP "a parameter name" in
    Array.iter (fun q -> Option.iter (fun (d : expr) -> error p d.pos Messages.interface_default) q.default) ps;
    let ret = match (cur p).t, next_tok p with NAME _, LP -> None | NAME _, _ -> Some (type_ref p) | _ -> None in
    if (cur p).t == ASSIGN then error p (cur p).pos Messages.interface_body;
    n, ps, ret
  | _ -> error p (cur p).pos Messages.interface_not_method

(* After [: rows, or a comprehension. *)
and array_lit p pos =
  with_mode p Row (fun () ->
      let saved_index = p.in_index in
      p.in_index <- 0;
      let rows = ref [] and row = ref [] in
      let end_row () =
        if !row <> [] then begin
          rows := Array.of_list (List.rev !row) :: !rows;
          row := []
        end
      in
      let result = ref None in
      while !result = None do
        let t = cur p in
        match t.t with
        | RB ->
          advance p;
          end_row ();
          result := Some (node p pos (Array_lit (Array.of_list (List.rev !rows))))
        | SEMI when next_tok p == SEMI -> error p t.pos Messages.semis_in_array
        | SEMI | NL -> advance p; end_row ()
        | COMMA -> advance p; skip_nl p
        | FOR when !rows = [] && List.length !row = 1 ->
          advance p;
          let cvar = name (bound_name p "a variable") in
          expect p IN "in";
          let csrc = head p in
          let cguard =
            if (cur p).t == IF then begin
              advance p;
              Some (expr p)
            end else None
          in
          skip_nl p;
          expect p RB "\"]\"";
          result := Some (node p pos (Comp { cbody = List.hd !row; cvar; csrc; cguard }))
        | _ -> row := expr p :: !row
      done;
      p.in_index <- saved_index;
      Option.get !result)

and primary p =
  let t = cur p in
  match t.t with
  | INT i -> literal p t (Lint i)
  | FLOAT x -> literal p t (Lfloat x)
  | TRUE -> literal p t (Lbool true)
  | FALSE -> literal p t (Lbool false)
  | MISSING -> literal p t Lmissing
  | TEXT parts -> advance p; text p t.pos parts
  | NAME n ->
    if String.equal n "it" then p.its <- p.its + 1;
    (match imported p n with Some a, o -> literal p t (Field (node p t.pos (Var (name a)), o)) | None, _ -> literal p t (Var (name n)))
  | LP ->
    advance p;
    let e = with_mode p Ignore (fun () -> expr p) in
    with_mode p Ignore (fun () -> expect p RP "\")\"");
    e
  | IF -> advance p; with_mode p Lines (fun () -> if_expr p t.pos)
  | WHILE -> advance p; with_mode p Lines (fun () -> while_expr p t.pos)
  | FOR -> advance p; with_mode p Lines (fun () -> for_expr p t.pos)
  | MATCH -> advance p; with_mode p Lines (fun () -> match_expr p t.pos)
  | DEFN -> advance p; function_expr p t.pos
  | LB -> advance p; array_lit p t.pos
  | LC -> advance p; struct_lit p t.pos
  | END when p.in_index > 0 ->
    p.saw_end <- true;
    literal p t End_index
  | _ -> unexpected p "an expression"

and text p pos parts =
  match parts with
  | [ Plain s ] -> node p pos (Ltext s)
  | _ ->
    let part = function
      | Plain s -> Lit s
      | Code toks ->
        let sub = { p with toks; i = 0; mode = Ignore } in
        let e = expr sub in
        if (cur sub).t != EOF then unexpected sub "the end of the code";
        p.next_id <- sub.next_id;
        p.its <- sub.its;
        Hole e
    in
    node p pos (Interp (Array.of_list (List.map part parts)))

and if_expr p pos =
  let cond = head p in
  let yes = block p (fun t -> t == ELSE || t == END) in
  (* Nothing before the else: the condition took what was meant as the branch, as -1 in if x < 0 -1 else 0 end. *)
  if Array.length yes = 0 && (cur p).t == ELSE then error p (cur p).pos Messages.empty_branch;
  let no =
    if (cur p).t == ELSE then begin
      let else_pos = (cur p).pos in
      advance p;
      if (cur p).t == IF then begin
        advance p;
        [| if_expr p else_pos |]
      end else begin
        let b = block p (fun t -> t == END) in
        expect p END "end";
        b
      end
    end else begin
      expect p END "end";
      [||]
    end
  in
  node p pos (If (cond, yes, no))

and while_expr p pos =
  let cond = head p in
  let saved = p.loop in
  let flag = ref false in
  p.loop <- Some flag;
  let body = block p (fun t -> t == END) in
  p.loop <- saved;
  expect p END "end";
  node p pos (While { cond; body; has_break = !flag })

and match_expr p pos =
  let saved = p.in_index in
  p.in_index <- 0;
  let subject = head p in
  let arms = ref [] in
  skip_nl p;
  while (cur p).t != END do
    if (cur p).t == ELSE then begin
      advance p;
      expect p ARROW "\"->\"";
      skip_nl p;
      arms := { pt = Pwild; guard = None; abody = expr p } :: !arms
    end else begin
      let pt = pattern p in
      let guard =
        if (cur p).t == IF then begin
          advance p;
          Some (then_expr p)
        end else None
      in
      expect p ARROW "\"->\"";
      skip_nl p;
      arms := { pt; guard; abody = expr p } :: !arms
    end;
    skip_nl p
  done;
  advance p;
  p.in_index <- saved;
  node p pos (Match { subject; arms = Array.of_list (List.rev !arms) })

and for_expr p pos =
  let var = name (bound_name p "a variable") in
  expect p IN "in";
  let iter = head p in
  let saved = p.loop in
  let flag = ref false in
  p.loop <- Some flag;
  let fbody = block p (fun t -> t == END) in
  p.loop <- saved;
  expect p END "end";
  node p pos (For { var; iter; fbody; f_break = !flag })

and block p stop =
  with_mode p Lines (fun () ->
      deeper p (fun () ->
          let saved_index = p.in_index in
          p.in_index <- 0;
          let items = ref [] in
          skip_nl p;
          while not (stop (cur p).t) do
            if (cur p).t == EOF then unexpected p "end";
            let pos = (cur p).pos in
            let s = stmt p in
            (match s.e with Use _ -> () | _ -> if not p.in_function then p.code <- true);
            (* A file-level definition and a use run nothing: no stop on them. *)
            (match s.e with
             | Fn_def _ when not p.in_function -> ()
             | Use _ | Interface _ -> ()
             | _ -> if p.hooks then items := hook p pos :: !items);
            items := s :: !items;
            skip_nl p
          done;
          p.in_index <- saved_index;
          Array.of_list (List.rev !items)))

(* Is the ( at token k the start of name(params) = expression, or name(params) Type = expression? *)
and after_call_is_def p k =
  let saved = p.i in
  p.i <- k;
  let j = paren_end p in
  p.i <- saved;
  p.toks.(type_end p j).t == ASSIGN

(* Rect.Unit() = ... *)
and short_method p =
  (not p.in_function)
  && next_tok p == DOT
  && (match p.toks.(p.i + 2).t with NAME _ -> true | _ -> false)
  && (let t = p.toks.(p.i + 3) in t.t == LP && not t.sp)
  && after_call_is_def p (p.i + 3)

and stmt p =
  let t = cur p in
  p.stmt_at <- p.i;
  match t.t with
  | BREAK ->
    (match p.loop with
     | Some flag -> flag := true
     | None -> error p t.pos Messages.break_outside);
    advance p;
    guarded p (node p t.pos Break)
  | STRUCT -> struct_def p t.pos
  | NAME "annotation" when (not p.in_function) && (match next_tok p, p.toks.(p.i + 2).t with NAME _, NAME "on" -> true | _ -> false) ->
    struct_def ~on:true p t.pos
  | AT ->
    let ls = labels p in
    let first = (cur p).t in
    let s = stmt p in
    (match s.e with
     | (Fn_def (n, _) | Assign (n, _)) when not p.in_function ->
       let kind = match s.e, first with Assign _, _ -> "value" | _, (STRUCT | NAME "annotation") -> "struct" | _ -> "defn" in
       List.iter (fun i -> note p i n.text kind "") ls
     | _ -> error p t.pos Messages.note_place);
    s
  | INTERFACE -> interface_def p t.pos
  | USE ->
    if p.in_function then error p t.pos Messages.use_nested;
    advance p;
    let start = (cur p).pos in
    (* A folder before the last part may hold - and . with no space around them, as www-celestial or gitlab.com in
       deps/www-celestial/cesia-lang/x and deps/gitlab.com/x/y/z. The last part is the name in the code. *)
    let rec glued n =
      let t = cur p and after = p.toks.(p.i + 1) in
      match t.t, after.t with
      | (MINUS | DOT), NAME m when (not t.sp) && not after.sp ->
        advance p;
        advance p;
        glued (n ^ (if t.t == MINUS then "-" else ".") ^ m)
      | _ -> n
    in
    let rec path_from acc =
      match (cur p).t with
      | NAME n ->
        advance p;
        let start = p.i in
        let n' = glued n in
        if (cur p).t == SLASH then begin
          advance p;
          path_from (acc ^ n' ^ "/")
        end
        else begin
          p.i <- start;
          acc ^ n
        end
      | DOT | DOTDOT -> error p start Messages.use_relative
      | TEXT [ Plain s ] -> error p start (Messages.use_quoted s)
      | _ -> unexpected p "a package name"
    in
    let upath = path_from "" in
    let default = Filename.basename upath in
    let ualias =
      match (cur p).t with
      | NAME "as" -> advance p; word p "a name"
      | _ -> default
    in
    (* use x {B, C as D}: names of x the code writes alone, listed before the code of the file. *)
    let one p =
      let ipos = (cur p).pos in
      let orig = word p "a name" in
      if not (Lexer.is_public orig) then error p ipos (Messages.private_member orig);
      let local = match (cur p).t with NAME "as" -> advance p; word p "a name" | _ -> orig in
      if not (Lexer.is_public local) then error p ipos (Messages.import_capital orig local);
      let i = { local; orig; ipos; read = false } in
      p.imports <- (local, (ualias, upath, i)) :: p.imports;
      i
    in
    let unamed = if (cur p).t != LC then [] else (if p.code then error p start Messages.import_late; advance p; with_mode p Ignore (fun () -> comma_list p RC one)) in
    node p start (Use { upath; ualias; unamed })
  | (LB | LC) when after_close p == ASSIGN ->
    let pt = pattern p in
    let pos = (cur p).pos in
    advance p;
    skip_nl p;
    node p pos (Destructure (pt, expr p))
  | RETURN ->
    if not p.in_function then error p t.pos Messages.return_outside;
    advance p;
    let next = (cur p).t in
    let rvalue = if next == NL || next == END || next == ELSE || next == EOF then None else (p.after_if <- 1; Some (expr p)) in
    guarded p (node p t.pos (Return { rvalue; tail = false }))
  | NAME _ when next_tok p == LP && not p.toks.(p.i + 1).sp && after_call_is_def p (p.i + 1) ->
    short_def p t.pos (definition_name p)
  | NAME _ when short_method p -> short_def p t.pos (definition_name p)
  | LP when is_receiver p -> short_def p t.pos (definition_name p)
  | _ ->
    let e = expr p in
    (* The path of a write: a variable, followed by indexes and fields. *)
    let rec path (e : expr) acc =
      match e.e with
      | Var { text = "it"; _ } -> error p e.pos Messages.it_assign
      | Var n -> (n, e.pos), acc
      | Index (b, ixs, u) -> path b ({ sp = e.pos; sk = Sindex (ixs, u) } :: acc)
      | Field (b, n) -> path b ({ sp = e.pos; sk = Sfield n } :: acc)
      | _ -> error p (cur p).pos Messages.cant_assign
    in
    let assign_to pos rhs =
      let (n, at), steps = path e [] in
      bind p n.text at;
      if steps = [] then node p pos (Assign (name n.text, rhs))
      else node p pos (Set { root = name n.text; path = Array.of_list steps; value = rhs })
    in
    let update op =
      (* Point = 3, Point imported: the name written is what hides refuses, not the package it reads as. *)
      (match p.toks.(p.stmt_at).t with NAME n when List.mem_assoc n p.imports -> bind p n p.toks.(p.stmt_at).pos | _ -> ());
      ignore (path e []);
      let pos = (cur p).pos in
      advance p;
      skip_nl p;
      let rhs = expr p in
      match op with
      | None -> assign_to pos rhs
      | Some op ->
        let read = match e.e with Var n -> node p e.pos (Var (name n.text)) | _ -> e in
        assign_to pos (node p pos (Bin (op, read, rhs)))
    in
    match (cur p).t with
    | ASSIGN -> update None
    | PLUSEQ -> update (Some Add)
    | MINUSEQ -> update (Some Sub)
    | STAREQ -> update (Some Mul)
    | SLASHEQ -> update (Some Div)
    | _ -> e

(* A name the file gives a value to can't be a package it uses, nor a name it imports: text = "hi" would hide text.Upper.
   The first one tells. *)
let hides p (body : block) =
  let aliases = Array.fold_left (fun acc (e : expr) -> match e.e with Use { ualias; _ } -> ualias :: acc | _ -> acc) [] body in
  if aliases <> [] then
    match List.fold_left (fun first (text, pos) -> if List.mem text aliases || List.mem_assoc text p.imports then Some (text, pos) else first) None p.bound with
    | Some (text, pos) ->
      let m = match List.assoc_opt text p.imports with Some (_, path, i) -> Messages.import_hides text path (Pos.line i.ipos) | None -> Messages.hides_package text in
      raise (Pos.Load_error { file = p.file; pos; kind = "name"; text = m.text; hint = m.hint })
    | None -> ()

let program ?(hooks = false) ~file ~nesting toks =
  let p = { toks; file; nesting; hooks; i = 0; depth = 0; mode = Lines; next_id = 0; loop = None; in_function = false;
            in_index = 0; saw_end = false; stmt_at = 0; bound = []; first = None; its = 0; after_if = 0; guard = None;
            imports = []; code = false; top = ""; noted = []; extra = [] } in
  let body = block p (fun t -> t == EOF) in
  hides p body;
  let body = Array.append body (Array.of_list (List.rev_map (fun f -> f ()) p.extra)) in
  { fname = ""; params = [||]; ret = None; body = Lazy.from_val body; nnodes = p.next_id; fpos = Pos.make 1 1; nvars = 0;
    var_names = [||]; captures = [||]; maybe_undef = [||]; has_return = false; has_self_tail = false; kept = 0;
    cell_of = [||]; export_of = [||]; no_number = None; named = false }
