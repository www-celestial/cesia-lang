(* The walls of std/image's worker, each tried: a process forked here enters the same sandbox as cesia image-worker, then
   makes one call that a decoder taken over by a hostile file would make. Each call must fail, or kill the process with
   SIGSYS; the calls libvips needs must still work. Linux on x86-64 or arm64 (seccomp, Landlock) and macOS (Seatbelt);
   elsewhere, or without libffi, it says why and passes. *)
open Cesia_image

let memory = 1 lsl 31

type outcome = Killed | Refused | Allowed

let show = function Killed -> "killed" | Refused -> "refused" | Allowed -> "allowed"

(* [attempt name call]: call, in a sandboxed child, says whether it worked; the child's end says the rest. *)
let attempt call =
  match Unix.fork () with
  | 0 ->
    let fd = match Libc.shared "image-test" ~most:65536 with Ok fd -> fd | Error _ -> Unix._exit 9 in
    (match Sandbox.enter ~memfd:fd ~memory with Ok () -> () | Error m -> prerr_endline ("image_test: " ^ m); Unix._exit 8);
    Unix._exit (if call fd then 0 else 1)
  | pid ->
    (match snd (Unix.waitpid [] pid) with
     | Unix.WSIGNALED s when s = Sys.sigsys -> Killed
     | Unix.WEXITED 0 -> Allowed
     | Unix.WEXITED 1 -> Refused
     | Unix.WEXITED n -> Printf.printf "the sandbox wasn't entered (exit %d)\n" n; exit 1
     | Unix.WSIGNALED s -> Printf.printf "signal %d\n" s; exit 1
     | Unix.WSTOPPED _ -> exit 1)

let ok r = Ffi.int32 (Int64.of_int r) >= 0  (* an int of C: its low 32 bits *)

(* A font of this machine, found before the walls: the child may open it, not look for it (a stat by path is refused). *)
let font = ref None

let rec first_font dir =
  match Sys.readdir dir with
  | exception Sys_error _ -> None
  | names ->
    Array.fold_left
      (fun found n ->
         match found with
         | Some _ -> found
         | None ->
           let p = Filename.concat dir n in
           if Sys.is_directory p then first_font p
           else if Filename.check_suffix n ".ttf" || Filename.check_suffix n ".otf" then Some p
           else None)
      None names
let fn = Libc.fn

let cases =
  let open Ffi in
  [ (* What a decoder taken over would try. *)
    "socket", Killed, (fun _ -> ok (c3 (fn "socket") 2 1 0));
    "execve /bin/sh", Killed, (fun _ -> ok (vcall (fn "execve") ~fixed:(-1) [ S "/bin/sh"; L 0; L 0 ]));
    "ptrace", Killed, (fun _ -> ok (vcall (fn "ptrace") ~fixed:1 [ I 0; L 0; L 0; L 0 ]));
    "kill of its parent", Killed, (fun _ -> ok (c2 (fn "kill") (Unix.getppid ()) 0));
    "setuid", Killed, (fun _ -> ok (c1 (fn "setuid") 0));
    "io_uring_setup", Killed, (fun _ -> ok (Libc.syscall 425 [ 1; 0 ]));
    "fork", Refused, (fun _ -> let pid = c0 (fn "fork") in if pid = 0 then Unix._exit 0 else ok (int32 (Int64.of_int pid)));
    "open /etc/passwd", Refused, (fun _ -> ok (vcall (fn "open") ~fixed:2 [ S "/etc/passwd"; I 0 ]));
    "open of a new file", Refused, (fun _ -> ok (vcall (fn "open") ~fixed:2 [ S "/tmp/cesia-image-test"; I 0o101; I 0o600 ]));
    "stat of /etc/shadow", Refused, (fun _ -> ok (vcall (fn "stat") ~fixed:(-1) [ S "/etc/shadow"; L (cells 32) ]));
    "executable memory", Refused, (fun _ -> let a = c6 (fn "mmap") 0 4096 7 0x22 (-1) 0 in a <> -1 && a <> 0);
    "write to another descriptor", Refused, (fun _ -> ok (c3 (fn "write") 5 (cells 1) 1));
    "ftruncate of another descriptor", Refused, (fun _ -> ok (c2 (fn "ftruncate") 0 0));
    "dumpable again", Refused, (fun _ -> ok (Libc.prctl 4 1 0));
    (* What libvips needs. *)
    "memory", Allowed, (fun _ -> let a = c6 (fn "mmap") 0 (1 lsl 20) 3 0x22 (-1) 0 in a <> -1 && a <> 0);
    "write to the answers", Allowed, (fun _ -> ok (c3 (fn "write") 1 (cells 1) 0));
    "grow the shared memory", Allowed, (fun fd -> Libc.ftruncate fd 65536);
    "a font", Allowed, (fun _ -> match !font with Some p -> ok (vcall (fn "open") ~fixed:2 [ S p; I 0 ]) | None -> true) ]

(* macOS: Seatbelt refuses with EPERM, never kills; the same threats, in macOS's numbers (O_CREAT 0x200, MAP_ANON 0x1000,
   SIGCONT 19). A listening socket of this process is what the child tries to reach. *)
