open Types
open Docs

let public = Lexer.is_public

(* A method is public if its struct and its name are. *)
let public_name name =
  match Lexer.split_method name with
  | Some (sname, _, m) -> public sname && public m
  | None -> public name

(* The signature, the text, then the parts: two spaces, the name padded to the longest one, two spaces and its words. *)
let shown e =
  let width = List.fold_left (fun w (n, _) -> max w (String.length n)) 0 e.parts in
  let parts = String.concat "\n" (List.map (fun (n, t) -> Printf.sprintf "  %-*s  %s" width n t) e.parts) in
  String.concat "\n\n" (List.filter (( <> ) "") [ e.signature; e.text; parts ])

(* Like [use], which reads the sources of CESIA_STD when it is set. *)
let std name =
  match Sys.getenv_opt "CESIA_STD" with
  | Some dir ->
    let path = Filename.concat dir (name ^ Package.suffix) in
    if Sys.file_exists path then Some (In_channel.with_open_bin path In_channel.input_all) else None
  | None -> Embedded.file name

(* An editor asks often, so a file of std/ is read once. *)
let read = Hashtbl.create 32

let std_entries name =
  match Hashtbl.find_opt read name with
  | Some es -> es
  | None ->
    let file = "std/" ^ name ^ Package.suffix in
    let es = entries ~file (Option.value (std name) ~default:"") in
    Hashtbl.add read name es;
    es

let natives_entries () = std_entries "natives"

(* The project whose documentation is asked for. A tool runs outside any, so that it never uses a project's copies, and
   documents the one it runs in. *)
let root w = if String.contains w.root '\000' then Package.root_of "." else w.root

(* A file of the project, from its root. *)
let from_root w path =
  let prefix = root w ^ Filename.dir_sep in
  Option.value (drop_prefix prefix path) ~default:path

(* The folder of a module of the project: a path as in a use, or the last part of a folder in use. No name leads out of the
   root: reading it takes no permission. *)
let folder_of w m =
  let path = Package.folder (root w) m in
  if m = "" then None
  else if Package.is_dir path then (if Runtime.inside (root w) path then Some path else None)
  else
    Hashtbl.fold
      (fun key _ found ->
         if found = None && Package.is_dir key && String.equal (Filename.basename key) m then Some key else found)
      w.loaded None

let read_all w paths = List.map (fun path -> from_root w path, In_channel.with_open_bin path In_channel.input_all) paths

let package_sources w m = match folder_of w m with Some dir -> read_all w (Package.files dir) | None -> []

(* std/num is the library num: its name in the code, and in std/ of Cesia. *)
let bare m = Option.value (drop_prefix "std/" m) ~default:m

(* The sources of a module that aren't Cesia's own, as use finds them: a folder of the project, or the copy of a library in
   std/. A name of the code, num, is the library when no folder of the project has it. *)
let own_sources w m =
  let copy name =
    match Package.files (Filename.concat (Filename.concat (root w) "std") name) with [] -> None | files -> Some (read_all w files)
  in
  match drop_prefix "std/" m with
  | Some name -> copy name
  | None -> (match package_sources w m with [] -> copy m | srcs -> Some srcs)

(* A package is one module, whichever file holds a name. *)
let module_entries w m =
  match own_sources w m with
  | Some srcs -> List.concat_map (fun (file, src) -> entries ~file src) srcs
  | None -> std_entries (bare m)

(* The source whose top comment says what a module is for. *)
let module_source w m =
  match own_sources w m with
  | Some ((_, src) :: _) -> Some src
  | _ -> std (bare m)

let find name es = List.find_opt (fun e -> String.equal e.name name) es

(* What a module is for: the top of its source, or for a module of the binary the block of std/natives.ce named after it. *)
let module_about w m =
  match module_source w m with
  | Some src -> module_text src
  | None -> (match find (bare m) (natives_entries ()) with Some e -> e.text | None -> "")

let short_name n = match String.rindex_opt n '.' with Some i -> String.sub n (i + 1) (String.length n - i - 1) | None -> n

(* Without its module: num.Solve, date.Date.Year, date.Date.Parse. *)
let without_module name =
  match String.index_opt name '.' with
  | Some i -> String.sub name 0 i, String.sub name (i + 1) (String.length name - i - 1)
  | None -> "", name

