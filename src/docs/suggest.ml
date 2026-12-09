(* Did you mean: for a name that doesn't exist, the nearest one that does, as CPython 3.10 names it for a NameError or an
   AttributeError, and Rust and Elm for theirs. The resolver gives the names in scope itself (Messages.undefined); here, with
   the world of the program, those it can't see: the public names of the packages of std/, of a module, the fields of a
   struct, the arguments of a function, the types, the packages. Read only for a message: the cost is paid on an error. *)
open Types

let public n = n <> "" && Lexer.is_public n && Lexer.is_plain_name n

(* The public names of a package of std/: its natives and what its source defines, read once. *)
let std_names =
  let seen = Hashtbl.create 16 in
  fun w name ->
    match Hashtbl.find_opt seen name with
    | Some l -> l
    | None ->
      let natives = match List.assoc_opt name w.native_modules with Some ns -> List.map fst ns | None -> [] in
      let defined =
        match Embedded.file name with
        | Some src ->
          let path = "std/" ^ name ^ Package.suffix in
          (match Parser.program ~hooks:false ~file:path ~nesting:max_int (Lexer.tokens ~file:path ~nesting:max_int src) with
           | fn -> List.map (fun (text, _, _, _) -> text) (Resolve.definitions fn)
           | exception Pos.Load_error _ -> [])
        | None -> []
      in
      let l = List.filter public (natives @ defined) in
      Hashtbl.replace seen name l;
      l

let std_packages w = List.sort_uniq compare (Embedded.names @ List.map fst w.native_modules)

(* A name of std/ near [name], with its package: io.Print for Prnt. *)
let in_std w name =
  (* The public names of std/ start with a capital: a name in small letters is a variable of the program, which a name of
     some package near it by chance would only lead astray. *)
  if name = "" || not (Lexer.is_public name) then None
  else
    let found = List.concat_map (fun p -> List.map (fun n -> n, p) (std_names w p)) (std_packages w) in
    Option.map (fun n -> n, List.assoc n found) (Codes.near name (List.map fst found))

(* The package that an alias of a file names, from the uses of its source: io for use std/io, geo for use src/geo. *)
let use_of src alias =
  match Parser.program ~hooks:false ~file:"" ~nesting:max_int (Lexer.tokens ~file:"" ~nesting:max_int src) with
  | fn -> Array.find_map (fun (e : Ast.expr) -> match e.e with Use { upath; ualias; _ } when ualias = alias -> Some upath | _ -> None) (Lazy.force fn.body)
  | exception Pos.Load_error _ -> None

(* The public names of the package a use names: of std/, or the modules of the program in its folder. *)
let standard upath = match String.split_on_char '/' upath with [ "std"; name ] when name <> "" -> Some name | _ -> None

let package_names w upath =
  match standard upath with
  | Some name -> std_names w name
  | None ->
    let dir = "/" ^ upath in
    List.concat_map
      (fun (md : modul) -> if String.ends_with ~suffix:dir (Filename.dirname md.path) then List.filter public (List.map fst md.mnames) else [])
      (Array.to_list w.modules)

(* The functions and structs of the program by name: each module's cells that are one. *)
let funcs w name =
  List.concat_map
    (fun (md : modul) -> Array.to_list md.cells |> List.filter_map (function Fun { proto; _ } when proto.func.fname = name -> Some proto.func | _ -> None))
    (Array.to_list w.modules)

let struct_names w =
  List.concat_map
    (fun (md : modul) -> Array.to_list md.cells |> List.filter_map (function Fun { proto; _ } when Resolve.struct_fields proto.func <> None -> Some proto.func.fname | _ -> None))
    (Array.to_list w.modules)

(* The fields and methods of a struct of that name. *)
let members w sname =
  let fields = List.concat_map (fun f -> match Resolve.struct_fields f with Some fs -> List.map fst (Array.to_list fs) | None -> []) (funcs w sname) in
  let methods = Hashtbl.fold (fun (_, s, name) _ acc -> if s = sname then name :: acc else acc) w.methods [] in
  fields @ methods

let source w file = match Loader.source_of w file with Some s -> Some s | None -> (try Some (In_channel.with_open_bin file In_channel.input_all) with Sys_error _ -> None)

(* The folders beside the last part of a use's path, from the root of the project. *)
let folders w upath =
  let parent = Filename.dirname upath in
  let dir = if parent = "." then w.root else Filename.concat w.root parent in
  try Array.to_list (Sys.readdir dir) |> List.filter (fun n -> n.[0] <> '.' && Sys.is_directory (Filename.concat dir n)) with Sys_error _ -> []

let scan text format f = try Some (Scanf.sscanf text format f) with Scanf.Scan_failure _ | End_of_file | Failure _ -> None

(* The hint of a message of [code], when a name near the one it names exists. *)
let hint w ~file code text =
  let mean = Option.map Codes.did_you_mean in
  match code with
  | "E0201" ->
    Option.bind (scan text "Name %S doesn't exist." Fun.id) (fun name ->
        Option.map (fun (n, p) -> Printf.sprintf "Did you mean %s.%s? Write use std/%s first." p n p) (in_std w name))
  | "E0204" ->
    Option.bind (scan text "Module %S has no name %S." (fun a n -> a, n)) (fun (alias, name) ->
        Option.bind (Option.bind (source w file) (fun src -> use_of src alias)) (fun upath ->
            Option.map (fun n -> Codes.did_you_mean (alias ^ "." ^ n)) (Codes.near name (package_names w upath))))
  | "E0501" ->
    let named = match scan text "%s@ has no field or method %S." (fun s n -> s, n) with Some x -> Some x | None -> scan text "%s@ has no field %S." (fun s n -> s, n) in
    (match named with
     | Some (sname, name) -> mean (Codes.near name (members w sname))
     | None ->
       (* This struct: the one it is isn't said, so the fields of every struct of the program are candidates. *)
       Option.bind (scan text "This struct has no field %S." Fun.id) (fun name -> mean (Codes.near name (List.concat_map (members w) (struct_names w)))))
  | "E0404" ->
    Option.bind (scan text "%s@ has no argument named %S." (fun f n -> f, n)) (fun (fname, name) ->
        let params = List.concat_map (fun (f : Ast.func) -> List.map (fun (p : Ast.param) -> p.pname) (Array.to_list f.params)) (funcs w fname) in
        mean (Codes.near name params))
  | "E0507" -> Option.bind (scan text "There is no type %S." Fun.id) (fun name -> mean (Codes.near name (Resolve.kinds @ struct_names w)))
  | "E0206" -> Option.bind (scan text "There is no struct %S here." Fun.id) (fun name -> mean (Codes.near name (struct_names w)))
  | "E0216" ->
    Option.bind (scan text "Module %S doesn't exist." Fun.id) (fun upath ->
        let last = Filename.basename upath and parent = Filename.dirname upath in
        let names = match standard upath with Some _ -> std_packages w | None -> folders w upath in
        Option.map (fun n -> Codes.did_you_mean ("use " ^ (if parent = "." then n else parent ^ "/" ^ n))) (Codes.near last names))
  | _ -> None
