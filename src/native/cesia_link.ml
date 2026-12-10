(* The engine of a native package, loaded at the first call of one of its natives: what the stubs of Engines call. *)
open Cesia
open Types

type native = string * int * int * (ctx -> t array -> t)

let registered : native list option ref = ref None
let loading = ref false

(* The engines this process loaded, by file: the fingerprint of the file then, and its natives or why it didn't load. An
   engine never unloads: a run under --watch finds it as the last one left it. *)
let engines : (string, string * ((string * (ctx -> t array -> t)) list, Messages.t) result) Hashtbl.t = Hashtbl.create 4

let register natives =
  if (not !loading) || !registered <> None then invalid_arg (Messages.engine_misuse "register: once, as its engine starts").text;
  registered := Some natives

(* Cesia's own exceptions cross a native untouched: a panic, a limit, sys.Exit, a Cancel, and what the other fibers raise
   while the main program waits in one. Every module named Cesia is Cesia's: no engine may bring one. *)
let own e =
  match e with
  | Value.Kerr _ | Value.Limit _ | Value.Quit _ | Stack_overflow | Out_of_memory -> true
  | _ -> String.starts_with ~prefix:"Cesia" (Printexc.exn_slot_name e)

(* A native as its stub calls it: the count of its arguments checked, and an OCaml exception that leaves it a panic. *)
let guarded package (name, fewest, most, f) =
  let full = package ^ "." ^ name in
  let call ctx a = try f ctx a with e when not (own e) -> Runtime.fail ctx User (Messages.native_raised full (Printexc.to_string e)) in
  let run ctx a =
    let n = Array.length a in
    if n < fewest || n > most then
      Runtime.fail ctx Type
        (Messages.arg_count full (if fewest = most then Printf.sprintf "%d arguments" fewest else Printf.sprintf "%d to %d arguments" fewest most) n);
    match !Cesia_sys.Observe.engine_hook with
    | None -> call ctx a
    | Some (w, hook) ->
      (match ctx.local with
       | Dict _ when w == ctx.w ->
         (* a fiber with a span of std/otel: the call's time and result given to its hook, a span of the engine *)
         let start = Unix.gettimeofday () in
         let r = call ctx a in
         ignore (Compile.call_back ctx hook [| Text full; Float start; Float (Unix.gettimeofday () -. start); r |]);
         r
       | _ -> call ctx a)
  in
  name, run

(* The system's loader refuses an engine that needs a module the binary lacks before its units can be checked: its error
   names the symbol after the file, caml then the module, as camlStdlib__Format.sprintf. *)
let lacking reason =
  let n = String.length reason in
  let word c = match c with 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '_' -> true | _ -> false in
  let rec find i =
    if i + 5 > n then reason
    else if String.sub reason i 4 = "caml" && reason.[i + 4] >= 'A' && reason.[i + 4] <= 'Z' then begin
      let j = ref (i + 4) in
      while !j < n && word reason.[!j] do incr j done;
      (Messages.engine_lacks (String.sub reason (i + 4) (!j - i - 4))).text
    end
    else find (i + 1)
  in
  find (Option.value (String.rindex_opt reason '/') ~default:0)

let names (natives : native list) = List.sort_uniq String.compare (List.map (fun (n, _, _, _) -> n) natives)
let without b a = List.filter (fun n -> not (List.mem n b)) a

external dlopen : string -> int = "cesia_dlopen"

(* An engine that links OpenSSL (Cepheus's does, for TLS) names libssl.so.3 and libcrypto.so.3 with no folder: the first
   one loaded would get the system's, older on many systems (3.0 on Ubuntu 22.04 and 24.04), and by their names that copy
   is the one every library opened after it gets, std/quic's ngtcp2 too, which needs the 3.5 of a release ("version
   OPENSSL_3.5.0 not found"). So a release's own are opened before the first engine, and an engine shares them with the
   rest of the program. Outside a release, nothing: the system's are the program's anyway. *)
let release_openssl =
  lazy (List.iter (fun f -> ignore (dlopen f)) (Cesia_sys.C.in_release [ "libcrypto.so.3"; "libssl.so.3"; "libcrypto.3.dylib"; "libssl.3.dylib" ]))

(* The permission, then the file, as installed, then the engine, whose natives must be those of cesia.toml. *)
let link ctx ~label ~folder ~path (p : Package.native) =
  Runtime.check_perm ctx Native (Some label);
  let fail m = Runtime.fail ctx User m in
  let shown = Package.shown path in
  if not (Sys.file_exists path) then begin
    let dir = Filename.dirname path and prefix = p.name ^ "-" in
    let tag n =
      if String.starts_with ~prefix n && Filename.check_suffix n ".cmxs" then
        Some (Filename.chop_suffix (String.sub n (String.length prefix) (String.length n - String.length prefix)) ".cmxs")
      else None
    in
    let found = if Package.is_dir dir then List.filter_map tag (List.sort compare (Array.to_list (Sys.readdir dir))) else [] in
    fail (Messages.engine_missing folder (!Engines.suffix ()) found)
  end;
  (* the file read once, by chunks, as it is hashed: the fingerprint that cesia.lock checks is the one kept, and none of
     the engine's megabytes is copied into the heap (Cesia_sys.Plugin.load maps the file itself) *)
  let print = Package.fingerprint_file path in
  Option.iter fail (Package.unchanged_print ctx.w.root path print);
  let result =
    match Hashtbl.find_opt engines path with
    | Some (before, _) when before <> print -> fail (Messages.engine_changed shown)
    | Some (_, r) -> r
    | None ->
      Lazy.force release_openssl;
      loading := true;
      registered := None;
      let loaded = Fun.protect ~finally:(fun () -> loading := false) (fun () -> Cesia_sys.Plugin.load ~strict:true path) in
      let r =
        match loaded, !registered with
        | Error reason, _ -> Error (Messages.engine_refused shown (lacking reason))
        | Ok (), Some natives when names natives = List.sort_uniq String.compare p.natives -> Ok (List.map (guarded p.name) natives)
        | Ok (), natives ->
          let got = names (Option.value natives ~default:[]) in
          Error (Messages.engine_names shown (without got p.natives) (without p.natives got))
      in
      Hashtbl.replace engines path (print, r);
      r
  in
  match result with Ok natives -> natives | Error m -> fail m

let () = Engines.link := link
