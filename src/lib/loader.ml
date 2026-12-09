open Types

(* A text that [Value] builds reserves its memory as [Runtime] does. *)
let () = Value.reserve := Runtime.reserve

let loaded = ref 0

(* The length of a source, of a file of std/ from the binary's table: reading it would map the binary's pages around it
   into the process. Such a file is held without its text (Package.held). *)
let register_file w path src =
  let fixed = Embedded.length src in
  loaded := !loaded + (match fixed with Some n -> n | None -> String.length src);
  if !loaded > 32768 then Runtime.grow_young ();
  Vec.push w.files (path, if fixed = None then src else "")

(* What the program printed, then OCaml's own standard output. *)
let flush_all w = Runtime.flush_out w; flush stdout

let source_of w path =
  let found = ref None in
  Vec.iter (fun ((p, _) as f) -> if String.equal p path then found := Some (snd (Package.held f))) w.files;
  !found

(* Line [n], without line ending or BOM. *)
let line_text src n =
  let src = if String.starts_with ~prefix:"\xef\xbb\xbf" src then String.sub src 3 (String.length src - 3) else src in
  match List.nth_opt (String.split_on_char '\n' src) (n - 1) with
  | None -> None
  | Some l ->
    let k = String.length l in
    Some (if k > 0 && l.[k - 1] = '\r' then String.sub l 0 (k - 1) else l)

(* The ^ line copies the tabs, to stay aligned. *)
let caret_prefix line col =
  let b = Buffer.create col in
  let seen = ref 1 in
  String.iter
    (fun c ->
       if !seen < col && Char.code c land 0xC0 <> 0x80 then begin
         Buffer.add_char b (if c = '\t' then '\t' else ' ');
         incr seen
       end)
    line;
  while !seen < col do
    Buffer.add_char b ' ';
    incr seen
  done;
  Buffer.contents b

let format_error ~source ~path ~pos ~text ~hint ~trace =
  let b = Buffer.create 256 in
  let line = Pos.line pos and col = Pos.col pos in
  Buffer.add_string b (Messages.at ~file:path ~line ~col text ^ "\n");
  (match source with
   | Some src when String.is_valid_utf_8 src ->
     (match line_text src line with
      | Some l ->
        let num = string_of_int line in
        Buffer.add_string b (Printf.sprintf "  %s | %s\n" num l);
        Buffer.add_string b (Printf.sprintf "  %s | %s^\n" (String.make (String.length num) ' ') (caret_prefix l col))
      | None -> ())
   | _ -> ());
  (match hint with Some h -> Buffer.add_string b ("  " ^ h ^ "\n") | None -> ());
  List.iter (fun t -> Buffer.add_string b ("  " ^ t ^ "\n")) trace;
  Buffer.contents b

let add_module w md =
  w.modules <- Array.append w.modules [| md |];
  Array.length w.modules - 1

let in_module w m name =
  let md = w.modules.(m) in
  match List.find_map (fun (n, k) -> if String.equal n name then Some k else None) md.mnames with
  | Some k -> Some (Ast.Cell { m; k; stable = md.stable.(k) })
  | None -> None

let in_package w m name = Array.find_map (fun k -> in_module w k name) w.modules.(m).package

(* No name is global: a file sees its package and its uses. Only the parser writes a # name, as the #dict of a dictionary
   literal, which module 0 holds. *)
let lookup w name = if name <> "" && name.[0] = '#' then in_module w 0 name else None

(* What the natives of a package and [lookup] give: the names a file of a package of std/ sees beyond its own files, small
   ones too. *)
let with_natives w natives name =
  match Array.find_map (fun k -> if w.modules.(k).path = "" then in_module w k name else None) natives with
  | Some b -> Some b
  | None -> lookup w name

(* OCaml's stack is no part of the heap that the limit of memory counts: a recursion let deep by --limit depth took a
   stack past the limit before the heap reached it. Under a limit, the stack takes a quarter of it at most, or 8 MB, four
   times what the 10,000 calls of the default depth take, and running out of it is then reaching the limit of memory. *)
let stack_sized = ref false

let size_stack (w : world) =
  let g = Gc.get () and most = max (1 lsl 20) (w.limits.memory_words / 4) in
  if w.limits.memory_words <> max_int && most < g.stack_limit then begin
    Gc.set { g with stack_limit = most };
    stack_sized := true
  end

let stack_limit () = if !stack_sized then "memory" else "depth"

let message_of_error = function
  | Pos.Load_error { text; _ } -> Some text
  | Value.Kerr { text; _ } -> Some text
  | Value.Limit { what; _ } -> Some (Messages.limit what).text
  | Stack_overflow -> Some (Messages.limit (stack_limit ())).text
  | Out_of_memory -> Some (Messages.limit "memory").text
  | e -> Option.map (fun why -> (Messages.stray why).text) (!Runtime.stray e)

(* An error leaves the frame base and the site where it was raised, deep in the calls: the native that goes on after it
   puts them back, as a return would. *)
let call_caught (ctx : ctx) f args =
  let b = ctx.b and site = ctx.site in
  match Compile.call_back ctx f args with
  | v -> Ok v
  | exception e when message_of_error e <> None || (match e with Value.Quit _ -> true | _ -> false) ->
    ctx.b <- b;
    ctx.site <- site;
    Error e

let std_source name =
  match Sys.getenv_opt "CESIA_STD" with
  | Some dir ->
    let path = Filename.concat dir (name ^ Package.suffix) in
    if Sys.file_exists path then Some (path, In_channel.with_open_bin path In_channel.input_all) else None
  | None ->
    Option.map (fun src -> "std/" ^ name ^ Package.suffix, src) (Embedded.file name)

let use_error ~file ~pos ~kind (m : Messages.t) =
  raise (Pos.Load_error { file; pos; kind; text = m.text; hint = m.hint })

let read_module ~from ~pos upath path =
  try In_channel.with_open_bin path In_channel.input_all
  with Sys_error _ -> use_error ~file:from ~pos ~kind:"name" (Messages.use_unreadable upath)

(* A library of Cesia: a module of std/ that isn't the language itself. *)
let own_library name = if List.mem name Docs.language then None else std_source name

(* What comes with Cesia is used through std/: std/sys, a module of the binary, or std/csv, a library. Gives its name. *)
let standard upath =
  match String.split_on_char '/' upath with
  | [ "std"; name ] when name <> "" -> Some name
  | _ -> None

let libraries () = List.filter_map (fun name -> Option.map (fun (_, src) -> name, src) (own_library name)) Embedded.names

(* A file of std/ or deps/ loads only as installed: its fingerprint in cesia.lock, on a text read anyway. *)
let check_installed w ~from ~pos path src =
  Option.iter (use_error ~file:from ~pos ~kind:"name") (Package.unchanged w.root path src)

let reader w ~from ~pos upath files () =
  List.map
    (fun path ->
       let src = read_module ~from ~pos upath path in
       check_installed w ~from ~pos path src;
       Package.shown path, src)
    files

(* What a use names, without loading it: a library, the project's copy in std/ or else Cesia's own, or a folder of the project.
   Gives its key in [w.loaded], how to read its files, and whether it is a library. *)
let locate w ~from ~pos upath =
  let missing dir =
    use_error ~file:from ~pos ~kind:"name" (if Package.is_dir dir then Messages.use_empty upath else Messages.use_missing upath)
  in
  (* A wrong cesia.toml stops the first use, before any library runs. *)
  ignore (Package.sources w.root);
  (* The forms of before 0.3: pkg/csv, csv, sys. *)
  let old = if String.starts_with ~prefix:"pkg/" upath then String.sub upath 4 (String.length upath - 4) else upath in
  if (not (String.contains old '/')) && (own_library old <> None || List.mem_assoc old w.native_modules)
     && Package.files (Filename.concat w.root upath) = [] then
    use_error ~file:from ~pos ~kind:"name" (Messages.use_std old);
  match standard upath with
  | Some name ->
    let dir = Filename.concat (Filename.concat w.root "std") name in
    (match Package.files dir with
     | _ :: _ as files -> dir, reader w ~from ~pos upath files, true
     | [] ->
       match own_library name with
       | Some ((path, _) as source) -> path, (fun () -> [ source ]), true
       | None -> missing dir)
  | None ->
    let root, path =
      match Package.dep upath with
      | Some (project, package) ->
        let root = Filename.concat w.root project in
        if not (Sys.file_exists (Filename.concat root Package.project_file)) then
          use_error ~file:from ~pos ~kind:"name" (Messages.not_installed project);
        root, package
      | None when String.starts_with ~prefix:"deps/" upath -> use_error ~file:from ~pos ~kind:"name" (Messages.use_dep upath)
      | None ->
        (* The code of a project in deps/ reads its own project, from its root and its source folders. *)
        (match Package.installed w.root from with
         | Some folder when String.starts_with ~prefix:"deps/" folder -> Filename.concat w.root folder, upath
         | _ -> w.root, upath)
    in
    (* A use is the path of a folder from the root: src/shapes. *)
    let dir = Filename.concat root path in
    let files = Package.files dir in
    if files = [] then begin
      let found = Package.folder root path in
      if (not (String.contains path '/')) && Package.files found <> [] then
        use_error ~file:from ~pos ~kind:"name" (Messages.use_path path (Package.shown found));
      missing dir
    end;
    dir, reader w ~from ~pos upath files, false

let native_module w name natives =
  let key = "native:" ^ name in
  match Hashtbl.find_opt w.loaded key with
  | Some m -> m
  | None ->
    let cells = Array.of_list (List.map snd natives) in
    let mnames = List.mapi (fun i (n, _) -> n, i) natives in
    let stable = Array.make (Array.length cells) true in
    let host = Array.length w.modules in
    let m = add_module w { mname = name; path = ""; cells; mnames; stable; host; package = [| host |]; uses = [] } in
    Hashtbl.replace w.loaded key m;
    m

(* The stubs of the natives of the package of a folder, which a [native] of cesia.toml names, as the module its files see. *)
let engine_natives w key = Option.map (native_module w key) (Engines.natives w key)

(* The modules written in OCaml: std/sys. *)
let find_native w upath = Option.bind (standard upath) (fun name -> List.assoc_opt name w.native_modules)

(* Does a package of std/ also have a source in Cesia, as std/list does beside its natives: the project's copy or Cesia's own. *)
let has_source w upath =
  match standard upath with
  | Some name -> Package.files (Filename.concat (Filename.concat w.root "std") name) <> [] || own_library name <> None
  | None -> false

(* The packages of std/ that hold what every file saw before 0.4, when they had no use to write. *)
let homes = [ "io"; "result"; "bug"; "list"; "matrix"; "text"; "dict"; "math"; "fn"; "value"; "fiber"; "cesia"; "sys" ]

(* Does a source define this name? Read only for a message, so the cost is paid on an error. *)
let defines path src name =
  match Parser.program ~hooks:false ~file:path ~nesting:max_int (Lexer.tokens ~file:path ~nesting:max_int src) with
  | fn -> List.exists (fun (text, _, _, _) -> String.equal text name) (Resolve.definitions fn)
  | exception Pos.Load_error _ -> false

(* The package of std/ of a name that no file defines: Print is io.Print. A package of std/ written without its use, as
   list in list.Sum, is its own home. *)
let home w name =
  if not (Lexer.is_public name) then
    if List.mem_assoc name w.native_modules || own_library name <> None then Some name else None
  else
    List.find_opt
      (fun p ->
         (match List.assoc_opt p w.native_modules with Some ns -> List.mem_assoc name ns | None -> false)
         || (match own_library p with Some (path, src) -> defines path src name | None -> false))
      homes

(* use a/util and use b/util: the name in the code is their last part, so the second one must not vanish in silence; nor
   a name of use x {B} that another use gives. *)
let check_uses path (fn : Ast.func) =
  let seen = Hashtbl.create 8 in
  Array.iter
    (fun (e : Ast.expr) ->
       match e.e with
       | Use { upath; ualias; unamed } ->
         List.iter
           (fun (name, what, pos) ->
              match Hashtbl.find_opt seen name with
              | Some (other, at) -> use_error ~file:path ~pos ~kind:"name" (Messages.use_same name other (Pos.line at))
              | None -> Hashtbl.add seen name (what, pos))
           ((ualias, upath, e.pos) :: List.map (fun (i : Ast.import) -> i.local, upath ^ "." ^ i.orig, i.ipos) unamed)
       | _ -> ())
    (Lazy.force fn.body)

(* The names that a file reads from each package it uses, by alias, each once: geo.Area, geo.Rect.Square, geo.Point(x, y) in
   a pattern, geo.Rect as a type, in the code of a text too. Its tokens tell, faster than its tree: no variable has the name
   of an alias, the parser refuses it, so an alias that a dot follows, and no dot precedes, is always the package. *)
let used_names (fn : Ast.func) toks =
  let out = Hashtbl.create 16 in
  Array.iter (fun (e : Ast.expr) -> match e.e with Use { ualias; _ } -> Hashtbl.replace out ualias (Hashtbl.create 16) | _ -> ())
    (Lazy.force fn.body);
  let rec scan (toks : Lexer.token array) =
    let n = Array.length toks in
    let rec after j = if j < n && (match toks.(j).t with Lexer.NL -> true | _ -> false) then after (j + 1) else j in
    let dot i = i < n && match toks.(i).t with Lexer.DOT -> true | _ -> false in
    for i = 0 to n - 1 do
      match toks.(i).t with
      | Lexer.NAME alias when dot (i + 1) && not (i > 0 && dot (i - 1)) ->
        (match Hashtbl.find_opt out alias with
         | Some names ->
           let j = after (i + 2) in
           if j < n then (match toks.(j).t with Lexer.NAME name -> Hashtbl.replace names name () | _ -> ())
         | None -> ())
      | Lexer.TEXT parts -> List.iter (function Lexer.Code ts -> scan ts | Lexer.Plain _ -> ()) parts
      | _ -> ()
    done
  in
  if Hashtbl.length out > 0 then scan toks;
  fun alias -> Hashtbl.fold (fun name () acc -> name :: acc) (Hashtbl.find out alias) []

(* A package of std/ with natives and a source in Cesia loads its source only for a file that names something of it. *)
let natives_only w upath names =
  match find_native w upath with
  | Some natives when not (List.exists (fun n -> not (List.mem_assoc n natives)) names && has_source w upath) -> Some natives
  | _ -> None

(* The edit distance of two names: the fewest letters to add, take out or change, a row of the table at a time. *)
let distance a b =
  let row = Array.init (String.length b + 1) Fun.id in
  String.iteri (fun i c -> let diag = ref i in row.(0) <- i + 1;
    String.iteri (fun j c' -> let up = row.(j + 1) in row.(j + 1) <- min (min up row.(j) + 1) (!diag + Bool.to_int (c <> c')); diag := up) b) a;
  row.(String.length b)

