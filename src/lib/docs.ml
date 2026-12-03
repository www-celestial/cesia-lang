open Types

(* A documented name. Its lines are those of its documentation, numbered from 1, each as the words after -- would give them;
   its parts document its fields, parameters and result; its file and line are where it is defined. *)
type entry = {
  name : string;
  signature : string;
  text : string;
  lines : (int * string) list;
  parts : (string * string) list;
  file : string;
  line : int;
}

(* A (** ... *): the line it starts on, whether code comes before it there, the line it ends on, and its lines, newest first. *)
type doc = { first : int; after_code : bool; mutable last : int; mutable body : (int * string) list }

let rtrim s =
  let n = ref (String.length s) in
  while !n > 0 && s.[!n - 1] = ' ' do decr n done;
  String.sub s 0 !n

let blank s = String.trim s = ""

let piece s = if blank s then "" else " " ^ rtrim s

(* A source read for its documentation: its number of lines, the code of each without its comments, whether a line starts
   outside any comment, and the (** ... *) in their order. A text hides what looks like a comment.
   The lines of a (** ... *) lose the indentation of its first words, and its end loses its closing stars. Most lines need no
   look at each byte: one that opens no comment outside any is all code, and one with no star inside a comment is all comment. *)
let scan src =
  let len = String.length src in
  let count = ref 1 in
  String.iter (fun c -> if c = '\n' then incr count) src;
  let codes = Array.make !count "" and outside = Array.make !count true in
  let docs = ref [] and depth = ref 0 and current = ref None and column = ref 0 in
  let add d k s =
    d.body <- (k + 1, piece s) :: d.body;
    d.last <- k + 1
  in
  (* The code of the bytes p to e, without the spaces that end it. *)
  let trimmed p e =
    let e = ref e in
    while !e > p && src.[!e - 1] = ' ' do decr e done;
    String.sub src p (!e - p)
  in
  let rec opens i e = i + 1 < e && ((src.[i] = '(' && src.[i + 1] = '*') || opens (i + 1) e) in
  let rec star i e = i < e && (src.[i] = '*' || star (i + 1) e) in
  let line k line =
    let n = String.length line and code = Buffer.create 80 in
    let at i c = i < n && line.[i] = c in
    outside.(k) <- !depth = 0;
    let from = ref 0 in
    if !current <> None then while !from < n && !from < !column && line.[!from] = ' ' do incr from done;
    let i = ref 0 and quoted = ref false in
    while !i < n do
      let c = line.[!i] in
      if !depth > 0 then begin
        if c = '(' && at (!i + 1) '*' then (incr depth; i := !i + 2)
        else if c = '*' && at (!i + 1) ')' then begin
          decr depth;
          (match !current with
           | Some d when !depth = 0 ->
             let upto = ref !i in
             while !upto > !from && line.[!upto - 1] = '*' do decr upto done;
             add d k (String.sub line !from (!upto - !from));
             docs := d :: !docs;
             current := None
           | _ -> ());
          i := !i + 2
        end
        else incr i
      end
      else if !quoted then (Buffer.add_char code c; quoted := c <> '"'; incr i)
      else if c = '"' then (Buffer.add_char code c; quoted := true; incr i)
      else if c = '(' && at (!i + 1) '*' then begin
        depth := 1;
        if at (!i + 2) '*' && not (at (!i + 3) ')' || at (!i + 3) '*') then begin
          column := if at (!i + 3) ' ' then !i + 4 else !i + 3;
          from := !column;
          current := Some { first = k + 1; after_code = String.trim (Buffer.contents code) <> ""; last = k + 1; body = [] }
        end;
        i := !i + 2
      end
      else (Buffer.add_char code c; incr i)
    done;
    (match !current with Some d -> add d k (String.sub line !from (max 0 (n - !from))) | None -> ());
    codes.(k) <- rtrim (Buffer.contents code)
  in
  let p = ref 0 in
  for k = 0 to !count - 1 do
    let e = match String.index_from_opt src !p '\n' with Some e -> e | None -> len in
    if !depth = 0 && not (opens !p e) then codes.(k) <- trimmed !p e
    else if !depth > 0 && not (star !p e) then begin
      outside.(k) <- false;
      match !current with
      | Some d ->
        let from = ref !p in
        while !from < e && !from - !p < !column && src.[!from] = ' ' do incr from done;
        add d k (String.sub src !from (e - !from))
      | None -> ()
    end
    else line k (String.sub src !p (e - !p));
    p := e + 1
  done;
  !count, codes, outside, List.rev !docs

