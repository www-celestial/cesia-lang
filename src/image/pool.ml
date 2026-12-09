(* The parent's side of std/image: the natives of the module vips, a pool of workers, and the first bytes that name a
   format. The parent never loads libvips and never decodes: it copies the sources into the shared memory of a worker,
   sends the program, and waits for the answer in the fiber, so that the other fibers (the requests of a server) run
   meanwhile. It trusts nothing the worker answers: a worker is where untrusted bytes are decoded. *)

open Cesia
open Types

(* The first bytes of each format: what a file is, from its bytes, never from its name or from what a client says. *)
let sniff s =
  let n = String.length s in
  let at k p = n >= k + String.length p && String.sub s k (String.length p) = p in
  let brand () =
    (* ISO BMFF (HEIF, AVIF): a box ftyp, its major brand, then the compatible ones. *)
    if not (at 4 "ftyp") then None
    else begin
      let size = if n >= 4 then Int32.to_int (String.get_int32_be s 0) land 0xFFFFFFFF else 0 in
      let size = min size (min n 4096) in
      let brands = List.init (max 0 ((size - 16) / 4)) (fun k -> String.sub s (16 + (4 * k)) 4) in
      let all = (if n >= 12 then [ String.sub s 8 4 ] else []) @ brands in
      if List.exists (fun b -> b = "avif" || b = "avis") all then Some "avif"
      else if List.exists (fun b -> List.mem b [ "heic"; "heix"; "hevc"; "hevx"; "heim"; "heis"; "mif1"; "msf1" ]) all then Some "heic"
      else None
    end
  in
  if at 0 "\xFF\xD8\xFF" then Some "jpeg"
  else if at 0 "\x89PNG\r\n\x1A\n" then Some "png"
  else if at 0 "GIF87a" || at 0 "GIF89a" then Some "gif"
  else if at 0 "RIFF" && at 8 "WEBP" then Some "webp"
  else if at 0 "\xFF\x0A" || at 0 "\x00\x00\x00\x0CJXL \r\n\x87\n" then Some "jxl"
  else if at 0 "II*\x00" || at 0 "MM\x00*" || at 0 "II+\x00" || at 0 "MM\x00+" then Some "tiff"
  else
    match brand () with
    | Some f -> Some f
    | None ->
      (* SVG is text: an <svg element near the start, after an optional XML declaration, comments or a doctype. *)
      let head = String.sub s 0 (min n 4096) in
      let rec find k = k + 4 <= String.length head && (String.sub head k 4 = "<svg" || find (k + 1)) in
      let starts = let t = String.trim head in String.length t > 0 && (t.[0] = '<' || (String.length t >= 3 && String.sub t 0 3 = "\xEF\xBB\xBF")) in
      if starts && find 0 then Some "svg" else None

