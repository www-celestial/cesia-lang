external ram : unit -> int = "cesia_ram"
external rss : unit -> int = "cesia_rss"

open Cesia
open Types

(* sqlite3: the names and arities here, the code in the plugin cesia_sqlite.cmxs, loaded at the first call of one of them so
   that start-up never pays for it. Each native finds its code once. *)
(* sys.Usage: the CPU this process used, user and system, in seconds, and the memory it holds in RAM now. *)
let usage_keys = Trie.names [| "Cpu"; "Memory" |]

let usage _ _ =
  let t = Unix.times () and m = rss () in
  Trie.record usage_keys [| Float (t.Unix.tms_utime +. t.Unix.tms_stime); (if m > 0 then Int m else Missing) |]

type shared = { table : string -> int -> link option; ring : string -> int -> ring option; cells : Observe.cells option }

let shared : (string -> column:int -> columns:int -> shared option) ref = ref (fun _ ~column:_ ~columns:_ -> None)
let shared_loader = ref (fun () -> Error "no plugin in this program")
let sqlite3 = ref []
let sqlite_loader = ref (fun () -> Error "no plugin in this program")
let sqlite_keys = Trie.names [| "Kind"; "Code"; "Message" |]

let sqlite_native (name, params, min_args, max_args) =
  let code = ref None in
  let run ctx a =
    match !code with
    | Some f -> f ctx a
    | None ->
      let loaded = match !sqlite3 with [] -> !sqlite_loader () | _ -> Ok () in
      (match loaded, List.assoc_opt name !sqlite3 with
       | Ok (), Some f ->
         code := Some f;
         f ctx a
       | Ok (), None -> Runtime.fail ctx Type (Messages.sql_plugin ("no " ^ name))
       | Error reason, _ ->
         Value.err ctx.w (Trie.record sqlite_keys [| Text "sql"; Text "library"; Text (Messages.sql_plugin reason).text |]))
  in
  (* Every one gives a result but Give and Close. *)
  let result = not (List.mem name [ "Give"; "Close" ]) in
  name, Native.nat ~params ~result name min_args max_args run

(* std/sql's servers and lists of statements, which the SQLite plugin hands over where its code finds no text or handle of
   its own: the native [name] ("sqlite3.Pool"...) of the plugin cesia_sqlnet.cmxs, which loads at the first. *)
let sqlnet name ctx a =
  match List.assoc_opt name !sqlite3 with
  | Some f -> f ctx a
  | None ->
    let reason = match Plugin.beside "sqlnet" "cesia_sqlnet.cmxs" with Ok () -> "it has no " ^ name | Error r -> r in
    match List.assoc_opt name !sqlite3 with
    | Some f -> f ctx a
    | None ->
      let text = "Can't load std/sql's plugin of servers, cesia_sqlnet.cmxs: " ^ reason ^ "." in
      Value.err ctx.w (Trie.record sqlite_keys [| Text "sql"; Text "library"; Text text |])

let sqlite_natives =
  List.map sqlite_native
    [ "Pool", [| "path"; "size"; "wait" |], 3, 3; "Take", [| "pool" |], 1, 1; "Give", [| "conn"; "pool" |], 2, 2;
      "Query", [| "text"; "params"; "db"; "limit" |], 3, 4; "One", [| "text"; "params"; "db" |], 3, 3;
      "Exec", [| "text"; "params"; "db" |], 3, 3; "Run", [| "text"; "params"; "conn" |], 3, 3;
      "Next", [| "n"; "cursor" |], 2, 2; "Script", [| "text"; "conn" |], 2, 2; "Close", [| "x" |], 1, 1;
      "Version", [||], 0, 0 ]