let is_name_char c =
  (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c = '_' || c >= '\128'

let name_end line from =
  let i = ref from in
  while !i < String.length line && is_name_char line.[!i] do incr i done;
  !i

(* Where the space after the (r Rect) of a line is, when the line starts with one. *)
let receiver_end line =
  let n = String.length line in
  if n = 0 || line.[0] <> '(' then None
  else
    let self = name_end line 1 in
    if self = 1 || self >= n || line.[self] <> ' ' then None
    else
      let sname = name_end line (self + 1) in
      if sname > self + 1 && sname + 1 < n && line.[sname] = ')' && line.[sname + 1] = ' ' then Some (sname + 1) else None

(* The return type at the start of what follows the parameters, Rect, geo.Rect or Text?, which the end of the code or the =
   of a body follow, and where it ends in what follows. Else nothing. *)
let return_type_end rest =
  let n = String.length rest in
  let rec spaces i = if i < n && rest.[i] = ' ' then spaces (i + 1) else i in
  let a = spaces 0 in
  let b = name_end rest a in
  let b = if b > a && b < n && rest.[b] = '.' then name_end rest (b + 1) else b in
  let b = if b > a && b < n && rest.[b] = '?' then b + 1 else b in
  let after = String.trim (String.sub rest b (n - b)) in
  let is prefix = String.starts_with ~prefix after in
  let word = String.sub rest a (b - a) in
  if b > a && word <> "end" && (after = "" || (is "=" && not (is "==")) || is "(*") then Some (word, b) else None

(* The return type with its space, as a signature writes it, or "". *)
let return_type rest = match return_type_end rest with Some (word, _) -> " " ^ word | None -> ""

(* Where the parenthesis that closes the first one of a line is, after an object if the line has one. *)
let head_close line =
  match String.index_from_opt line (Option.value (receiver_end line) ~default:0) '(' with
  | None -> None
  | Some start ->
    let n = String.length line in
    let rec go i depth quoted =
      if i >= n then None
      else
        match line.[i] with
        | '"' -> go (i + 1) depth (not quoted)
        | _ when quoted -> go (i + 1) depth quoted
        | '(' -> go (i + 1) (depth + 1) quoted
        | ')' when depth = 1 -> Some i
        | ')' -> go (i + 1) (depth - 1) quoted
        | _ -> go (i + 1) depth quoted
    in
    go start 0 false

let after_head line i = String.sub line (i + 1) (String.length line - i - 1)

(* A line up to the parenthesis that closes its first one, and its return type, which may be followed by = and a body. *)
let signature_of line =
  match head_close line with
  | None -> line
  | Some i -> String.sub line 0 (i + 1) ^ return_type (after_head line i)

(* A defn whose head ends its line, return type and all: its body is on the lines below. *)
let is_block_head r =
  match head_close r with
  | None -> false
  | Some i -> let rest = after_head r i in String.trim rest = "" || (return_type rest <> "" && not (String.contains rest '='))

(* (r Rect) IsEmpty() = ... or Rect.Unit() = ..., and not a call of a module at the start of a line: the name is after [i]. *)
let is_short_method line i =
  let from = i + 1 in
  let upto = name_end line from in
  upto > from && upto < String.length line && line.[upto] = '('
  &&
  match head_close line with
  | None -> false
  | Some close ->
    (* What follows the head and its return type, found in the line itself: the signature puts one space before the
       return type, which the line may have none of, as a.v()m has, or several. *)
    let rest = after_head line close in
    let k = match return_type_end rest with Some (_, k) -> k | None -> 0 in
    let rest = String.trim (String.sub rest k (String.length rest - k)) in
    String.starts_with ~prefix:"=" rest && not (String.starts_with ~prefix:"==" rest)

(* Keyword = 1: a value named at the top of a file, whose name is all its signature; its = has any spaces around it, or
   none, as the parser reads it, and == is no value. *)
let constant_end line =
  let i = name_end line 0 and n = String.length line in
  let j = ref i in
  while !j < n && (line.[!j] = ' ' || line.[!j] = '\t') do incr j done;
  if i > 0 && !j < n && line.[!j] = '=' && not (!j + 1 < n && line.[!j + 1] = '=') then Some i else None

let is_definition line =
  String.starts_with ~prefix:"defn " line
  || String.starts_with ~prefix:"struct " line
  || String.starts_with ~prefix:"interface " line
  ||
  match receiver_end line with
  | Some i -> is_short_method line i
  | None ->
    let i = name_end line 0 in
    (i > 0 && i < String.length line && (line.[i] = '(' || (line.[i] = '.' && is_short_method line i)))
    || constant_end line <> None

let drop_prefix prefix s =
  if String.starts_with ~prefix s then Some (String.sub s (String.length prefix) (String.length s - String.length prefix))
  else None

(* The name in a signature: a module's name comes with its dot, and a method's with its struct, static or not. A keyword
   that is no word, ?, is its own name. *)
let name_of signature =
  match receiver_end signature with
  | Some i ->
    let sname = String.index signature ' ' + 1 in
    String.sub signature sname (i - 1 - sname) ^ "." ^ String.sub signature (i + 1) (name_end signature (i + 1) - i - 1)
  | None ->
    let i = name_end signature 0 in
    if i = 0 then signature
    else if i < String.length signature && signature.[i] = '.' then String.sub signature 0 (name_end signature (i + 1))
    else String.sub signature 0 i

let text_of_block block =
  let unindent t = if String.starts_with ~prefix:" " t then String.sub t 1 (String.length t - 1) else t in
  String.trim (String.concat "\n" (List.rev_map unindent block))

(* What follows struct: Car { Mass, Speed = 0.0 }, also for the block form, whose fields are the lines up to end. The same
   for the methods of an interface. *)
let struct_signature r following =
  let rec fields = function
    | l :: rest -> (match String.trim l with "end" -> [] | "" -> fields rest | f -> f :: fields rest)
    | [] -> []
  in
  let r = String.trim r in
  if String.contains r '{' then r else Printf.sprintf "%s { %s }" r (String.concat ", " (fields following))

(* How many parentheses a line of code leaves open, outside its texts. *)
let opened code =
  let n = ref 0 and quoted = ref false in
  String.iter (fun c -> if c = '"' then quoted := not !quoted else if not !quoted then (if c = '(' then incr n else if c = ')' then decr n)) code;
  !n

(* The lines k to h of a definition's head joined, as if written on one, the first given without its defn, whose space the
   joining would drop before a ), as in defn )(: Scaled(r Rect, by Number) Rect for defn Scaled(r Rect, by Number) Rect. *)