(* The module that a name in the code leads to, as DocNames lists it: shapes is src/shapes, num is std/num. *)
let module_name w m =
  match folder_of w m with
  | Some dir when package_sources w m <> [] -> from_root w dir
  | _ -> "std/" ^ m

(* The byte where column col of a line starts: the lexer counts characters. *)
let byte_of_col s col =
  let n = String.length s in
  let rec go i c =
    if i >= n then n else if Char.code s.[i] land 0xC0 = 0x80 then go (i + 1) c else if c = col then i else go (i + 1) (c + 1)
  in
  go 0 1

(* A line of code as a reader writes it, outside its package: Map(it * 2, xs) gives list.Map(it * 2, xs). A name of own takes
   the alias where it stands alone: not after a dot, nor as a key or a name being set. Inside a text too: "$(Temp())/a"
   gives "$(test.Temp())/a", and "$Name" gives "$(test.Name)", since "$test.Name" would put ".Name" in the text. *)
let as_written alias own line =
  match Lexer.tokens ~file:"" ~nesting:Runtime.default_limits.nesting line with
  | exception _ -> line
  | toks ->
    (* What to insert, at bytes of the line. *)
    let inserts = ref [] in
    let rec code (toks : Lexer.token array) =
      let last = Array.length toks - 1 in
      let alone i =
        (i = 0 || match toks.(i - 1).t with DOT -> false | _ -> true)
        && (i = last || match toks.(i + 1).t with COLON | ASSIGN -> false | _ -> true)
      in
      Array.iteri
        (fun i (tk : Lexer.token) ->
           match tk.t with
           | NAME n when List.mem n own && alone i -> inserts := (byte_of_col line (Pos.col tk.pos), alias ^ ".") :: !inserts
           | TEXT parts -> List.iter (function Lexer.Code c -> in_text c | Plain _ -> ()) parts
           | _ -> ())
        toks
    and in_text (toks : Lexer.token array) =
      match toks with
      | [| { t = NAME n; pos; _ }; _; _ |] when (let k = byte_of_col line (Pos.col pos) in k > 0 && line.[k - 1] = '$') ->
        if List.mem n own then begin
          let k = byte_of_col line (Pos.col pos) in
          inserts := (k + String.length n, ")") :: (k, "(" ^ alias ^ ".") :: !inserts
        end
      | _ -> code toks
    in
    code toks;
    (* From the last, so that the bytes before stay right. *)
    List.fold_left
      (fun s (k, text) -> String.concat "" [ String.sub s 0 k; text; String.sub s k (String.length s - k) ])
      line
      (List.sort (fun (a, _) (b, _) -> compare b a) !inserts)

(* An entry of a module as the code outside it calls it, list.Map(f, xs), as a native shows: its signature and examples. *)
let outside w m es e =
  let alias = Filename.basename m in
  let own =
    List.filter_map (fun x -> if public x.name && not (String.contains x.name '.') then Some x.name else None) es
    @ List.map fst (Option.value (List.assoc_opt m w.native_modules) ~default:[])
  in
  (* The lexer refuses the -->, so the code and what it gives are read apart. *)
  let rec arrow t i = if i + 3 > String.length t then None else if String.sub t i 3 = "-->" then Some i else arrow t (i + 1) in
  let example t =
    match arrow t 0 with
    | Some k ->
      let gives = String.sub t (k + 3) (String.length t - k - 3) in
      String.concat "" [ as_written alias own (String.sub t 0 k); "-->"; as_written alias own gives ]
    | None -> as_written alias own t
  in
  let line ((n, t) as l) = if String.starts_with ~prefix:"  " t then n, example t else l in
  let lines = List.map line e.lines in
  { e with signature = as_written alias [ e.name ] e.signature; text = text_of_block (List.rev_map snd lines); lines }

(* The documentation of a name or a keyword, its module as DocNames lists it (none for a keyword), and whether it is built
   into the binary: a keyword, or a native of src/std/natives.ce, in OCaml. *)