(* The public name of the package of module [m] nearest to [n], at most two letters apart: Point for Pointe. *)
let near w m n =
  let best = ref (3, None) in
  let look (x, _) = let d = distance n x in if d < fst !best && Lexer.is_public x && Lexer.is_plain_name x then best := (d, Some x) in
  Array.iter (fun k -> List.iter look w.modules.(k).mnames) w.modules.(m).package;
  snd !best

(* Loads what a file uses, in order. [use] returns the module of each use, given the names the file reads from it, and
   each name its braces list must be in the package, else the nearest public one is named. Gives the names of the uses
   with the first module of each package they name, and the module of each use. *)
let load_uses w ~path ~use uses =
  let one (u : Cache.use) =
    let m = use ~pos:u.upos ~names:u.unames u.upath in
    let missing n = use_error ~file:path ~pos:u.upos ~kind:"name" (Messages.import_missing u.ualias n (near w m n)) in
    if m >= 0 then List.iter (fun n -> if in_package w m n = None then missing n) u.uimports;
    (* A check goes on past a use that failed: every name of it passes, so that one error says it. *)
    if m < 0 then ((u.ualias, fun _ -> Some Ast.Unresolved), 0), m else ((u.ualias, in_package w m), w.modules.(m).host), m
  in
  let named, used = List.split (List.map one uses) in
  List.split named, used