let joined first codes k h =
  if h = k then first
  else begin
    let s = String.concat " " (List.map String.trim (first :: Array.to_list (Array.sub codes (k + 1) (h - k)))) in
    let b = Buffer.create (String.length s) and quoted = ref false in
    let last () = if Buffer.length b = 0 then '(' else Buffer.nth b (Buffer.length b - 1) in
    String.iter
      (fun c ->
         if c = '"' then quoted := not !quoted;
         if !quoted || c = '"' then Buffer.add_char b c
         else if c = ' ' && (last () = '(' || last () = ' ') then ()
         else if c = ')' then begin
           while last () = ' ' || last () = ',' do Buffer.truncate b (Buffer.length b - 1) done;
           Buffer.add_char b c
         end
         else Buffer.add_char b c)
      s;
    Buffer.contents b
  end

let entries_of ?(file = "") (count, codes, outside, docs) =
  (* The first (** *) that starts on each line, and the first one alone on its lines that ends on each. *)
  let starts = Array.make (count + 1) None and ends = Array.make (count + 1) None in
  List.iter
    (fun d ->
       if starts.(d.first - 1) = None then starts.(d.first - 1) <- Some d;
       if (not d.after_code) && ends.(d.last) = None then ends.(d.last) <- Some d)
    docs;
  let starting k = starts.(k) in
  let numbered d = List.rev d.body in
  let out = ref [] in
  let add ?(parts = []) k signature numbered =
    let text = text_of_block (List.rev_map snd numbered) in
    out := { name = name_of signature; signature; text; lines = numbered; parts; file; line = k + 1 } :: !out
  in
  (* A one-line definition: the (** *) at the end of its line, else the one just above it. *)
  let one_line k =
    match starting k with
    | Some d when d.after_code -> numbered d
    | _ ->
      (match ends.(k) with
       | Some d -> numbered d
       | None -> [])
  in
  (* A block: the (** *) first in its body, after its head ends on line h. *)
  let inside h =
    let rec go j =
      if j >= count then []
      else match starting j with
        | Some d when not d.after_code -> numbered d
        | _ when blank codes.(j) -> go (j + 1)
        | _ -> []
    in
    go (h + 1)
  in
  (* The (** *) at the end of these lines, each under the name its line starts with. *)
  let parts_of name_on from upto =
    List.filter_map
      (fun j -> match starting j with Some d when d.after_code -> Some (name_on j, text_of_block (List.map snd d.body)) | _ -> None)
      (List.init (max 0 (upto - from + 1)) (fun i -> from + i))
  in
  let first_name s = let s = String.trim s in String.sub s 0 (name_end s 0) in
  let rec go k =
    if k < count then
      let code = codes.(k) in
      if not (outside.(k) && is_definition code) then go (k + 1)
      else
        (match drop_prefix "defn " code, drop_prefix "struct " code, drop_prefix "interface " code with
         | Some first, _, _ ->
           let rec head j open_ = let o = open_ + opened codes.(j) in if o <= 0 || j + 1 >= count then j else head (j + 1) o in
           let h = head k 0 in
           let r = joined first codes k h in
           let signature = signature_of r in
           if is_block_head r then begin
             let name_on j = if String.starts_with ~prefix:")" (String.trim codes.(j)) || j = k then "result" else first_name codes.(j) in
             add ~parts:(parts_of name_on k h) k signature (inside h)
           end
           else add k signature (one_line k);
           go (k + 1)
         | _, Some r, _ | _, _, Some r ->
           if String.contains r '{' then begin
             add k (struct_signature r []) (one_line k);
             go (k + 1)
           end
           else begin
             let rec close j = if j >= count || String.trim codes.(j) = "end" then j else close (j + 1) in
             let e = close (k + 1) in
             add ~parts:(parts_of (fun j -> first_name codes.(j)) (k + 1) (e - 1))
               k (struct_signature r (Array.to_list (Array.sub codes (k + 1) (e - k - 1)))) (inside k);
             go (e + 1)
           end
         | None, None, None ->
           let signature = match constant_end code with Some i -> String.sub code 0 i | None -> signature_of code in
           add k signature (one_line k);
           go (k + 1))
  in
  (* A file of natives has no code but its uses: each of its (** *) starts with the signature of the native it documents, or
     with the one word it documents, as keywords.ce does. *)
  if Array.for_all (fun c -> blank c || String.starts_with ~prefix:"use " c) codes then
    List.iter
      (fun d ->
         match numbered d with
         | (_, s) :: rest
           when (let s = String.trim s in
                 let i = name_end s 0 in
                 s <> "" && ((not (String.contains s ' ')) || (i > 0 && (s.[i] = '(' || s.[i] = '.')))) ->
           add (d.first - 1) (String.trim s) rest
         | _ -> ())
      docs;
  go 0;
  List.rev !out