let found_entry w name =
  let native = lazy (find name (natives_entries ())) in
  let m, short = without_module name in
  match if List.exists (String.equal name) Lexer.words then find name (std_entries "keywords") else None with
  | Some e -> Some (e, lazy "", true)
  | None ->
    let entry, short, md, builtin =
      if m = "" then None, name, lazy "", false
      else
        let es = module_entries w m in
        match find short es with
        | Some e -> Some (outside w m es e), short, lazy (module_name w m), false
        | None ->
          (* A folder of the project can take the name of a library, as test/ takes test: what that library defines in
             Cesia, test.ForAll, is still its own, as DocNames lists it, and so are its natives. *)
          let library = if String.contains m '/' then [] else module_entries w ("std/" ^ m) in
          match find short library with
          | Some e -> Some (outside w m library e), short, lazy ("std/" ^ m), false
          | None -> Lazy.force native, short, lazy ("std/" ^ m), true
    in
    if public_name short then Option.map (fun e -> e, md, builtin) entry else None

let found w name = Option.map (fun (e, _, builtin) -> shown e, builtin) (found_entry w name)

let lookup w name = Option.map fst (found w name)

(* An instance method of the running program has no value to ask about: only its name leads to it. Two packages can each have
   a Rect.Area, so the file that asks comes first. *)
let program_method (ctx : ctx) name =
  let w = ctx.w in
  let wanted = Lexer.split_method name <> None && public_name name in
  let in_file f = if wanted then find name (entries (snd (Package.held f))) else None in
  let asking =
    if ctx.site >= 0 && ctx.site < Vec.length w.sites then
      Seq.return (Vec.get w.files (Vec.get w.sites ctx.site).sfile)
    else Seq.empty
  in
  Option.map shown (Seq.find_map in_file (Seq.append asking (List.to_seq (Vec.to_list w.files))))

(* The packages of the project: the folders of its source folders that hold code. *)
let project_modules w =
  let r = root w in
  let packages dir =
    let path = Filename.concat r dir in
    let names = if Package.is_dir path then List.sort String.compare (Array.to_list (Sys.readdir path)) else [] in
    List.filter_map (fun name -> if Package.files (Filename.concat path name) <> [] then Some (dir ^ "/" ^ name) else None) names
  in
  if Sys.file_exists (Filename.concat r Package.project_file) then List.concat_map packages (Package.sources r) else []

(* The packages taken from other projects: each folder under deps/ that holds code, by its path, as a use writes it. *)
let deps_modules w =
  let r = root w in
  let rec walk dir =
    let path = Filename.concat r dir in
    if not (Package.is_dir path) then []
    else
      let names = List.sort String.compare (Array.to_list (Sys.readdir path)) in
      let inner = List.filter (fun n -> n <> "" && n.[0] <> '.' && Package.is_dir (Filename.concat path n)) names in
      (if Package.files path <> [] then [ dir ] else []) @ List.concat_map (fun n -> walk (dir ^ "/" ^ n)) inner
  in
  if Sys.file_exists (Filename.concat r Package.project_file) then walk "deps" else []

(* The modules of Cesia itself: its libraries and the modules of the binary. *)
let own_modules w =
  List.map (fun m -> "std/" ^ m)
    (List.filter_map (fun m -> if List.mem m language then None else Some m) Embedded.names @ List.map fst w.native_modules)

let modules w = List.sort_uniq String.compare (own_modules w @ project_modules w @ deps_modules w)

let is_module w m = List.mem m (own_modules w) || package_sources w m <> [] || own_sources w m <> None

(* What a name of a module starts with: the name of the code, num.Solve or shapes.Unit, when it leads back to the module; else
   its path, tests/mods/geo.Rect. *)
let qualifier w m =
  match drop_prefix "std/" m with
  | Some name -> name
  | None ->
    let alias = Filename.basename m in
    if folder_of w alias <> None && folder_of w alias = folder_of w m then alias else m

let names w m =
  let alias = qualifier w m in
  let native_names =
    List.map (fun (n, _) -> alias ^ "." ^ n) (Option.value (List.assoc_opt (bare m) w.native_modules) ~default:[])
    @ List.filter_map (fun e -> Option.map (fun _ -> e.name) (drop_prefix (alias ^ ".") e.name)) (natives_entries ())
  in
  let written = List.filter_map (fun e -> if public_name e.name then Some (alias ^ "." ^ e.name) else None) (module_entries w m) in
  List.sort_uniq String.compare (List.filter (fun n -> public (short_name n)) native_names @ written)