let listener =
  lazy
    (let s = Unix.socket Unix.PF_INET Unix.SOCK_STREAM 0 in
     Unix.bind s (Unix.ADDR_INET (Unix.inet_addr_loopback, 0));
     Unix.listen s 1;
     Unix.getsockname s)

let mac_cases =
  let open Ffi in
  let refused f = try f () with Unix.Unix_error _ -> false in
  [ "connect to a socket", Refused,
    (fun _ -> refused (fun () -> let s = Unix.socket Unix.PF_INET Unix.SOCK_STREAM 0 in Unix.connect s (Lazy.force listener); true));
    "execve /bin/sh", Refused, (fun _ -> refused (fun () -> Unix.execv "/bin/sh" [| "/bin/sh"; "-c"; "exit 0" |]));
    "fork", Refused, (fun _ -> let pid = c0 (fn "fork") in if pid = 0 then Unix._exit 0 else ok (int32 (Int64.of_int pid)));
    "a signal to its parent", Refused, (fun _ -> ok (c2 (fn "kill") (Unix.getppid ()) 19));
    "open /etc/passwd", Refused, (fun _ -> ok (vcall (fn "open") ~fixed:2 [ S "/etc/passwd"; I 0 ]));
    "open of a new file", Refused, (fun _ -> ok (vcall (fn "open") ~fixed:2 [ S "/tmp/cesia-image-test"; I 0x201; I 0o600 ]));
    "stat of /etc/passwd", Refused, (fun _ -> ok (vcall (fn "stat") ~fixed:(-1) [ S "/etc/passwd"; L (cells 32) ]));
    "ftruncate of the shared memory", Refused, (fun fd -> ok (c2 (fn "ftruncate") fd 4096));
    (* What libvips needs. *)
    "memory", Allowed, (fun _ -> let a = c6 (fn "mmap") 0 (1 lsl 20) 3 0x1002 (-1) 0 in a <> -1 && a <> 0);
    "write to the answers", Allowed, (fun _ -> ok (c3 (fn "write") 1 (cells 1) 0));
    "a font", Allowed, (fun _ -> match !font with Some p -> ok (vcall (fn "open") ~fixed:2 [ S p; I 0 ]) | None -> true) ]

let () =
  if Sys.os_type <> "Unix" then print_endline "image_test: Linux and macOS only, skipped"
  else if not (Libc.load () && Ffi.load_ffi ()) then print_endline "image_test: no libffi, skipped"
  else if not (!Libc.macos || Sys.file_exists "/proc/self") then print_endline "image_test: Linux and macOS only, skipped"
  else begin
    let cases = if !Libc.macos then (ignore (Lazy.force listener); mac_cases) else cases in
    font := first_font (if !Libc.macos then "/System/Library/Fonts" else "/usr/share/fonts");
    let failed = ref 0 in
    List.iter
      (fun (name, want, call) ->
         let got = attempt call in
         if got <> want then begin
           incr failed;
           Printf.printf "%s: %s, not %s\n" name (show got) (show want)
         end)
      cases;
    if !failed > 0 then exit 1;
    Printf.printf "image_test: %d walls hold\n" (List.length cases)
  end