(* Settings: workers at most, libvips' threads in each, memory of each (bytes, address space). *)
let cores = try max 1 (Domain.recommended_domain_count ()) with _ -> 1
let most_workers = ref (max 1 (min 4 (cores / 2)))
let threads = ref (max 1 (cores / !most_workers))
let memory = ref (1 lsl 31)
let pixels = ref 100_000_000
let seconds = ref 30.

type worker = {
  pid : int;
  input : Unix.file_descr;
  output : Unix.file_descr;
  memfd : int;
  mutable map : int;
  mutable map_size : int;
  mutable size : int;
  mutable busy : bool;
  mutable dead : bool;
  mutable served : int;
}

let workers : worker list ref = ref []
let waiting : (unit -> unit) Queue.t = Queue.create ()
let served = ref 0
let restarts = ref 0
let version = ref ""
let sandbox = ref ""

let fault w code message =
  Value.err w (Trie.record (Trie.names [| "Kind"; "Code"; "Message" |]) [| Text "image"; Text code; Text message |])

exception Failed of string * string

let worker_exe () = Sys.executable_name
let mib = 1 lsl 20

let kill w =
  if not w.dead then begin
    w.dead <- true;
    (try Unix.kill w.pid Sys.sigkill with Unix.Unix_error _ -> ())
  end

(* A worker gone: its pipes closed, its memory unmapped, the process reaped. *)
let bury poll w =
  kill w;
  (try Cesia_sys.Poll.forget poll w.input with _ -> ());
  (try Cesia_sys.Poll.forget poll w.output with _ -> ());
  (try Unix.close w.input with Unix.Unix_error _ -> ());
  (try Unix.close w.output with Unix.Unix_error _ -> ());
  if w.map <> 0 then Libc.munmap w.map w.map_size;
  w.map <- 0;
  Libc.close w.memfd;
  (try ignore (Unix.waitpid [ Unix.WNOHANG ] w.pid) with Unix.Unix_error _ -> ());
  workers := List.filter (fun x -> x != w) !workers

(* Reads exactly n bytes, the fiber waiting while the worker works. *)
let read_exact poll ctx fd n =
  let b = Bytes.create n in
  let rec go at =
    if at < n then
      match Unix.read fd b at (n - at) with
      | 0 -> raise End_of_file
      | k -> go (at + k)
      | exception Unix.Unix_error (e, _, _) when Cesia_sys.Fs.retry e ->
        Cesia_sys.Poll.read_ready poll ctx fd;
        go at
  in
  go 0;
  Bytes.unsafe_to_string b

let write_all poll ctx fd s =
  let rec go at =
    if at < String.length s then
      match Unix.write_substring fd s at (String.length s - at) with
      | k -> go (at + k)
      | exception Unix.Unix_error (e, _, _) when Cesia_sys.Fs.retry e ->
        Cesia_sys.Poll.write_ready poll ctx fd;
        go at
  in
  go 0

let read_answer poll ctx w =
  let head = read_exact poll ctx w.output 4 in
  let n = Int32.to_int (String.get_int32_le head 0) land 0xFFFFFFFF in
  if n > Wire.most then raise (Wire.Bad "an answer too long");
  Wire.values (read_exact poll ctx w.output n)

(* The environment of a worker: nothing of the parent's (no secret of an app's settings), C's own locale, two arenas of
   malloc instead of one per thread (libvips' threads would keep memory each), images in memory, never in a file. *)
let environment () =
  let pass name = match Sys.getenv_opt name with Some v when v <> "" -> [ name ^ "=" ^ v ] | _ -> [] in
  Array.of_list
    ([ "LC_ALL=C"; "MALLOC_ARENA_MAX=2"; "VIPSHOME=/nonexistent/cesia-image"; Printf.sprintf "VIPS_DISC_THRESHOLD=%d" (!memory * 2); "VIPS_WARNING=0" ]
     (* macOS: Pango's fonts from fontconfig, files the walls let it read, as on Linux, rather than CoreText's, which asks
        a service of the system that the walls close. *)
     @ (if !Libc.macos then [ "PANGOCAIRO_BACKEND=fontconfig" ] else [])
     (* HOME for the fonts of the user, which fontconfig reads; CESIA_SANDBOX_LOG=1 logs each call the sandbox refuses. *)
     @ pass "HOME" @ pass "CESIA_SANDBOX_LOG")

(* How a worker ended, from its status. *)
let ended = function
  | Unix.WSIGNALED s when s = Sys.sigsys -> "the sandbox stopped a system call it doesn't allow"
  | Unix.WSIGNALED s when s = Sys.sigxfsz -> "its answer passed the memory allowed"
  | Unix.WSIGNALED s when s = Sys.sigsegv -> "SIGSEGV"
  | Unix.WSIGNALED s when s = Sys.sigabrt -> "SIGABRT"
  | Unix.WSIGNALED s -> Printf.sprintf "signal %d" s
  | Unix.WEXITED c -> Printf.sprintf "exit %d" c
  | Unix.WSTOPPED s -> Printf.sprintf "stopped %d" s

(* Windows has neither walls the worker could raise: std/image says so at its first image, as an Err. *)
let no_sandbox = "std/image decodes in a worker walled in by the sandbox of Linux (seccomp, Landlock) or of macOS (Seatbelt): Windows has none of them yet"

let spawn poll ctx =
  if Sys.win32 then raise (Failed ("library", no_sandbox));
  if not (Libc.load ()) then raise (Failed ("library", "no C library"));
  if not (Ffi.load_ffi ()) then raise (Failed ("library", "no libffi, which std/image calls libvips through"));
  let fd = match Libc.shared "cesia-image" ~most:!memory with Ok fd -> fd | Error m -> raise (Failed ("library", m)) in
  let size = 4 * mib in
  if not (Libc.grow fd size) then (Libc.close fd; raise (Failed ("memory", "no shared memory")));
  let map = match Libc.mmap fd size with Some a -> a | None -> Libc.close fd; raise (Failed ("memory", "no shared memory")) in
  let in_r, in_w = Unix.pipe ~cloexec:true () and out_r, out_w = Unix.pipe ~cloexec:true () in
  let null = Unix.openfile "/dev/null" [ Unix.O_WRONLY; Unix.O_CLOEXEC ] 0 in
  Libc.set_cloexec fd false;
  let exe = worker_exe () in
  let argv = [| exe; "image-worker"; string_of_int fd; string_of_int !threads; string_of_int !memory |] in
  let pid =
    Fun.protect
      ~finally:(fun () -> Libc.set_cloexec fd true; Unix.close in_r; Unix.close out_w; Unix.close null)
      (fun () -> Unix.create_process_env exe argv (environment ()) in_r out_w null)
  in
  let w = { pid; input = in_w; output = out_r; memfd = fd; map; map_size = size; size; busy = true; dead = false; served = 0 } in
  Cesia_sys.Poll.watch poll in_w;
  Cesia_sys.Poll.watch poll out_r;
  workers := w :: !workers;
  match read_answer poll ctx w with
  | [ Wire.Bool true; Wire.Text "ready"; Wire.Text v; Wire.Text level ] -> version := v; sandbox := level; w
  | Wire.Bool false :: Wire.Text code :: Wire.Text m :: _ -> bury poll w; raise (Failed (code, m))
  | _ -> bury poll w; raise (Failed ("library", "the worker gave no answer"))
  | exception Wire.Bad _ -> bury poll w; raise (Failed ("library", "the worker gave no answer"))
  | exception End_of_file ->
    let status = (try snd (Unix.waitpid [] w.pid) with Unix.Unix_error _ -> Unix.WEXITED 0) in
    bury poll w;
    raise (Failed ("library", "the worker stopped at its start (" ^ ended status ^ "): cesia image-worker needs the plugin cesia_image.cmxs and libvips 8.15 or later"))

(* A free worker: one idle, a new one while there are fewer than allowed, or the fiber waits for one to be given back. *)
let rec take poll ctx =
  match List.find_opt (fun w -> not w.busy && not w.dead) !workers with
  | Some w -> w.busy <- true; w
  | None ->
    if List.length !workers < !most_workers then spawn poll ctx
    else begin
      Fiber.suspend ctx (fun resume -> Queue.push resume waiting);
      take poll ctx
    end

let give poll w =
  w.busy <- false;
  (* A worker that grew its memory for a large image is let go: its successor starts lean. *)
  if w.size > 64 * mib then bury poll w;
  match Queue.take_opt waiting with Some resume -> resume () | None -> ()

(* The shared memory of [w], at least [need] bytes, grown by whole MiB. *)
let ensure w need =
  if need > w.size then begin
    let size = (need + mib - 1) land lnot (mib - 1) in
    if not (Libc.grow w.memfd size) then raise (Failed ("memory", "the shared memory can't grow"));
    w.size <- size
  end;
  if need > w.map_size then begin
    Libc.munmap w.map w.map_size;
    w.map <- 0;
    let size = max need w.size in
    match Libc.mmap w.memfd size with
    | Some a -> w.map <- a; w.map_size <- size
    | None -> raise (Failed ("memory", "the shared memory can't be mapped"))
  end

(* Bytes the worker put in the shared memory: checked against its real size, which no one can shrink (a seal). *)
let take_bytes w at n =
  if at < 0 || n < 0 || at > !memory * 4 || n > !memory * 4 then raise (Wire.Bad "bytes outside the shared memory");
  let real = Libc.size_of w.memfd in
  if at + n > real then raise (Wire.Bad "bytes outside the shared memory");
  (* What the worker grew it to: its real size, on Linux; on macOS, where it is as large as it may be from the start, the
     end of the answer. *)
  w.size <- max w.size (if !Libc.macos then at + n else real);
  if at + n > w.map_size then ensure w (at + n);
  Ffi.bytes_at (w.map + at) n

let of_wire = function
  | Wire.Int n -> Int n
  | Wire.Float x -> Float x
  | Wire.Text s -> Text s
  | Wire.Bool b -> Value.of_bool b
  | Wire.None -> Missing

(* [n] pairs of text keys and values, as a map. *)
let rec pairs n acc = function
  | rest when n = 0 -> Trie.of_items (Array.of_list (List.rev acc)), rest
  | Wire.Text k :: v :: rest -> pairs (n - 1) (of_wire v :: Text k :: acc) rest
  | _ -> raise (Wire.Bad "a field without its value")

let rec all_pairs acc = function
  | [] -> Trie.of_items (Array.of_list (List.rev acc))
  | Wire.Text k :: v :: rest -> all_pairs (of_wire v :: Text k :: acc) rest
  | _ -> raise (Wire.Bad "a field without its value")

(* The answer as a Cesia value: the bytes of a file, a map of fields, pixels, or a text. *)
let value_of w = function
  | [ Wire.Text "bytes"; Wire.Int at; Wire.Int n ] -> Text (take_bytes w at n)
  | Wire.Text "info" :: rest -> all_pairs [] rest
  | Wire.Text "metadata" :: Wire.Text "Exif" :: Wire.Int n :: rest ->
    let exif, rest = pairs n [] rest in
    (match rest with
     | Wire.Text "Gps" :: Wire.Int g :: rest ->
       let gps, rest = pairs g [] rest in
       (match rest with
        | Wire.Text "Comments" :: Wire.Int c :: rest ->
          let comments, rest = pairs c [] rest in
          let more = all_pairs [] rest in
          let keys = [| Text "Exif"; exif; Text "Gps"; (if g = 0 then Missing else gps); Text "Comments"; comments |] in
          Trie.of_items (Array.append keys (Trie.items more))
        | _ -> raise (Wire.Bad "metadata without comments"))
     | _ -> raise (Wire.Bad "metadata without GPS"))
  | [ Wire.Text "pixels"; Wire.Int at; Wire.Int n; Wire.Int wd; Wire.Int h; Wire.Int b ] ->
    Trie.record (Trie.names [| "Width"; "Height"; "Bands"; "Bytes" |]) [| Int wd; Int h; Int b; Text (take_bytes w at n) |]
  | [ Wire.Text "text"; Wire.Text t ] -> Text t
  | _ -> raise (Wire.Bad "an answer of an unknown shape")

let to_wire ctx (v : t) =
  match v with
  | Int n -> Wire.Int n
  | Float x -> Wire.Float x
  | Text s -> Wire.Text s
  | True -> Wire.Bool true
  | False -> Wire.Bool false
  | Missing -> Wire.None
  | v -> Runtime.fail ctx Type (Messages.plain ("vips.Run takes numbers, texts, true, false and missing, not " ^ Value.describe v ^ "."))

let list_items ctx (v : t) =
  match v with
  | Array x -> Array.init (x.rows * x.cols) (Value.elt x)
  | v -> Runtime.fail ctx Type (Messages.plain ("vips.Run takes lists, not " ^ Value.describe v ^ "."))

(* vips.Run(sources, program, seconds): the program run by a worker on the sources, texts of bytes. *)
let run poll ctx (a : t array) : t =
  let sources = Array.map (fun v -> Native.text_arg ctx "Run" v) (list_items ctx a.(0)) in
  let program = Array.to_list (Array.map (to_wire ctx) (list_items ctx a.(1))) in
  let seconds = match a.(2) with Int n -> float_of_int n | Float x -> x | _ -> !seconds in
  if Array.length sources > 64 then Runtime.fail ctx Type (Messages.plain "vips.Run takes at most 64 sources.");
  match take poll ctx with
  | exception Failed (code, m) -> fault ctx.w code m
  | exception Ffi.Missing_symbol name -> fault ctx.w "library" ("the C library lacks " ^ name)
  | w ->
    let timed_out = ref false in
    let cancel = Cesia_sys.Poll.timer poll seconds (fun () -> timed_out := true; kill w) in
    let finish () = cancel (); w.served <- w.served + 1; incr served in
    (try
       let total = Array.fold_left (fun t s -> t + ((String.length s + 63) land lnot 63)) 0 sources in
       ensure w (max total 1);
       let at = ref 0 in
       let table =
         List.concat_map
           (fun s ->
              let off = !at in
              Ffi.copy_in (w.map + off) s;
              at := off + ((String.length s + 63) land lnot 63);
              [ Wire.Int off; Wire.Int (String.length s) ])
           (Array.to_list sources)
       in
       let head = Wire.Int w.size :: Wire.Int !pixels :: Wire.Int (Array.length sources) :: table in
       write_all poll ctx w.input (Wire.message (head @ program));
       let answer = read_answer poll ctx w in
       finish ();
       let result =
         match answer with
         | Wire.Bool true :: rest -> Value.ok ctx.w (value_of w rest)
         | [ Wire.Bool false; Wire.Text code; Wire.Text m ] -> fault ctx.w code m
         | _ -> raise (Wire.Bad "an answer of an unknown shape")
       in
       give poll w;
       result
     with
     | End_of_file | Unix.Unix_error ((Unix.EPIPE | Unix.ECONNRESET), _, _) ->
       finish ();
       let status = (try snd (Unix.waitpid [] w.pid) with Unix.Unix_error _ -> Unix.WEXITED 0) in
       bury poll w;
       incr restarts;
       give poll w;
       if !timed_out then fault ctx.w "time" (Printf.sprintf "The image took more than %g seconds: its worker was stopped." seconds)
       else
         fault ctx.w "crash" ("The worker that decoded the image stopped (" ^ ended status ^ "), as a damaged file or one past the memory allowed can make it.")
     | Wire.Bad m ->
       finish ();
       bury poll w;
       incr restarts;
       give poll w;
       fault ctx.w "crash" ("The worker answered nonsense (" ^ m ^ "): it was stopped.")
     | Failed (code, m) ->
       finish ();
       bury poll w;
       give poll w;
       fault ctx.w code m)

let setup poll ctx (a : t array) : t =
  let int name v lo hi =
    match v with
    | Missing -> None
    | Int n when n >= lo && n <= hi -> Some n
    | v -> Runtime.fail ctx Type (Messages.plain (Printf.sprintf "image.Setup: %s is a number from %d to %d, not %s." name lo hi (Value.describe v)))
  in
  Option.iter (fun n -> most_workers := n) (int "workers" a.(0) 1 256);
  Option.iter (fun n -> threads := n) (int "threads" a.(1) 1 256);
  Option.iter (fun n -> memory := n) (int "memory" a.(2) (64 * mib) max_int);
  Option.iter (fun n -> pixels := n) (int "pixels" a.(3) 1 max_int);
  (match a.(4) with
   | Missing -> ()
   | Int n when n > 0 -> seconds := float_of_int n
   | Float x when x > 0. && Float.is_finite x -> seconds := x
   | v -> Runtime.fail ctx Type (Messages.plain ("image.Setup: seconds is a number above 0, not " ^ Value.describe v ^ ".")));
  (* Idle workers started with the old settings stop; busy ones finish their image first. *)
  List.iter (fun w -> if not w.busy then bury poll w) !workers;
  Value.ok ctx.w Missing

let stats _poll ctx (_ : t array) : t =
  ignore ctx;
  Trie.record
    (Trie.names [| "Workers"; "Busy"; "Waiting"; "Served"; "Restarts"; "Library"; "Sandbox" |])
    [| Int (List.length !workers); Int (List.length (List.filter (fun w -> w.busy) !workers)); Int (Queue.length waiting);
       Int !served; Int !restarts; (if !version = "" then Missing else Text ("libvips " ^ !version));
       (if !sandbox = "" then Missing else Text !sandbox) |]

let sniff_native _poll ctx (a : t array) : t =
  match sniff (Native.text_arg ctx "Sniff" a.(0)) with Some f -> Text f | None -> Missing

(* A test ended, its fibers with it: the fibers waiting for a worker are forgotten. *)
let reset () = Queue.clear waiting

let natives = [ "Sniff", sniff_native; "Run", run; "Setup", setup; "Stats", stats ]
