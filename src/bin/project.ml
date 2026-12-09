open Cesia

type command =
  | Run of string list
  | File of { path : string; allow : string list; limit : string option; watch : bool; workers : string option }
  | Group

type task = { name : string; needs : string list; needs_line : int; command : command }
type project = { title : string; native : string list; tasks : task list }

exception Wrong of string

let file_name = "cesia.toml"
let wrong text = raise (Wrong text)
let wrong_at line text = wrong (Messages.at_line line text)

let text_field subject (e : Toml.entry) =
  match e.value with
  | Text s -> s
  | _ -> wrong_at e.line (Messages.project_type subject e.key "a string")

let texts_field subject (e : Toml.entry) =
  match e.value with
  | Texts l -> l
  | _ -> wrong_at e.line (Messages.project_type subject e.key "an array of strings")

let flag_field subject (e : Toml.entry) =
  match e.value with
  | Flag b -> b
  | _ -> wrong_at e.line (Messages.project_type subject e.key "true or false")

let read_project (table : Toml.table) =
  List.fold_left
    (fun (title, native) (e : Toml.entry) ->
       match e.key with
       | "name" -> Some (text_field "Project" e), native
       | "native" -> title, texts_field "Project" e
       | "src" ->
         ignore (texts_field "Project" e);
         title, native
       | "cesia" -> title, native
       | key -> wrong_at e.line (Messages.project_field "Project" key (Messages.near key [ "name"; "native"; "src"; "cesia" ])))
    (None, []) table.entries

(* What cesia pkg reads: here only checked, so that a wrong one stops cesia do too. *)
let read_dep (table : Toml.table) =
  let subject = "Dependency " ^ List.nth table.path 1 in
  List.iter
    (fun (e : Toml.entry) ->
       match e.key with
       | "from" | "version" -> ignore (text_field subject e)
       | "take" -> ignore (texts_field subject e)
       | key -> wrong_at e.line (Messages.project_field subject key (Messages.near key [ "from"; "version"; "take" ])))
    table.entries

let read_task (table : Toml.table) name =
  let subject = "Task " ^ name in
  List.iter
    (fun (e : Toml.entry) ->
       match e.key with
       | "needs" | "run" | "allow" -> ignore (texts_field subject e)
       | "file" | "limit" | "workers" -> ignore (text_field subject e)
       | "watch" -> ignore (flag_field subject e)
       | key -> wrong_at e.line (Messages.project_field subject key (Messages.near key [ "needs"; "run"; "allow"; "file"; "limit"; "workers"; "watch" ])))
    table.entries;
  (* From here a task has at most six entries. *)
  let find key = List.find_opt (fun (e : Toml.entry) -> String.equal e.key key) table.entries in
  let texts key = Option.fold ~none:[] ~some:(texts_field subject) (find key) in
  let command =
    match find "run", find "file" with
    | Some _, Some _ -> wrong_at table.start (Messages.project_both name)
    | Some e, None ->
      if texts_field subject e = [] then wrong_at e.line (Messages.project_empty_run name);
      Run (texts_field subject e)
    | None, Some e ->
      File
        { path = text_field subject e;
          allow = texts "allow";
          limit = Option.map (text_field subject) (find "limit");
          watch = Option.fold ~none:false ~some:(flag_field subject) (find "watch");
          workers = Option.map (text_field subject) (find "workers") }
    | None, None -> Group
  in
  (match command with
   | File _ -> ()
   | Run _ | Group ->
     List.iter
       (fun key ->
          if Option.is_some (find key) then wrong_at table.start (Messages.project_without_file name key))
       [ "allow"; "limit"; "watch"; "workers" ]);
  let needs_line = Option.fold ~none:table.start ~some:(fun (e : Toml.entry) -> e.line) (find "needs") in
  { name; needs = texts "needs"; needs_line; command }

let index tasks =
  let by_name = Hashtbl.create 64 in
  List.iter (fun task -> Hashtbl.replace by_name task.name task) tasks;
  by_name

