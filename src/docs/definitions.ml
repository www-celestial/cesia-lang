(* cesia.Definitions, for tools: in the plugin, as Doc is, so that a program's start never pays for its code. *)
open Types
open Docs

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
    let names = Hashtbl.create 64 and structs = Hashtbl.create 8 and notes = Hashtbl.create 8 in
    Array.iter
      (fun (tk : Lexer.token) ->
         match tk.t with
         | NAME n ->
           Hashtbl.add names (Pos.line tk.pos, n) (Pos.col tk.pos);
           if n = "annotation" then Hashtbl.replace notes tk.pos ()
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
      (* What the parser adds for annotations: their marks and their labels (Parser.noted), no definition of the source. *)
      | Fn_def (n, _) when String.starts_with ~prefix:"#" n.text -> []
      | Fn_def (n, _) ->
        (match Lexer.split_method n.text with
         | Some (sname, static, m) -> [ found (if static then "static" else "method") (Some sname) m ]
         | None ->
           let kind = if Hashtbl.mem structs e.pos then "struct" else if Hashtbl.mem notes e.pos then "annotation" else "function" in
           [ found kind None n.text ])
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