let entries ?file src = entries_of ?file (scan src)

(* The first (** *) of a file, before any code, says what the module is for. *)
let module_doc (_, codes, _, docs) =
  match docs with
  | d :: _ when (not d.after_code) && Array.for_all blank (Array.sub codes 0 (d.first - 1)) -> Some d
  | _ -> None

let module_text src = match module_doc (scan src) with Some d -> text_of_block (List.map snd d.body) | None -> ""

(* The lines of the documentation that are examples: indented, and run by cesia test. Those of the top of the file come
   first, unless the name defined under it owns them. *)
let examples src =
  let example (_, t) = String.starts_with ~prefix:"  " t in
  let scanned = scan src in
  let es = entries_of scanned in
  let head =
    match module_doc scanned with
    | Some d when not (List.exists (fun e -> List.mem_assoc d.first e.lines) es) -> List.filter example (List.rev d.body)
    | _ -> []
  in
  head @ List.concat_map (fun e -> List.filter example e.lines) es

let language = [ "natives"; "keywords" ]

let definition_keys = Trie.names [| "Name"; "Owner"; "Kind"; "Line"; "Column"; "Signature"; "Text" |]

(* cesia.Definitions(source): what a source defines at its top, as the parser reads it, each with the signature and the text
   of its documentation. A name's column is that of its token, so an editor goes to the very word. *)
let definitions ctx (a : t array) =
  let w = ctx.w in
  let src = Native.text_arg ctx "cesia.Definitions" a.(0) in
  match
    let toks = Lexer.tokens ~file:"" ~nesting:w.limits.nesting src in
    toks, Parser.program ~file:"" ~nesting:w.limits.nesting toks
  with
  | exception Pos.Load_error { pos; text; _ } ->
    Value.err w (Trie.record (Trie.names [| "Line"; "Message" |]) [| Int (Pos.line pos); Text text |])
  | toks, fn ->
    let names = Hashtbl.create 64 and structs = Hashtbl.create 8 in
    Array.iter
      (fun (tk : Lexer.token) ->
         match tk.t with
         | NAME n -> Hashtbl.add names (Pos.line tk.pos, n) (Pos.col tk.pos)
         | STRUCT -> Hashtbl.replace structs tk.pos ()
         | _ -> ())
      toks;
    let es = entries src in
    let item (e : Ast.expr) =
      let found ?signature ?(at = e.pos) kind owner name =
        let line = Pos.line at in
        let key = match owner with Some o -> o ^ "." ^ name | None -> name in
        let doc = List.find_opt (fun d -> String.equal d.name key && d.line = line) es in
        (* The first token of the name on the line where the definition starts: Area in (r Rect) Area. *)
        let column = List.fold_left min max_int (Hashtbl.find_all names (line, name)) in
        let signature = match signature, doc with Some s, _ -> s | None, Some d -> d.signature | None, None -> "" in
        Trie.record definition_keys
          [| Text name; (match owner with Some o -> Text o | None -> Missing); Text kind; Int line;
             Int (if column = max_int then Pos.col at else column); Text signature;
             Text (match doc with Some d -> d.text | None -> "") |]
      in
      match e.e with
      | Fn_def (n, _) ->
        (match Lexer.split_method n.text with
         | Some (sname, static, m) -> [ found (if static then "static" else "method") (Some sname) m ]
         | None -> [ found (if Hashtbl.mem structs e.pos then "struct" else "function") None n.text ])
      | Assign (n, _) -> [ found "value" None n.text ]
      (* [q, r] = num.Qr(m) gives q and r. *)
      | Destructure (pt, _) ->
        let rec names acc = function
          | Ast.Pname n -> found "value" None n.text :: acc
          | Pwild | Plit _ -> acc
          | Parray ps | Pcons { cargs = ps; _ } -> Array.fold_left names acc ps
          | Pstruct fs -> Array.fold_left (fun acc (_, q) -> names acc q) acc fs
        in
        List.rev (names [] pt)
      | Interface i -> [ found "interface" None i.iname ]
      (* A use: the name the code gives the package, its path as its signature; each import, its package's path and name. *)
      | Use { upath; ualias; unamed } ->
        found ~signature:upath "use" None ualias :: List.map (fun i -> found ~signature:(upath ^ "." ^ i.Ast.orig) ~at:i.ipos "import" None i.local) unamed
      | _ -> []
    in
    Value.ok w (Arrays.list (Array.of_list (List.concat_map item (Array.to_list (Lazy.force fn.body)))))