let check_needs by_name tasks =
  List.iter
    (fun task ->
       List.iter
         (fun need ->
            if not (Hashtbl.mem by_name need) then
              wrong_at task.needs_line (Messages.project_missing task.name need))
         task.needs)
    tasks

(* [path] holds the tasks being visited, the latest first. A task seen again in it closes a cycle. *)
let check_cycles by_name tasks =
  let finished = Hashtbl.create 64 in
  let rec visit path task =
    match Hashtbl.find_opt finished task.name with
    | Some true -> ()
    | Some false ->
      let rec through names = function
        | name :: rest when not (String.equal name task.name) -> through (name :: names) rest
        | _ -> names
      in
      wrong (Messages.project_cycle task.name (through [] path))
    | None ->
      Hashtbl.replace finished task.name false;
      List.iter (fun need -> visit (task.name :: path) (Hashtbl.find by_name need)) task.needs;
      Hashtbl.replace finished task.name true
  in
  List.iter (visit []) tasks

let of_tables (tables : Toml.table list) =
  Option.iter (fun (line, (m : Messages.t)) -> wrong_at line m.text) (Package.wrong_cesia tables);
  let project = ref (None, []) and tasks = ref [] in
  List.iter
    (fun (table : Toml.table) ->
       match table.path, table.entries with
       | [], e :: _ -> wrong_at e.line (Messages.project_outside e.key)
       | [], [] -> ()
       | [ "project" ], _ -> project := read_project table
       | [ "tasks"; name ], _ -> tasks := read_task table name :: !tasks
       | [ "deps"; _ ], _ -> read_dep table
       | [ "site" ], _ -> () (* read by cesia doc --site, which says what it doesn't know *)
       | [ "test" ], _ -> () (* read by cesia test *)
       | [ "native" ], _ -> () (* read at the first use of a package, with [project] src *)
       | [ "check" ], _ -> () (* read by cesia check, which says what it doesn't know *)
       | path, _ -> wrong_at table.start (Messages.project_table (String.concat "." path) (Messages.near (List.hd path) [ "project"; "tasks"; "deps"; "site"; "test"; "native"; "check" ])))
    tables;
  let tasks = List.rev !tasks in
  match !project with
  | None, _ -> wrong Messages.project_no_name
  | Some title, native ->
    if tasks = [] then wrong Messages.project_no_task;
    let by_name = index tasks in
    check_needs by_name tasks;
    check_cycles by_name tasks;
    { title; native; tasks }

(* A mistake of cesia.toml ends with its code, and the help of its page under it, as an error of the code does. *)
let stop code text =
  let message = match String.index_opt text ' ' with Some i when String.starts_with ~prefix:"cesia.toml:" text -> String.sub text (i + 1) (String.length text - i - 1) | _ -> text in
  let coded, hint = match Tooling.docs_code () with Ok d -> d.describe None ~file:file_name message None | Error _ -> "", None in
  prerr_endline (text ^ coded ^ Option.fold ~none:"" ~some:(( ^ ) "\n  ") hint);
  exit code

let load () =
  if not (Sys.file_exists file_name) then stop 2 Messages.project_no_file;
  let src =
    try In_channel.with_open_bin file_name In_channel.input_all
    with Sys_error _ -> stop 2 (Messages.cant_read file_name)
  in
  match Toml.parse src with
  | Error (line, reason) -> stop 1 (Messages.at_line line reason)
  | Ok tables ->
    (match of_tables tables with
     | project -> project
     | exception Wrong text -> stop 1 text)

(* A printed line is a security display: a word can't draw a false one. *)
let is_plain = function
  | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '_' | '-' | '.' | '/' | ':' | '=' | ',' | '@' | '%' | '+' -> true
  | _ -> false

let quote word = if word <> "" && String.for_all is_plain word then word else Printf.sprintf "%S" word
let show words = String.concat " " (List.map quote words)

(* The arguments of [cesia run] for a program. *)
let program_args project path allow limit watch workers =
  let grants = List.map (fun library -> "ffi=" ^ library) project.native @ allow in
  (if grants = [] then [] else [ "--allow"; String.concat "," grants ])
  @ (match limit with None -> [] | Some value -> [ "--limit"; value ])
  @ (if watch then [ "--watch" ] else [])
  @ (match workers with None -> [] | Some value -> [ "--workers"; value ])
  @ [ path ]

(* The command of a task, and after it the words given after its name, which go to its program. *)
let words ?(extra = []) project task =
  match task.command with
  | Run words -> words @ extra
  | File { path; allow; limit; watch; workers } -> ("cesia" :: "run" :: program_args project path allow limit watch workers) @ extra
  | Group -> []

let list project =
  print_string (quote project.title ^ "\n");
  let width = List.fold_left (fun w task -> max w (String.length task.name)) 0 project.tasks in
  List.iter
    (fun task ->
       let needs = if task.needs = [] then [] else [ Messages.project_listed_needs task.needs ] in
       let what = (match words project task with [] -> [] | words -> [ show words ]) @ needs in
       print_string (Printf.sprintf "  %-*s  %s\n" width task.name (String.concat " " what)))
    project.tasks

let stopped = ref false
let child = ref None

(* Ctrl-C reaches the child through the terminal. A signal sent to this process alone has to be passed on. A handler,
   and not Signal_ignore, which a child would inherit: leaving a child alone would be worse than waiting for it. *)
let on_stop signal =
  stopped := true;
  if signal = Sys.sigterm then
    Option.iter (fun pid -> try Unix.kill pid signal with Unix.Unix_error _ -> ()) !child

let catch_stops () =
  Sys.set_signal Sys.sigint (Sys.Signal_handle on_stop);
  Sys.set_signal Sys.sigterm (Sys.Signal_handle on_stop)

let rec wait pid =
  match Unix.waitpid [] pid with
  | _, status -> status
  | exception Unix.Unix_error (Unix.EINTR, _, _) -> wait pid

(* Writes the line, runs the program, gives its exit code. *)
let spawn program arguments line =
  prerr_endline ("> " ^ line);
  let argv = Array.of_list (program :: arguments) in
  match Unix.create_process program argv Unix.stdin Unix.stdout Unix.stderr with
  | exception Unix.Unix_error (e, _, _) -> stop 1 (Messages.project_cant_start (quote program) (Unix.error_message e))
  | pid ->
    child := Some pid;
    let status = wait pid in
    child := None;
    (match status with
     | Unix.WEXITED code -> code
     | Unix.WSIGNALED _ | Unix.WSTOPPED _ -> 1)

(* The last task becomes this process: a supervisor such as systemd stops one process, with one TERM, and gets the
   program's own exit code, as from cesia run. Setting a signal back to its default runs the handler of one already
   received, so a stop that came before ends cesia do here, and one that comes after does to it what it would do to the
   program: none falls between the check and the exec. *)
let become program arguments line =
  Sys.set_signal Sys.sigint Sys.Signal_default;
  Sys.set_signal Sys.sigterm Sys.Signal_default;
  if !stopped then exit 1;
  prerr_endline ("> " ^ line);
  flush_all ();
  try Unix.execvp program (Array.of_list (program :: arguments))
  with Unix.Unix_error (e, _, _) -> stop 1 (Messages.project_cant_start (quote program) (Unix.error_message e))

(* Windows has no exec that keeps the process: its last task stays a child, as the tasks it needs. *)
let execute ~last ?(extra = []) project task =
  let program =
    match task.command with
    | Group | Run [] -> None
    | Run (program :: arguments) -> Some (program, arguments @ extra)
    | File { path; allow; limit; watch; workers } ->
      Some (Sys.executable_name, ("run" :: program_args project path allow limit watch workers) @ extra)
  in
  match program with
  | Some (program, arguments) when last && not Sys.win32 -> become program arguments (show (words ~extra project task))
  | _ ->
    let code = Option.fold ~none:0 ~some:(fun (p, a) -> spawn p a (show (words ~extra project task))) program in
    if code <> 0 then exit code;
    (* What came after didn't run, so this isn't a success, even if the child ended with 0. *)
    if !stopped then exit 1

(* The words after the task's name go to its own program only, not to those of the tasks it needs, which run before
   it. *)
let perform project by_name name extra =
  let seen = Hashtbl.create 16 in
  let rec visit task =
    if not (Hashtbl.mem seen task.name) then begin
      Hashtbl.replace seen task.name ();
      List.iter (fun need -> visit (Hashtbl.find by_name need)) task.needs;
      let last = String.equal task.name name in
      execute ~last ~extra:(if last then extra else []) project task
    end
  in
  visit (Hashtbl.find by_name name)

let run args =
  match args with
  | [] -> list (load ())
  | name :: extra ->
    let project = load () in
    let by_name = index project.tasks in
    if not (Hashtbl.mem by_name name) then stop 1 (Messages.project_no_such_task name);
    if extra <> [] && (Hashtbl.find by_name name).command = Group then stop 2 (Messages.project_group_words name);
    catch_stops ();
    perform project by_name name extra

let write path text = Out_channel.with_open_bin path (fun oc -> output_string oc text)
let mkdir dir = if not (Sys.file_exists dir) then Sys.mkdir dir 0o755

let create name =
  let allowed = function 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '_' | '-' -> true | _ -> false in
  if name = "" || not (String.for_all allowed name) then stop 2 (Messages.project_bad_name (quote name));
  if Sys.file_exists name then stop 1 (Messages.project_exists name);
  Sys.mkdir name 0o755;
  let code = Filename.concat name "src" in
  Sys.mkdir code 0o755;
  (* 0.2.0 needs 0.2: in 0.x, the middle number rises when a change can break a program. *)
  let needed = String.concat "." (List.filteri (fun i _ -> i < 2) (String.split_on_char '.' Version.number)) in
  write (Filename.concat name file_name)
    (Printf.sprintf "[project]\nname = \"%s\"\ncesia = \"%s\"\n\n[tasks.run]\nfile = \"src/main.ce\"\n" name needed);
  write (Filename.concat name ".gitignore") "std/\ndeps/\nsite/\n.cesia/\n";
  write (Filename.concat code "main.ce") (Printf.sprintf "use std/io\n\nio.Print(\"Hello from %s\")\n" name);
  (* An empty std/ asks cesia pkg install for Cesia's libraries. *)
  Sys.mkdir (Filename.concat name "std") 0o755

type test = { allow : string list; timeout : float; serial : string list; skip : string list }

let no_test = { allow = []; timeout = 10.; serial = []; skip = [] }

(* [test] of the cesia.toml at a root, if any: what cesia test allows beyond its defaults, the seconds a test may take, the
   folders and files that run alone, and those it leaves out unless it is given one of them. *)
let test_config root =
  let path = Filename.concat root file_name in
  match In_channel.with_open_bin path In_channel.input_all with
  | exception Sys_error _ -> no_test
  | src ->
    match Toml.parse src with
    | Error (line, reason) -> stop 1 (path ^ ": " ^ Messages.at_line line reason)
    | Ok tables ->
      match List.find_opt (fun (t : Toml.table) -> t.path = [ "test" ]) tables with
      | None -> no_test
      | Some table ->
        List.fold_left
          (fun c (e : Toml.entry) ->
             let wrong what = stop 1 (path ^ ": " ^ Messages.at_line e.line (Messages.project_type "[test]" e.key what)) in
             match e.key, e.value with
             | "allow", Texts l -> { c with allow = l }
             | "serial", Texts l -> { c with serial = l }
             | "skip", Texts l -> { c with skip = l }
             | "timeout", Text t ->
               (match float_of_string_opt t with Some f when f > 0. -> { c with timeout = f } | _ -> wrong "seconds, as \"10\"")
             | ("allow" | "serial" | "skip"), _ -> wrong "a list of texts"
             | key, _ -> stop 1 (path ^ ": " ^ Messages.at_line e.line (Messages.project_field "[test]" key (Messages.near key [ "allow"; "serial"; "skip"; "timeout" ]))))
          no_test table.entries