(* Lexes and parses a source, which [file] says is already registered, then loads its uses. *)
let parse ?(rewrite = ignore) ?file w ~hooks ~path ~src ~use =
  let file = match file with Some file -> file | None -> register_file w path src in
  let toks = Lexer.tokens ~file:path ~nesting:w.limits.nesting src in
  let fn = Parser.program ~hooks ~file:path ~nesting:w.limits.nesting toks in
  rewrite fn;
  check_uses path fn;
  let names = used_names fn toks in
  Lexer.release toks;
  let uses =
    List.filter_map
      (fun (e : Ast.expr) ->
         match e.e with
         | Use { upath; ualias; unamed } ->
           let uimports = List.map (fun i -> i.Ast.orig) unamed in
           Some { Cache.upath; ualias; upos = e.pos; unames = uimports @ names ualias; uimports }
         | _ -> None)
      (Array.to_list (Lazy.force fn.body))
  in
  file, fn, uses, load_uses w ~path ~use uses

(* The methods of a package are looked for by a value, which knows its struct and not the cells. The struct can be in another
   file than its method: they meet at the host. *)
let add_methods w ~host m (layout : Ast.layout) =
  List.iter
    (fun (sname, name, static, k) -> Hashtbl.replace w.methods (host, sname, name) (w.modules.(m).cells.(k), static))
    layout.methods

(* A struct or an interface of a module already loaded, or placed, which a type can name. *)
let is_type w = function
  | Ast.Cell { m; k; _ } when Hashtbl.mem w.waiting m ->
    (match (Hashtbl.find w.waiting m).kinds.(k) with 2 | 3 -> true | _ -> false | exception Invalid_argument _ -> false)
  | Ast.Cell { m; k; _ } when m < Array.length w.modules && k < Array.length w.modules.(m).cells ->
    (match w.modules.(m).cells.(k) with
     | Fun { proto; _ } -> Resolve.struct_fields proto.func <> None
     | Native n -> Hashtbl.mem w.interfaces (w.modules.(m).host, n.nname)
     | _ -> false)
  | _ -> false

(* What the name of an interface holds: it is no value, and the interface itself goes to the world. *)
let add_interfaces w ~host m (layout : Ast.layout) =
  let md = w.modules.(m) in
  List.iter
    (fun (k, (i : Ast.iface)) ->
       md.cells.(k) <- Native.nat i.iname 0 max_int (fun ctx _ -> Runtime.fail ctx Type (Messages.interface_call i.iname));
       md.stable.(k) <- true;
       Hashtbl.replace w.interfaces (host, i.iname) i)
    layout.interfaces

(* The types of the fields of the structs of a package, once its modules are there. *)
let set_checks w (prepared : (int * Ast.layout) list) =
  List.iter (fun (m, (layout : Ast.layout)) -> Array.iter (fun (_, f) -> Compile.set_checks w m f) layout.hoisted) prepared

(* Resolves the files of a package, the modules from [first] on. Each one sees what the others define, small names included,
   before any is resolved: a file can call one that comes after it. [old] gives the cells a file already has, for a reload;
   [outer], the variables that code run at a prompt before holds, for code run there. *)