(* What a function value was defined as. A native knows only its short name. *)
let of_function w v =
  match v with
  | Fun { proto; _ } ->
    let _, src = Package.held (Vec.get w.files proto.file) in
    (* The name the code gives the package that a use loaded, list or shapes; the program's own functions have none. *)
    let host = w.modules.(proto.pm).host in
    let alias =
      Hashtbl.fold
        (fun key k found -> if found = None && k = host then Some (Filename.remove_extension (Filename.basename key)) else found)
        w.loaded None
    in
    let as_called e = match alias with Some m -> outside w m (module_entries w m) e | None -> e in
    if public proto.pname then Option.map (fun e -> shown (as_called e)) (find proto.pname (entries src)) else None
  | Native n ->
    (* The package whose natives hold this very value: list.Take, not sqlite3.Take. *)
    let owner = List.find_map (fun (m, ns) -> if List.exists (fun (_, x) -> x == v) ns then Some m else None) w.native_modules in
    Option.bind owner (fun m -> lookup w (m ^ "." ^ n.nname))
  | _ -> None

let doc ctx (a : t array) =
  let found =
    match a.(0) with
    | Text name ->
      (match lookup ctx.w name with
       | Some text -> Some text
       | None when is_module ctx.w name -> Some (module_about ctx.w name)
       | None -> program_method ctx name)
    | v -> of_function ctx.w v
  in
  match found with Some text -> Text text | None -> Missing

let doc_names ctx (a : t array) =
  let found =
    match a with
    | [||] -> modules ctx.w
    | _ ->
      let m = Native.text_arg ctx "DocNames" a.(0) in
      if is_module ctx.w m then names ctx.w m else []
  in
  Arrays.list (Array.of_list (List.map (fun s -> Text s) found))

let entry_keys = Trie.names [| "Name"; "Module"; "Signature"; "Text"; "Parts"; "Examples"; "Builtin"; "File"; "Line" |]
let part_keys = Trie.names [| "Name"; "Text" |]

(* cesia.DocEntry: what the site shows of a name or a keyword, its examples apart from its text. *)
let doc_entry ctx (a : t array) =
  let name = Native.text_arg ctx "cesia.DocEntry" a.(0) in
  match found_entry ctx.w name with
  | None -> Missing
  | Some (e, m, builtin) ->
    let example (_, t) = String.starts_with ~prefix:"  " t in
    let list f l = Arrays.list (Array.of_list (List.map f l)) in
    let text = text_of_block (List.rev_map snd (List.filter (fun l -> not (example l)) e.lines)) in
    let examples = list (fun (_, t) -> Text (String.trim t)) (List.filter example e.lines) in
    let parts = list (fun (n, t) -> Trie.record part_keys [| Text n; Text t |]) e.parts in
    Trie.record entry_keys
      [| Text name; Text (Lazy.force m); Text e.signature; Text text; parts; examples; Value.of_bool builtin; Text e.file; Int e.line |]

let first_line text = match String.index_opt text '\n' with Some i -> String.sub text 0 i | None -> text

(* The sentence after the signature of a name. *)
let summary w name =
  match lookup w name with
  | None -> ""
  | Some text ->
    (match String.index_opt text '\n' with
     | Some i -> first_line (String.trim (String.sub text i (String.length text - i)))
     | None -> "")

let command ~home w args =
  w.root <- Package.root_of ".";
  let table rows =
    let width = List.fold_left (fun n (a, _) -> max n (String.length a)) 0 rows in
    List.iter (fun (a, b) -> print_endline (String.trim (Printf.sprintf "%-*s  %s" width a b))) rows
  in
  match args with
  | [] ->
    table (List.map (fun m -> m, first_line (module_about w m)) (modules w));
    0
  | [ name ] when is_module w name ->
    let head = module_about w name in
    if head <> "" then print_endline (head ^ "\n");
    table (List.map (fun n -> n, summary w n) (names w name));
    0
  | [ name ] ->
    (match found w name with
     | Some (text, builtin) ->
       print_endline text;
       (* Its code is in the binary: no source of Cesia to read. *)
       if builtin then print_endline "\nBuilt into Cesia.";
       0
     | None ->
       prerr_endline (match home name with Some p -> Messages.doc_moved name p | None -> Messages.doc_missing name);
       1)
  | _ ->
    prerr_endline Messages.usage;
    2