let template = ref None   (* http.Template's filled: its code in the plugin cesia_template.cmxs (src/template), at its first call *)
let filled ctx a = let why = match !template with Some _ -> "" | None -> Result.fold ~ok:(fun () -> "it gave nothing") ~error:Fun.id (Plugin.beside "template" "cesia_template.cmxs") in
  match !template with Some f -> f ctx a | None -> Runtime.fail ctx Type (Messages.plain ("http.Template's plugin, cesia_template.cmxs, didn't load: " ^ why ^ "."))
(* vips: std/image's natives, their code in the plugin cesia_image.cmxs, loaded at the first call of one of them; the same
   plugin is the worker that decodes, which bin/main.ml starts by image_worker. *)
let vips = ref []
let image_loader = ref (fun () -> Error "no plugin in this program")
let image_reset = ref ignore
let image_worker = ref (fun _ _ _ -> ())

let image_native poll (name, params, min_args, max_args) =
  let code = ref None in
  let run ctx a =
    match !code with
    | Some f -> f ctx a
    | None ->
      let loaded = match !vips with [] -> !image_loader () | _ -> Ok () in
      (match loaded, List.assoc_opt name !vips with
       | Ok (), Some f ->
         let f = f poll in
         code := Some f;
         f ctx a
       | Ok (), None -> Runtime.fail ctx Type (Messages.plain ("cesia_image.cmxs has no " ^ name ^ "."))
       | Error reason, _ ->
         Value.err ctx.w (Trie.record sqlite_keys [| Text "image"; Text "library"; Text ("Can't load std/image's plugin cesia_image.cmxs: " ^ reason ^ ".") |]))
  in
  name, Native.nat ~params ~result:(name = "Run" || name = "Setup") name min_args max_args run

let image_natives poll =
  List.map (image_native poll)
    [ "Sniff", [| "bytes" |], 1, 1; "Run", [| "sources"; "program"; "seconds" |], 3, 3;
      "Setup", [| "workers"; "threads"; "memory"; "pixels"; "seconds" |], 5, 5; "Stats", [||], 0, 0 ]

(* The clock of this machine's time zone at an instant, for std/date: year, month, day, hour, minute, second. A time the
   zone can't place gives the clock of UTC, and one that no clock can a panic. *)
let local_clock ctx (a : t array) =
  let seconds =
    match a.(0) with
    | Int i -> float_of_int i
    | Float x -> x
    | v -> Runtime.fail ctx Type (Messages.need_number "date.Local" (Value.describe v))
  in
  (* Out of what time_t and struct tm hold, the system has no answer: a year past 31 million, nan, an infinity. *)
  if not (Float.is_finite seconds && Float.abs seconds < 1e15) then Runtime.fail ctx Math (Messages.date_outside seconds);
  let t =
    match Unix.localtime seconds with
    | t -> t
    | exception Unix.Unix_error _ ->
      (match Unix.gmtime seconds with t -> t | exception Unix.Unix_error _ -> Runtime.fail ctx Math (Messages.date_outside seconds))
  in
  let parts = [| t.tm_year + 1900; t.tm_mon + 1; t.tm_mday; t.tm_hour; t.tm_min; t.tm_sec |] in
  Array { rows = 1; cols = 6; store = I parts; a_owned = true; a_tip = true; dims = [||] }

(* std/debug's engine, which runs code in the program: the names here, the code in the plugin cesia_debug.cmxs, loaded at
   the first call of one of them or at the first condition of a breakpoint, so that a program run without --repl or
   --debugger never pays for it. ReadLine reads in the binary, cesia upgrade asks with it; its editor is in the plugin. *)
let debugger = ref None
let debug_loader = ref (fun () -> Error "no plugin in this program")

let debug_plugin () =
  match !debugger with
  | Some d -> Ok d
  | None -> (
    match !debug_loader () with
    | Error reason -> Error reason
    | Ok () -> Option.to_result ~none:"nothing in the plugin" !debugger)

let debug_natives =
  let code name ctx =
    match debug_plugin () with
    | Ok (natives, _, _) -> (match List.assoc_opt name natives with Some (Native n) -> n.run | _ -> Runtime.fail ctx Type (Messages.debug_plugin ("no " ^ name)))
    | Error reason -> Runtime.fail ctx Type (Messages.debug_plugin reason)
  in
  List.map
    (fun (name, params, min_args, max_args, perm, result) ->
       name, Native.nat ?perm ~params ~result name min_args max_args (fun ctx a -> code name ctx ctx a))
    [ "Eval", [| "code"; "frame" |], 1, 2, Some Debug, true; "Reload", [||], 0, 0, Some Debug, true;
      "IsComplete", [| "code" |], 1, 1, None, false ]

(* The private natives of std/cells, which its session runs with: their code is in the same plugin. *)
let cells_natives =
  List.map
    (fun (name, n, result) ->
       name, Native.nat ~perm:Debug ~result name n n (fun ctx a ->
           match debug_plugin () with
           | Ok (natives, _, _) ->
             (match List.assoc_opt name natives with Some (Native f) -> f.run ctx a | _ -> Runtime.fail ctx Type (Messages.debug_plugin ("no " ^ name)))
           | Error reason -> Runtime.fail ctx Type (Messages.debug_plugin reason)))
    [ "evalCell", 2, true; "forgetNames", 1, false; "valueOf", 1, true; "setValue", 2, true; "restartRandom", 1, false ]

let debug_test ctx s cond =
  match debug_plugin () with
  | Ok (_, test, _) -> test ctx s cond
  | Error reason -> Runtime.fail ctx Type (Messages.debug_plugin reason)

(* Without the plugin, a terminal gives its lines as a pipe does, as the JIT's absence leaves the program interpreted. *)
let debug_editor () = match debug_plugin () with Ok (_, _, line) -> Some line | Error _ -> None

(* The fingerprints of the libraries that std/cpp made, by the key of what each is made of, in the cache of loaded
   packages, the person's alone: a library that someone else put in the build folder has none, and is made again. *)
let cpp_natives =
  let entry ctx name v =
    match v with
    | Text k when String.length k = 32 && String.for_all (function '0' .. '9' | 'a' .. 'f' -> true | _ -> false) k -> "cpp-" ^ k
    | v -> Runtime.fail ctx Type (Messages.need_text name (Value.describe v))
  in
  let cache = lazy (Entries.store "") in
  [ "kept", Native.nat "kept" 1 1 (fun ctx a ->
        match (Lazy.force cache).map (entry ctx "kept" a.(0)) with Some (n, part) -> Text (part 0 n) | None -> Missing);
    "keep", Native.nat "keep" 2 2 (fun ctx a ->
        (Lazy.force cache).write (entry ctx "keep" a.(0)) (Native.text_arg ctx "keep" a.(1));
        Missing) ]

let register ?(max_sleep = infinity) ?tick ?(watching = false) ?reset ?workers w =
  Runtime.real_path := Fs.real_path;
  Runtime.stray :=
    (function
      | Unix.Unix_error (e, call, "") -> Some (call ^ ": " ^ Fs.reason e)
      | Unix.Unix_error (e, call, arg) -> Some (call ^ " " ^ arg ^ ": " ^ Fs.reason e)
      | Sys_error m -> Some m
      | _ -> None);
  let poll = Poll.create () in
  w.idle <- Poll.idle poll;
  w.timer <- (fun seconds f -> Poll.timer poll (Float.min max_sleep seconds) f);
  w.remote <- Poll.remote poll;
  Option.iter (fun (period, f) -> Poll.set_tick poll period f) tick;
  let net = Net.create poll in
  Net.current := Some net;
  Proc.on_start := (fun () -> Net.follow net);
  (* a worker's shared tables, rings and metrics: the plugin cesia_shared.cmxs, loaded at the first; a table or a ring
     that can't be shared is a panic, never this worker's alone, whose limits the others wouldn't count *)
  let mapped = lazy (match Net.worker_slot net with None -> Error "" | Some (dir, column, columns) ->
      Result.bind (!shared_loader ()) (fun () -> Option.to_result ~none:"no memory" (!shared (Filename.concat dir "shared") ~column ~columns))) in
  let share f name n = match Result.bind (Lazy.force mapped) (fun s -> Option.to_result ~none:"their memory is full" (f s name n)) with
    | Ok l -> Some l | Error why -> raise (Sys_error (Messages.no_shared name why).text) in
  if Net.worker_slot net <> None then (w.sink <- Workers.write_lines; Fiber.shared_table := share (fun s -> s.table); Fiber.shared_ring := share (fun s -> s.ring));
  Option.iter
    (fun (count, argv) ->
       Net.supervise_with net (fun listener host port -> Workers.supervise ~count ~argv ~listener ~host ~port))
    workers;
  Option.iter (fun r -> r := (fun () -> Net.reset net; Proc.reset (); Poll.reset poll; C.reset (); !image_reset ())) reset;
  let input = Term.create poll in
  let sys =
    Fs.natives @ Proc.natives poll @ Term.input input
    @ [ "Now", Native.nat "Now" 0 0 (fun _ _ -> Float (Unix.gettimeofday ()));
        "Usage", Native.nat "Usage" 0 0 usage;
        "Sleep",
        Native.nat "Sleep" 1 1 (fun ctx a ->
            Poll.sleep poll ctx (Float.min max_sleep (Proc.seconds ctx "Sleep" a.(0)));
            Missing);
        "TakeStops",
        Native.nat "TakeStops" 1 1 (fun ctx a ->
            let taken =
              match a.(0) with
              | True -> true
              | False -> false
              | v -> Runtime.fail ctx Type (Messages.c_need_bool (Value.describe v))
            in
            if watching then Net.take_stops net taken;
            Missing);
        "StopAsked", Native.nat "StopAsked" 0 0 (fun _ _ -> Value.of_bool (Net.stop_asked net));
        "Stops", Native.nat "Stops" 0 0 (fun ctx _ -> Net.stops net ctx) ]
  in
  Linalg.install ();
  w.debug.test <- debug_test;
  w.native_modules <-
    ("debug", Term.natives ~editor:debug_editor input @ debug_natives) :: ("cells", cells_natives) :: ("sys", sys) :: ("net", Net.natives net) :: ("log", Observe.log_natives) :: ("metrics", Observe.natives ~shared:(lazy (Result.fold ~ok:(fun s -> s.cells) ~error:(fun _ -> None) (Lazy.force mapped))) ()) :: ("otel", Observe.otel_natives) :: ("http", ("filled", Native.nat "filled" 2 2 filled) :: ("Unsafe", Native.nat "Unsafe" 1 1 (fun ctx a -> Struct { shape = Value.shape_of ctx.w ~sname:"Unsafe" [| "Text" |]; fields = V [| Text (Value.text_of ctx a.(0)) |]; r_owned = true })) :: Net.http_natives net) :: ("quic", Net.quic_natives net) :: ("http3", [ "huffman", Native.nat "huffman" 3 3 Net.huffman ]) :: ("crypto", Crypto.natives) :: ("websocket", Websocket.natives) :: ("c", C.natives (C.create ())) :: ("sqlite3", sqlite_natives) :: ("vips", image_natives poll) :: ("lapack", Linalg.natives)
    :: ("date", [ "localClock", Native.nat "localClock" 1 1 local_clock ]) :: ("cpp", cpp_natives) :: w.native_modules;
  fun () -> Net.stopping net