let resolve_files ?report ?log ?outer w ~lookup ~first ~old parsed =
  let home = home w in
  (* With a [log], what it asks about other modules is noted, for the cache. *)
  let is_type, lookup = match log with Some l -> Cache.is_type l (is_type w), Cache.lookup l lookup | None -> is_type w, lookup in
  let spaces i spaces =
    match log with Some l -> List.map (fun (alias, look) -> alias, Cache.space l i alias look) spaces | None -> spaces
  in
  match parsed with
  | [ (path, _, fn, (named, _)) ] ->
    [ Resolve.file ~keep:(old 0) ~is_type ~home ?report ?outer ~file:path ~m:first ~lookup ~spaces:(spaces 0 named) fn ]
  | _ ->
    Resolve.check_package ?report (List.map (fun (path, _, fn, _) -> path, fn) parsed);
    let seen = Hashtbl.create 64 in
    let keep_of i (_, _, fn, _) =
      let cells = Hashtbl.create 32 and names = ref (List.rev (Array.to_list (old i))) in
      Array.iteri (fun k text -> Hashtbl.replace cells text k) (old i);
      List.iter
        (fun (text, _, _, stable) ->
           let k =
             match Hashtbl.find_opt cells text with
             | Some k -> k
             | None ->
               let k = Hashtbl.length cells in
               Hashtbl.replace cells text k;
               names := text :: !names;
               k
           in
           Hashtbl.replace seen text (Ast.Cell { m = first + i; k; stable }))
        (Resolve.definitions fn);
      Array.of_list (List.rev !names)
    in
    let keeps = List.mapi keep_of parsed in
    (* A name a file of the package imports can't be one that another of its files defines. *)
    let clash path (e : Ast.expr) = match e.e with
      | Use u -> List.iter (fun (i : Ast.import) -> if Hashtbl.mem seen i.local then use_error ~file:path ~pos:i.ipos ~kind:"name" (Messages.import_hides i.local u.upath (Pos.line i.ipos))) u.unamed
      | _ -> () in
    List.iter (fun (path, _, (fn : Ast.func), _) -> Array.iter (clash path) (Lazy.force fn.body)) parsed;
    let look name =
      match Hashtbl.find_opt seen name with
      | Some b -> Some b
      | None -> lookup name
    in
    let peers = List.map (fun (_, _, fn, _) -> fn) parsed in
    List.mapi
      (fun i ((path, _, fn, (named, _)), keep) ->
         Resolve.file ~keep ~peers ~is_type ~home ?report ~file:path ~m:(first + i) ~lookup:look ~spaces:(spaces i named) fn)
      (List.combine parsed keeps)

(* cesia check reads packages as use does, but runs none. *)
let checking = ref false

(* CESIA_LOAD_SHOW=1 says on the errors each package that waits, and when it loads, as CESIA_JIT_SHOW says what the JIT
   does. A package waits in a run of a program, not under a debugger, at a prompt, in cells or a check. *)
let show = Sys.getenv_opt "CESIA_LOAD_SHOW" <> None
let may_wait w ~hooks = (not hooks) && w.debugger = None && (not w.repl) && (not w.cell_session) && not !checking

(* The modules of a package's files: new ones after the others, or those of a package that waited, filled in place, so
   that code compiled since, which holds them, sees their cells. *)
let made w ~first ~host ~package parsed layouts =
  List.mapi
    (fun i ((path, file, fn, (_, uses)), (layout : Ast.layout)) ->
       let m = first + i in
       let n = Array.length layout.cell_names in
       let cells = Array.make n Undef and stable = Array.make n false in
       Array.iter
         (fun (k, f) ->
            cells.(k) <- Fun { proto = Compile.new_proto ~file ~m f; env = [||] };
            stable.(k) <- true)
         layout.hoisted;
       let names = List.mapi (fun k n -> n, k) (Array.to_list layout.cell_names) in
       if m < Array.length w.modules then begin
         let md = w.modules.(m) in
         md.cells <- cells; md.stable <- stable; md.mnames <- names; md.uses <- uses
       end
       else ignore (add_module w { mname = path; path; cells; mnames = names; stable; host; package; uses });
       add_methods w ~host m layout;
       add_interfaces w ~host m layout;
       file, m, fn, layout)
    (List.combine parsed layouts)

(* What [prepare_files] gives: the modules of the files, ready to run, or the first module of a package that waits. *)
type prepared = Ready of (int * int * Ast.func * Ast.layout) list | Placed of int
let ready_list = function Ready l -> l | Placed _ -> []

(* cesia build, set by its plugin; what sees each file prepared while [checking], in the order of a run. *)
let builder : (string list -> int) option ref = ref None
let prepared_file : (int * int * Ast.func * Ast.layout -> unit) ref = ref ignore

(* Loads the files of a package as new modules, their uses first, without running them. The examples of a file have it as
   [host]. [natives] is the module of the natives of a package of std/ that has them, which its files see. With [report],
   a check: each error goes there and the loading goes on, but a file that doesn't parse leaves the package unread. With
   [wait], a package whose entry is good and whose top level does nothing a program sees (Cache.inert) only takes its
   modules, numbered as a load would, and its names, its uses loaded in the same order as ever: it loads at the first code
   that names it (Infer.needs), or never. *)
let rec prepare_files ?(hooks = false) ?host ?natives ?report ?rewrite ?key ?outer ?(wait = false) ctx ~sources ~lookup =
  let w = ctx.w in
  let use_of path = match report with Some r -> checked_use ctx r ~from:path | None -> use_module ctx ~hooks ~from:path in
  let one ?file (path, src) =
    let file, fn, uses, (named, used) = parse ?rewrite ?file w ~hooks ~path ~src ~use:(use_of path) in
    (path, file, fn, named), (uses, used)
  in
  (* [key] names the package in the cache, which a debugger, a check, a test or an example doesn't use. *)
  let slot =
    match key with
    | Some key when (not hooks) && host = None && report = None && rewrite = None ->
      Cache.slot ~key ~nesting:w.limits.nesting ~fixed:Embedded.length sources
    | _ -> None
  in
  let saved = Option.bind slot Cache.read in
  (* A package saved by an earlier run: its files are not lexed or parsed, and their uses load as they would. *)
  let warm =
    match saved with
    | Some saved when Array.length (Cache.uses saved) = List.length sources ->
      Some
        (List.mapi
           (fun i (path, src) ->
              let file = register_file w path src in
              let uses = (Cache.uses saved).(i) in
              file, uses, load_uses w ~path ~use:(use_of path) uses)
           sources)
    | _ -> None
  in
  let parsed =
    match warm, report with
    | Some _, _ -> []
    | None, None -> List.map one sources
    | None, Some r ->
      let read = List.map (fun s -> match one s with p -> Some p | exception (Pos.Load_error _ as e) -> r e; None) sources in
      if List.mem None read then [] else List.filter_map Fun.id read
  in
  let count = match warm with Some files -> List.length files | None -> List.length parsed in
  let first = Array.length w.modules in
  let package = Array.append (Array.init count (fun i -> first + i)) (Option.to_list natives |> Array.of_list) in
  Option.iter (fun n -> w.modules.(n).package <- package) natives;
  let lookup = match natives with Some n -> with_natives w [| n |] | None -> lookup in
  let place used = { Cache.first; count; natives; used = Array.of_list (List.concat used); package = (fun m -> w.modules.(m).package) } in
  let resolved parsed =
    let parsed, uses = List.split parsed in
    let log = Option.map (fun _ -> Cache.log ()) slot in
    let layouts = if parsed = [] then [] else resolve_files ?report ?log ?outer w ~lookup ~first ~old:(fun _ -> [||]) parsed in
    (match slot, log with
     | Some slot, Some log ->
       Cache.write slot (place (List.map snd uses)) log (Array.of_list (List.map fst uses)) ~quiet:(Infer.gives_no_number ~load:false w)
         (List.map2 (fun (_, _, fn, _) layout -> fn, layout) parsed layouts)
     | _ -> ());
    parsed, layouts
  in
  let host = match host with Some h -> w.modules.(h).host | None -> first in
  let build (parsed, layouts) =
    let prepared = made w ~first ~host ~package parsed layouts in
    (* A check runs nothing, and a type it refused has no check to make. *)
    if report = None then set_checks w (List.map (fun (_, m, _, layout) -> m, layout) prepared);
    if report = None then List.iter (fun (_, m, _, _) -> Tooling.labelled w m) prepared;
    prepared
  in
  match saved, warm with
  | Some saved, Some files ->
    let spaces = Array.of_list (List.map (fun (_, _, ((named, _), _)) -> named) files) and paths = List.map fst sources in
    (* Something it depends on changed: its files are read as without a cache, their uses already loaded. What lives
       on, as [again], takes their texts from [w.files], never [sources] (Package.held). *)
    let fresh () = resolved (List.map (fun (file, _, _) -> one ~file (Package.held (Vec.get w.files file))) files) in
    (* A body whose record doesn't read takes the files parsed and resolved again from the sources this load read,
       with the same lookups: their entry is written again when the run ends. *)
    let again () = List.map (fun (_, _, fn, _) -> fn) (fst (fresh ())) in
    let place = place (List.map (fun (_, _, (_, used)) -> used) files) in
    let trees index =
      match Cache.decode saved index ~again with
      | Some trees ->
        ( List.map2 (fun (path, (file, _, (named, _))) (fn, _) -> path, file, fn, named) (List.combine paths files) trees,
          List.map snd trees )
      | None -> fresh ()
    in
    (match Cache.asked saved place ~lookup ~spaces ~is_type:(is_type w) with
     | Some index when wait && index.Cache.inert ->
       let said what = if show then prerr_endline ("load: " ^ List.hd paths ^ what) in
       (* Once, its modules out of [w.waiting] first; its top level in a frame of its own, whatever code was compiling. *)
       let force () =
         if Hashtbl.mem w.waiting first then begin
           for i = 0 to count - 1 do Hashtbl.remove w.waiting (first + i) done; said " loads";
           let own = Runtime.create_ctx ~stack:64 w in
           List.iter (fun (file, m, fn, _) -> ignore (Compile.run_main own ~file ~m fn)) (build (trees index))
         end
       in
       List.iteri
         (fun i (path, (_, _, ((_, uses), _))) ->
            let names, kinds = index.Cache.files.(i) in
            let md = { mname = path; path; cells = [||]; mnames = List.mapi (fun k n -> n, k) (Array.to_list names);
                       stable = Array.map (fun k -> k > 0) kinds; host; package; uses } in
            Hashtbl.replace w.waiting (add_module w md) { force; kinds })
         (List.combine paths files);
       said " waits";
       Placed first
     | Some index -> Ready (build (trees index))
     | None -> Ready (build (fresh ())))
  | _ -> Ready (build (resolved parsed))

(* A use in a file being checked: an error of the package it names is one error at the use. *)
and checked_use ctx report ~from ~pos ~names upath =
  match use_module ctx ~hooks:false ~from ~pos ~names upath with
  | m -> m
  | exception (Pos.Load_error { file; pos = at; _ } as e) ->
    report
      (if String.equal file from then e
       else
         let m = Messages.use_broken upath (Printf.sprintf "%s:%d:%d" file (Pos.line at) (Pos.col at)) in
         Pos.Load_error { file = from; pos; kind = "name"; text = m.text; hint = m.hint });
    -1

and use_module ctx ~hooks ~from ~pos ~names upath =
  let w = ctx.w in
  match natives_only w upath names with
  | Some natives -> native_module w upath natives
  | None ->
    let key, read, in_std = locate w ~from ~pos upath in
    match Hashtbl.find_opt w.loaded key with
    | Some m when m >= 0 -> m
    | Some _ -> use_error ~file:from ~pos ~kind:"name" Messages.use_cycle
    (* Don't stop in a library: it isn't the code being debugged, and it keeps its speed. *)
    | None ->
      let natives = if in_std then Option.map (native_module w upath) (find_native w upath) else engine_natives w key in
      let hooks = hooks && not in_std in
      run_package ctx ~hooks ~wait:(may_wait w ~hooks) ?natives ~key read

(* Runs the statements of a package, file by file, and gives its first module; with [wait], it may only wait. *)
and run_package ctx ~hooks ?(wait = false) ?natives ~key read =
  let w = ctx.w in
  Hashtbl.replace w.loaded key (-1);
  match
    match prepare_files ~hooks ~wait ?natives ~key ctx ~sources:(read ()) ~lookup:(lookup w) with
    | Placed m -> m
    | Ready prepared ->
      List.iter (if !checking then !prepared_file else run_prepared ctx) prepared;
      let _, m, _, _ = List.hd prepared in
      m
  with
  | m ->
    Hashtbl.replace w.loaded key m;
    m
  | exception e ->
    (* Not a cycle: another use must be able to give the real error. *)
    Hashtbl.remove w.loaded key;
    raise e

and run_prepared ctx (file, m, fn, _) = ignore (Compile.run_main ctx ~file ~m fn)

let folder ctx dir =
  let key = Package.absolute dir in
  match Hashtbl.find_opt ctx.w.loaded key with
  | Some m when m >= 0 -> m
  | _ ->
    let read path =
      let path = Package.shown path in
      path, In_channel.with_open_bin path In_channel.input_all
    in
    run_package ctx ~hooks:ctx.w.hooks ?natives:(engine_natives ctx.w key) ~key (fun () -> List.map read (Package.files key))

let prepare ?hooks ?host ?natives ?rewrite ?key ?outer ctx ~path ~src ~lookup =
  List.hd (ready_list (prepare_files ?hooks ?host ?natives ?rewrite ?key ?outer ctx ~sources:[ path, src ] ~lookup))

(* The natives of the package of std/ that a file of std/ belongs to, std/list.ce or src/std/list.ce, as a module. *)
let std_natives w path =
  let name = Filename.remove_extension (Filename.basename path) in
  if Filename.basename (Filename.dirname path) <> "std" || not (Package.is_source path) then None
  else Option.map (native_module w ("std/" ^ name)) (List.assoc_opt name w.native_modules)

let load ctx path =
  let w = ctx.w in
  if Package.is_dir path then ignore (folder ctx path)
  else
    let src = In_channel.with_open_bin path In_channel.input_all in
    run_prepared ctx (prepare ~hooks:w.hooks ~key:(Package.absolute path) ctx ~path ~src ~lookup:(lookup w))

let tool_path name = "tools/" ^ name ^ Package.suffix

(* The debugger loads before the program, with no hooks. A name without / or .ce is a tool of Cesia, or else looked up like
   use. *)
let load_debugger ctx name =
  let w = ctx.w in
  let pos = Pos.make 1 1 in
  let is_file = (String.contains name '/' && standard name = None) || Package.is_source name in
  let path, src =
    match Embedded.tool name with
    | Some src -> tool_path name, src
    | None when is_file ->
      if Sys.file_exists name then name, read_module ~from:name ~pos name name
      else use_error ~file:name ~pos ~kind:"name" (Messages.use_missing name)
    | None ->
      let _, read, _ = locate w ~from:name ~pos name in
      List.hd (read ())
  in
  let ((_, m, _, _) as prepared) = prepare ctx ~path ~src ~lookup:(lookup w) in
  run_prepared ctx prepared;
  match List.assoc_opt "OnStop" w.modules.(m).mnames with
  | Some k ->
    w.debug.on_stop <- w.modules.(m).cells.(k);
    w.on_hook <- Debug.hook;
    w.debug.marked <- Debug.marked;
    w.on_error <- Debug.on_error
  | None -> use_error ~file:path ~pos ~kind:"name" Messages.no_on_stop

(* Module 0: what only the compiler names. *)
let core_module () =
  let cells = Array.of_list (List.map snd Native.core) in
  let mnames = List.mapi (fun i (n, _) -> n, i) Native.core in
  { mname = "core"; path = ""; cells; mnames; stable = Array.make (Array.length cells) true; host = 0; package = [| 0 |]; uses = [] }

(* The columns of the word at a position, which a mark underlines, the second one excluded: a name with its dots, a number,
   a text; a dot takes the names around it, as sys.Read; else one character. *)
let span src line col =
  match line_text src line with
  | None -> col, col + 1
  | Some l ->
    let n = String.length l in
    let rec byte i c = if c >= col || i >= n then i else byte (skip (i + 1)) (c + 1)
    and skip i = if i < n && Char.code l.[i] land 0xC0 = 0x80 then skip (i + 1) else i in
    let i = byte 0 1 in
    let name c = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c = '_' || c >= '\128' in
    let rec over j = if j < n && (name l.[j] || (l.[j] = '.' && j + 1 < n && name l.[j + 1])) then over (j + 1) else j in
    let rec quoted j = if j >= n then n else if l.[j] = '\\' then quoted (j + 2) else if l.[j] = '"' then j + 1 else quoted (j + 1) in
    let rec back j = if j > 0 && (name l.[j - 1] || (l.[j - 1] = '.' && j > 1 && name l.[j - 2])) then back (j - 1) else j in
    let start = if i < n && i > 0 && l.[i] = '.' && name l.[i - 1] then back i else i in
    let stop =
      if i >= n then i + 1
      else match l.[i] with
        | '"' -> quoted (i + 1)
        | '.' when i + 1 < n && name l.[i + 1] -> over (i + 1)
        | c when name c -> over i
        | _ -> i + 1
    in
    let first = col - Native.points_between l start i in
    first, col + Native.points_between l i (min stop n) + (if stop > n then 1 else 0)

let mark_keys = Trie.names [| "File"; "Line"; "Column"; "End"; "Severity"; "Message"; "Hint"; "Source" |]

(* cesia.Check(paths, given): the errors and warnings of these files, each a {File, Line, Column, End, Severity, Message,
   Hint, Source}, Source being its line. [given] maps a path to its text when the disk doesn't hold it, as an editor's
   buffer. A folder of the source folders of its project is a package, as for use: its files are read together, and a test
   with them; any other file stands alone, as a program, a file of tests/ or of std/. Nothing of the code runs, in a world
   of its own. *)
let check_native ctx (a : t array) =
  let w = ctx.w in
  let name = "cesia.Check" in
  let paths =
    match a.(0) with
    | Array x -> List.init (x.rows * x.cols) (fun k -> Native.text_arg ctx name (Value.elt x k))
    | v -> Runtime.fail ctx Type (Messages.need_array name (Value.describe v))
  in
  let given = if Array.length a > 1 && a.(1) != Undef then Some a.(1) else None in
  let asked = Hashtbl.create 16 in
  (* A file named twice is read once, under its first name. *)
  let paths = List.filter (fun p -> let key = Package.absolute p in not (Hashtbl.mem asked key) && (Hashtbl.add asked key p; true)) paths in
  let texts = Hashtbl.create 16 in
  let text p =
    let key = Package.absolute p in
    match Hashtbl.find_opt texts key with
    | Some s -> s
    | None ->
      let s =
        match Option.bind given (fun d -> Option.bind (Hashtbl.find_opt asked key) (fun shown -> Dict.get ctx name (Text shown) d)) with
        | Some v -> Native.text_arg ctx name v
        | None ->
          (* What a mark shows of a line is read from the file: as for sys.Read, the program needs to be allowed. *)
          Runtime.check_perm ctx Read (Some p);
          In_channel.with_open_bin p In_channel.input_all
      in
      Hashtbl.replace texts key s;
      s
  in
  let marks = ref [] in
  let add file pos warning (m : Messages.t) =
    match Hashtbl.find_opt asked (Package.absolute file) with
    | Some shown -> marks := (shown, pos, warning, m) :: !marks
    | None -> ()
  in
  let report = function
    | Pos.Load_error { file; pos; text; hint; _ } -> add file pos false { text; hint }
    | e -> raise e
  in
  let cw = Runtime.create_world { Runtime.default_options with o_grants = w.grants } in
  cw.modules <- [| core_module () |];
  cw.native_modules <- w.native_modules;
  let cctx = Runtime.create_ctx cw in
  let passes prepared =
    List.iter (fun (_, m, fn, _) -> Check.file cw ~host:cw.modules.(m).host fn (add cw.modules.(m).path)) prepared
  in
  let sources files = List.map (fun p -> p, text p) files in
  let alone p =
    let root = Package.root_of p and dir = Package.absolute (Filename.dirname p) in
    let below = if String.starts_with ~prefix:(root ^ "/") dir then String.sub dir (String.length root + 1) (String.length dir - String.length root - 1) else "" in
    let in_source s = let s = Runtime.normalize (Filename.concat root s) in String.equal dir s || String.starts_with ~prefix:(s ^ "/") dir in
    List.mem "tests" (String.split_on_char '/' below) || Filename.basename dir = "std"
    (* A cesia.toml that doesn't read is one error at its line, and the file stands alone. *)
    || match Package.sources root with
    | sources -> not (List.exists in_source sources)
    | exception Pos.Load_error { file; pos; text; hint; _ } -> marks := (file, pos, false, { Messages.text; hint }) :: !marks; true
  in
  let single, packaged = List.partition alone paths in
  checking := true;
  Fun.protect ~finally:(fun () -> checking := false) (fun () ->
      List.iter
        (fun p ->
           cw.root <- Package.root_of p;
           passes (ready_list (prepare_files ?natives:(std_natives cw p) ~report cctx ~sources:(sources [ p ]) ~lookup:(lookup cw))))
        single;
      List.iter
        (fun dir ->
           cw.root <- Package.root_of dir;
           let natives = engine_natives cw (Package.absolute dir) in
           let prepared = ready_list (prepare_files ?natives ~report cctx ~sources:(sources (Package.files dir)) ~lookup:(lookup cw)) in
           passes prepared;
           match prepared with
           | [] -> ()
           | (_, first, _, _) :: _ ->
             let look name = match in_package cw first name with Some b -> Some b | None -> lookup cw name in
             List.iter
               (fun p -> if Package.is_test p && Filename.dirname p = dir then
                   passes (ready_list (prepare_files ~host:first ~report cctx ~sources:(sources [ p ]) ~lookup:look)))
               packaged)
        (List.sort_uniq String.compare (List.map Filename.dirname packaged)));
  let order = List.mapi (fun i p -> p, i) paths in
  let rank f = Option.value (List.assoc_opt f order) ~default:(-1) in
  let sorted =
    List.sort_uniq
      (fun (f1, p1, w1, (m1 : Messages.t)) (f2, p2, w2, (m2 : Messages.t)) ->
         compare (rank f1, p1, w1, m1.text) (rank f2, p2, w2, m2.text))
      !marks
  in
  let record (file, pos, warning, (m : Messages.t)) =
    let line = Pos.line pos in
    let src = text file in
    let col, stop = span src line (Pos.col pos) in
    Trie.record mark_keys
      [| Text file; Int line; Int col; Int stop; Text (if warning then "warning" else "error"); Text m.text;
         (match m.hint with Some h -> Text h | None -> Missing); Text (Option.value (line_text src line) ~default:"") |]
  in
  Arrays.list (Array.of_list (List.map record sorted))

(* value.Len. A struct whose package gives it a private method len counts what that method says, as a queue does: only the
   struct pays for the look, and the method stays the package's own, so value.Len is the one way to count it. *)
let len ctx (a : t array) =
  match a.(0) with
  | Struct { shape = { sname = Some s; sm; _ }; _ } as v when sm >= 0 ->
    (match Hashtbl.find_opt ctx.w.methods (sm, s, "len") with
     | Some (f, false) ->
       (match Compile.call_back ctx f [| v |] with
        | Int _ as n -> n
        | r -> Runtime.fail ctx Type (Messages.len_result s (Value.describe r)))
     | _ -> Int (Native.length v))
  | v -> Int (Native.length v)

(* The natives of the packages of std/, by package: std/list has some of Native, Lists and Columns. *)
let std_groups () =
  Native.packages @ Lists.packages
  @ [ "math", Near.natives; "list", Columns.list; "fiber", Fiber.natives;
      "cesia", Tooling.natives ~libraries @ Engines.cesia @ [ "Check", Native.nat ~params:[| "paths"; "given" |] "cesia.Check" 1 2 check_native ];
      "debug", Debug.natives; "json", Json.natives; "regex", Regex.natives (); "columns", Columns.natives; "csv", Columns.csv_natives;
      "random", Rand.natives; "num", Rand.num; "value", [ "Len", Native.nat ~ret:(fun _ -> TI) "Len" 1 1 len ]; "quad", Quadrature.natives;
      "ode", Ode.natives; "program", Tooling.program ]
  @ Testing.natives

(* A table of names, compared by String.equal: the generic one compares keys with the polymorphic compare. *)
module Names = Hashtbl.Make (struct
    type t = string
    let equal = String.equal
    let hash = Hashtbl.hash
  end)

(* The first entry of a list of pairs named [name], as List.assoc_opt, by String.equal. *)
let rec assoc_text name = function
  | [] -> None
  | (n, v) :: rest -> if String.equal n name then Some v else assoc_text name rest

(* The list without its first entry named [name], as List.remove_assoc. *)
let rec remove_text name = function
  | [] -> []
  | ((n, _) as pair) :: rest -> if String.equal n name then rest else pair :: remove_text name rest

let no_args = Array { rows = 1; cols = 0; store = V [||]; a_owned = false; a_tip = true; dims = [||] }

(* The arguments of the program, sys.Args. *)
let set_args_value w value =
  let sys = Option.value (assoc_text "sys" w.native_modules) ~default:[] in
  w.native_modules <- ("sys", ("Args", value) :: remove_text "Args" sys) :: remove_text "sys" w.native_modules

(* Module 0 holds what only the compiler names; the packages of std/ load at their first use. Each package of std/ comes
   once, where it first comes, with its groups' natives in their order; a package that the system adds to, as std/debug,
   gets both parts, the system's first entry of that name after std/'s; the system's other packages follow. The join is
   one pass over a table, as every start makes it: a search of the list for each group, by the polymorphic compare,
   took 6 % of a start. *)
let init w =
  Rand.reset ();
  let added = w.native_modules in
  (* Each package's groups, the last first, and whether the system's entry of that name joined them. *)
  let parts = Names.create 64 in
  let order =
    List.fold_left
      (fun order (name, natives) ->
         match Names.find_opt parts name with
         | Some (groups, _) -> groups := natives :: !groups; order
         | None ->
           let part = ref [ natives ], ref false in
           Names.add parts name part;
           (name, part) :: order)
      [] (std_groups ())
  in
  let rest =
    List.filter
      (fun (name, natives) ->
         match Names.find_opt parts name with
         | None -> true
         | Some (groups, joined) ->
           if not !joined then (joined := true; groups := natives :: !groups);
           false)
      added
  in
  let std = List.rev_map (fun (name, (groups, _)) -> name, match !groups with [ l ] -> l | ls -> List.concat (List.rev ls)) order in
  w.native_modules <- std @ rest;
  if Option.is_none (assoc_text "Args" (Option.value (assoc_text "sys" w.native_modules) ~default:[])) then set_args_value w no_args;
  w.modules <- [| core_module () |]

(* A use in a reloaded file: the module must already be there, since we are in the middle of the program. *)
let loaded_module w ~from ~pos ~names upath =
  match natives_only w upath names with
  | Some natives -> native_module w upath natives
  | None ->
    let key, _, _ = locate w ~from ~pos upath in
    match Hashtbl.find_opt w.loaded key with
    | Some m when m >= 0 -> m
    | _ -> use_error ~file:from ~pos ~kind:"name" Messages.reload_use

let module_of w path =
  let found = ref (-1) in
  Array.iteri (fun i md -> if String.equal md.path path then found := i) w.modules;
  !found

(* File-level statements are not rerun: only functions change. A deleted function keeps its cell, for calls already
   compiled. *)
let install w m file (layout : Ast.layout) =
  let md = w.modules.(m) in
  let before = Array.length md.cells in
  let added = Array.length layout.cell_names - before in
  md.cells <- Array.append md.cells (Array.make added Undef);
  md.stable <- Array.append md.stable (Array.make added false);
  md.mnames <- List.mapi (fun k name -> name, k) (Array.to_list layout.cell_names);
  Array.iter
    (fun (k, f) ->
       match md.cells.(k) with
       | Fun { proto; env = [||] } -> Compile.replace proto ~file f
       | _ ->
         md.cells.(k) <- Fun { proto = Compile.new_proto ~file ~m f; env = [||] };
         if k >= before then md.stable.(k) <- true)
    layout.hoisted

(* A function moved to another file of the package: a caller outside it still holds the cell of the old file, so that cell
   takes the new code too. *)
let follow_moved w ~first resolved =
  let now = Hashtbl.create 64 in
  List.iteri
    (fun i ((_, file, _, _), (layout : Ast.layout)) ->
       Array.iter (fun (k, f) -> Hashtbl.replace now layout.cell_names.(k) (first + i, file, f)) layout.hoisted)
    resolved;
  List.iteri
    (fun i _ ->
       let m = first + i in
       let md = w.modules.(m) in
       List.iter
         (fun (name, k) ->
            match Hashtbl.find_opt now name, md.cells.(k) with
            | Some (owner, file, f), Fun { proto; env = [||] } when owner <> m -> Compile.replace proto ~file f
            | _ -> ())
         md.mnames)
    resolved

(* A package reloads as one, since its files see each other. Everything is read, parsed and resolved before touching
   anything: at the slightest failure, the old code stays. *)
let reload w path =
  let m = module_of w path in
  if m < 0 then Ok ()
  else
    let () = Infer.load w m in
    let package = w.modules.(m).package in
    let members = List.filter (fun k -> w.modules.(k).path <> "") (Array.to_list package) in
    let first = List.hd members in
    match
      let look = with_natives w package in
      let parsed =
        List.map
          (fun k ->
             let path = w.modules.(k).path in
             let src = In_channel.with_open_bin path In_channel.input_all in
             check_installed w ~from:path ~pos:(Pos.make 1 1) path src;
             let file, fn, _, (named, _) = parse w ~hooks:w.hooks ~path ~src ~use:(loaded_module w ~from:path) in
             path, file, fn, named)
          members
      in
      let old i = Array.of_list (List.map fst w.modules.(first + i).mnames) in
      List.combine parsed (resolve_files w ~lookup:look ~first ~old parsed)
    with
    | exception Pos.Load_error { file; pos; text; hint; _ } ->
      Error (format_error ~source:(source_of w file) ~path:file ~pos ~text ~hint ~trace:[])
    | exception Sys_error text -> Error (text ^ "\n")
    | resolved ->
      Hashtbl.filter_map_inplace (fun (owner, _, _) entry -> if owner = first then None else Some entry) w.methods;
      Hashtbl.filter_map_inplace (fun (owner, _) entry -> if owner = first then None else Some entry) w.interfaces;
      w.reloads <- w.reloads + 1;
      List.iteri
        (fun i ((_, file, _, (_, uses)), layout) ->
           install w (first + i) file layout;
           w.modules.(first + i).uses <- uses;
           add_methods w ~host:first (first + i) layout;
           add_interfaces w ~host:first (first + i) layout)
        resolved;
      follow_moved w ~first resolved;
      set_checks w (List.mapi (fun i (_, layout) -> first + i, layout) resolved);
      List.iteri (fun i _ -> Tooling.labelled w (first + i)) resolved;
      Compile.retire_all w;
      Ok ()

(* A package can use another, so a failure may only mean that what it needs comes later in the list: what failed is tried
   again as long as something else loads. Gives what still fails, with its error. *)
let rec reload_all w paths =
  let failed =
    List.filter_map (fun path -> match reload w path with Ok () -> None | Error text -> Some (path, text)) paths
  in
  if failed <> [] && List.compare_lengths failed paths < 0 then reload_all w (List.map fst failed) else failed

(* The files to watch. Sources embedded in the binary don't change. *)
let watched w =
  let is_embedded path =
    List.exists (fun name -> String.equal path (tool_path name)) Embedded.tools
    || Package.embedded_std path
  in
  List.filter (fun p -> p <> "" && not (is_embedded p)) (List.map (fun md -> md.path) (Array.to_list w.modules))

let set_args w (args : string list) =
  let items = Array.of_list (List.map (fun a -> Text a) args) in
  set_args_value w (Array { rows = 1; cols = Array.length items; store = V items; a_owned = false; a_tip = true; dims = [||] })

(* A site keeps the source of its compilation: the file may have changed since. *)
let report_site ?above ctx ~text ~hint at =
  let w = ctx.w in
  let site = Vec.get w.sites (Runtime.user_site ctx at) in
  let path, src = Package.held (Vec.get w.files site.sfile) in
  format_error ~source:(Some src) ~path ~pos:site.spos ~text ~hint ~trace:(Runtime.backtrace ?above ctx at)

let error_report ?above ctx = function
  | Value.Kerr { text; hint; at; _ } when at >= 0 && at < Vec.length ctx.w.sites ->
    Some (report_site ?above ctx ~text ~hint at)
  | Pos.Load_error { file; pos; text; hint; _ } ->
    Some (format_error ~source:(source_of ctx.w file) ~path:file ~pos ~text ~hint ~trace:[])
  | e -> message_of_error e

(* Runs [body] and prints any Cesia error. Returns the exit code. With [strict], an OCaml stack overflow or a memory
   refusal from the system propagate: the fuzzer wants them, a normal program doesn't. *)
let guarded ?(strict = false) w body =
  size_stack w;
  let ctx = Runtime.create_ctx w in
  (* The fiber that was running: an error shows its stack. *)
  let current () = Option.value w.sched.current ~default:ctx in
  (* A site keeps the source of its compilation: the file may have changed since. *)
  let report_at fiber ~text ~hint at = w.err (report_site fiber ~text ~hint at) in
  let flushed f = flush_all w; f (); 1 in
  let limit_reached what at =
    flushed (fun () ->
        let m = Messages.limit what in
        if at < 0 || at >= Vec.length w.sites then w.err (m.text ^ "\n")
        else report_at (current ()) ~text:m.text ~hint:m.hint at)
  in
  w.yield <- Fiber.yield;
  w.next_in <- Fiber.next_in;
  w.on_panic <-
    (fun fiber e ->
       match e with
       | Value.Kerr { text; hint; at; _ } ->
         flush_all w;
         report_at fiber ~text ~hint at
       | Value.Limit { what = "memory"; at } -> ignore (limit_reached "memory" at)
       | _ -> ());
  let code =
    try
      w.sched.current <- Some ctx;
      body ctx
    with
    | Pos.Load_error { file; pos; text; hint; _ } ->
      flushed (fun () ->
          w.err (format_error ~source:(source_of w file) ~path:file ~pos ~text ~hint ~trace:[]))
    | Value.Kerr { text; hint; at; _ } -> flushed (fun () -> report_at (current ()) ~text ~hint at)
    | Value.Quit code -> flush_all w; code
    | Value.Limit { what; at } -> limit_reached what at
    (* An error of the system that a native let out: a panic of the kind io, at the site where it was raised. *)
    | e when !Runtime.stray e <> None ->
      let fiber = current () in
      (match Runtime.stray_panic fiber e with
       | Some (Value.Kerr { text; hint; at; _ }) when at >= 0 && at < Vec.length w.sites ->
         flushed (fun () -> report_at fiber ~text ~hint at)
       | _ -> flushed (fun () -> w.err ("cesia: " ^ Option.value (!Runtime.stray e) ~default:"" ^ "\n")))
    (* The OCaml stack or the system said no: that is a limit, not a bug. *)
    | Stack_overflow when not strict -> limit_reached (stack_limit ()) (current ()).site
    | Out_of_memory when not strict -> limit_reached "memory" (current ()).site
  in
  flush_all w;
  code

(* The prompt of cesia run --repl: its tool's Main runs as a fiber beside the program, which ends when it does. *)
let start_prompt ctx =
  let w = ctx.w in
  let path = tool_path "repl" in
  let ((_, m, _, _) as prepared) = prepare ctx ~path ~src:(Option.get (Embedded.tool "repl")) ~lookup:(lookup w) in
  run_prepared ctx prepared;
  Fiber.spawn ctx w.modules.(m).cells.(List.assoc "Main" w.modules.(m).mnames)

(* cesia run --cells: the session of std/cells on a file, which runs none of its lines. The private serve of std/cells reads
   the cells to run on the input, in a fiber, and the program ends with it. *)
let start_cells ctx =
  let w = ctx.w in
  let m = use_module ctx ~hooks:false ~from:w.debug.main ~pos:(Pos.make 1 1) ~names:[ "serve" ] "std/cells" in
  Infer.load w m;
  Fiber.spawn ctx w.modules.(m).cells.(List.assoc "serve" w.modules.(m).mnames)

(* The main file, or the first file of the main folder: where the prompt runs. *)
let main_file path =
  if path = "" || not (Package.is_dir path) then path
  else match Package.files (Package.absolute path) with f :: _ -> Package.shown f | [] -> path

let program ctx path args =
  let w = ctx.w in
  set_args w args;
  w.root <- Package.root_of (if path = "" then "." else path);
  (* A cesia.toml that asks for a newer Cesia stops the program before it starts, uses or not. *)
  ignore (Package.sources w.root);
  Option.iter (load_debugger ctx) w.debugger;
  w.debug.main <- main_file path;
  if w.cell_session then begin
    ignore (Fiber.wait ctx (start_cells ctx));
    0
  end
  else
  match if w.repl then Some (start_prompt ctx) else None with
  | None ->
    if path <> "" then load ctx path;
    0
  | Some prompt ->
    (* With the prompt, an error of the main file is shown and the prompt stays, on what was loaded. *)
    let code =
      match if path <> "" then load ctx path with
      | () -> 0
      | exception ((Value.Kerr _ | Pos.Load_error _) as e) ->
        flush_all w;
        Option.iter w.err (error_report ctx e);
        ctx.b <- 0;
        w.sched.current <- Some ctx;
        1
    in
    ignore (Fiber.wait ctx prompt);
    code

let run ?strict w path args = guarded ?strict w (fun ctx -> program ctx path args)

let run_file ?strict w path args =
  guarded ?strict w (fun ctx ->
      init w;
      program ctx path args)

(* A root that no folder can be, as it holds a zero byte: a tool sees Cesia's own libraries, never a project's copies, which
   may come from another version. *)
let tool_root = "\000tools"

let run_tool w name args =
  guarded w (fun ctx ->
      init w;
      set_args w args;
      w.root <- tool_root;
      let path = tool_path name in
      let pos = Pos.make 1 1 in
      let src =
        match Embedded.tool name with
        | Some src -> src
        | None -> use_error ~file:path ~pos ~kind:"name" (Messages.use_missing path)
      in
      (* Kept in the cache of loaded packages as a program is, under a key that no path can be. *)
      let ((_, m, _, _) as prepared) = prepare ~key:(tool_root ^ "/" ^ name) ctx ~path ~src ~lookup:(lookup w) in
      run_prepared ctx prepared;
      match List.assoc_opt "Main" w.modules.(m).mnames with
      | None -> use_error ~file:path ~pos ~kind:"name" Messages.no_main
      | Some k ->
        ctx.b <- 0;
        ctx.site <- 0;
        (match Compile.call_value ctx ~base:2 w.modules.(m).cells.(k) [||] with
         | Struct { shape = { sname = Some "Err"; _ }; fields = V [| e |]; _ } ->
           flush_all w;
           (* An error of the system, as sys.List gives it, shows its message. *)
           let shown = match e with Text _ -> e | _ -> Option.value (Dict.get ctx "Main" (Text "Message") e) ~default:e in
           w.err (Value.text_of ctx shown ^ "\n");
           1
         | _ -> 0))
