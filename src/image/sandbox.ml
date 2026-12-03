(* The worker's walls, raised once libvips is loaded and warm, before the first byte of an image is read. A decoder with a
   flaw that a hostile file exploits runs code in this process; the walls leave that code nothing to reach.

   On Linux:
   - limits (setrlimit): its address space (the memory allowed), the size of the shared memory it may grow (the same),
     no core dump (a dump would hold the pixels of someone's photo), a few descriptors;
   - no new privileges, and not dumpable: no setuid program gives it more, no process of the same user reads its memory;
   - Landlock (Linux 5.13 and later): of the files, only the fonts and their configuration, read only;
   - seccomp: a list of the system calls libvips makes once warm; a thread but no process, memory but never executable,
     writes only to its answers and to /dev/null, no socket, no program, no signal to another process. A call outside
     the list fails with EPERM; a call that only an attack makes (execve, ptrace, socket, ...) kills the worker at once.

   On macOS, the Seatbelt of the system, which its own services run in (sandbox_init): a profile that denies every
   operation but reading the fonts and the system's settings (sysctl), and a signal to itself (abort): no other file, no
   network, no program, no process, no signal out, no service of the system (Mach). Its limits: its address space grows
   by the memory allowed at most, no core dump, a few descriptors. The shared memory can't change size at all (see
   libc.ml), and a process of the same user can't read its memory (task_for_pid needs a right macOS gives only to
   debuggers).

   The kernel checks each wall; this code only states them. Numbers: Linux's uapi headers, x86-64 and arm64. *)

open Ffi

(* The system calls, by name: x86-64's number, then arm64's; -1 where the architecture has none. *)
let allowed = [ "read", 0, 63; "readv", 19, 65; "pread64", 17, 67; "lseek", 8, 62; "close", 3, 57; "fstat", 5, 80; "munmap", 11, 215; "mremap", 25, 216; "madvise", 28, 233; "brk", 12, 214; "futex", 202, 98; "futex_waitv", 449, 449; "set_robust_list", 273, 99; "get_robust_list", 274, 100; "rseq", 334, 293; "rt_sigaction", 13, 134; "rt_sigprocmask", 14, 135; "rt_sigreturn", 15, 139; "sigaltstack", 131, 132; "exit", 60, 93; "exit_group", 231, 94; "getpid", 39, 172; "gettid", 186, 178; "getuid", 102, 174; "geteuid", 107, 175; "getgid", 104, 176; "getegid", 108, 177; "getppid", 110, 173; "clock_gettime", 228, 113; "clock_getres", 229, 114; "gettimeofday", 96, 169; "clock_nanosleep", 230, 115; "nanosleep", 35, 101; "sched_yield", 24, 124; "sched_getaffinity", 204, 123; "getrandom", 318, 278; "restart_syscall", 219, 128; "membarrier", 324, 283; "getdents64", 217, 61; "fcntl", 72, 25; "set_tid_address", 218, 96; "prlimit64", 302, 261; "getrlimit", 97, 163; "sysinfo", 99, 179; "uname", 63, 160; "getcpu", 309, 168; "ppoll", 271, 73; "arch_prctl", 158, -1; "mincore", 27, 232; "sched_getparam", 143, 121; "sched_getscheduler", 145, 120 ]

let killed = [ "execve", 59, 221; "execveat", 322, 281; "ptrace", 101, 117; "process_vm_readv", 310, 270; "process_vm_writev", 311, 271; "socket", 41, 198; "socketpair", 53, 199; "connect", 42, 203; "bind", 49, 200; "listen", 50, 201; "accept", 43, 202; "accept4", 288, 242; "sendto", 44, 206; "recvfrom", 45, 207; "sendmsg", 46, 211; "recvmsg", 47, 212; "sendmmsg", 307, 269; "recvmmsg", 299, 243; "mount", 165, 40; "umount2", 166, 39; "pivot_root", 155, 41; "chroot", 161, 51; "setns", 308, 268; "unshare", 272, 97; "bpf", 321, 280; "perf_event_open", 298, 241; "userfaultfd", 323, 282; "io_uring_setup", 425, 425; "io_uring_enter", 426, 426; "io_uring_register", 427, 427; "keyctl", 250, 219; "add_key", 248, 217; "request_key", 249, 218; "init_module", 175, 105; "finit_module", 313, 273; "delete_module", 176, 106; "kexec_load", 246, 104; "kexec_file_load", 320, 294; "open_by_handle_at", 304, 265; "name_to_handle_at", 303, 264; "fanotify_init", 300, 262; "pidfd_open", 434, 434; "pidfd_getfd", 438, 438; "pidfd_send_signal", 424, 424; "kill", 62, 129; "tkill", 200, 130; "fork", 57, -1; "vfork", 58, -1; "personality", 135, 92; "swapon", 167, 224; "swapoff", 168, 225; "reboot", 169, 142; "setuid", 105, 146; "setgid", 106, 144; "setreuid", 113, 145; "setregid", 114, 143; "setresuid", 117, 147; "setresgid", 119, 149; "setgroups", 116, 159; "capset", 126, 91 ]

let checked = [ "clone", 56, 220; "clone3", 435, 435; "mmap", 9, 222; "mprotect", 10, 226; "prctl", 157, 167; "tgkill", 234, 131; "newfstatat", 262, 79; "statx", 332, 291; "openat", 257, 56; "write", 1, 64; "writev", 20, 66; "ftruncate", 77, 46 ]

let number arm (_, x86, a64) = if arm then a64 else x86
let nr arm name l = match List.find_opt (fun (n, _, _) -> n = name) l with Some e -> number arm e | None -> -1

(* BPF: 8 bytes an instruction, code, jump if true, jump if false, constant (linux/filter.h, linux/bpf_common.h). *)
let ld_abs = 0x20 and jeq = 0x15 and jge = 0x35 and jset = 0x45 and ret = 0x06
let ret_kill_process = 0x80000000 and ret_allow = 0x7fff0000
let ret_errno e = 0x00050000 lor e
let eperm = 1 and enosys = 38
let audit_x86_64 = 0xC000003E and audit_aarch64 = 0xC00000B7

(* seccomp_data: nr at 0, arch at 4, the instruction pointer at 8, the arguments from 16, 8 bytes each (low half first). *)
let arg k = 16 + (8 * k)

let insn b code jt jf k =
  Buffer.add_uint16_le b code;
  Buffer.add_uint8 b jt;
  Buffer.add_uint8 b jf;
  Buffer.add_int32_le b (Int32.of_int k)

(* The filter: the architecture checked, then each call; [landlock] says whether openat may go on to Landlock's check. *)
let filter ~arm ~pid ~memfd ~landlock =
  let b = Buffer.create 4096 in
  let i = insn b in
  let allow () = i ret 0 0 ret_allow and deny e = i ret 0 0 (ret_errno e) in
  i ld_abs 0 0 4;
  i jeq 1 0 (if arm then audit_aarch64 else audit_x86_64);
  i ret 0 0 ret_kill_process;
  i ld_abs 0 0 0;
  (* x86-64's x32 calls, numbered from 2^30: none. *)
  if not arm then (i jge 0 1 0x40000000; i ret 0 0 ret_kill_process);
  let reload () = i ld_abs 0 0 0 in
  (* [when_nr n block]: the block, of [size] instructions, for the call n; skipped for the others. *)
  let when_nr n size block = if n >= 0 then (i jeq 0 size n; block (); reload ()) in
  let unless_arg k mask = (* allow when no bit of mask is in argument k, else EPERM *)
    i ld_abs 0 0 (arg k); i jset 1 0 mask; allow (); deny eperm in
  let if_arg k mask = i ld_abs 0 0 (arg k); i jset 0 1 mask; allow (); deny eperm in
  let arg_is k v = i ld_abs 0 0 (arg k); i jeq 0 1 v; allow (); deny eperm in
  (* The most frequent first: futex, read and write, memory. *)
  List.iter (fun name -> let n = nr arm name allowed in if n >= 0 then (i jeq 0 1 n; allow ())) [ "futex"; "read" ];
  let n name = nr arm name checked in
  (* write and writev: the answers (1) and /dev/null (2). *)
  List.iter (fun name ->
      when_nr (n name) 5 (fun () ->
          i ld_abs 0 0 (arg 0); i jeq 2 0 1; i jeq 1 0 2; deny eperm; allow ())) [ "write"; "writev" ];
  (* mmap and mprotect: never PROT_EXEC (4): no code made at run time, every library is loaded already. *)
  List.iter (fun name -> when_nr (n name) 4 (fun () -> unless_arg 2 4)) [ "mmap"; "mprotect" ];
  List.iter (fun (_, x, a) -> let c = if arm then a else x in if c >= 0 && c <> nr arm "futex" allowed && c <> nr arm "read" allowed then (i jeq 0 1 c; allow ())) allowed;
  (* clone: a thread (CLONE_THREAD, 0x10000), never a process; clone3 hides its flags in memory: ENOSYS, and the C library
     falls back to clone. *)
  when_nr (n "clone") 4 (fun () -> if_arg 0 0x10000);
  when_nr (n "clone3") 1 (fun () -> deny enosys);
  (* prctl: a thread's name (PR_SET_NAME 15, PR_GET_NAME 16), a mapping's name (PR_SET_VMA). *)
  when_nr (n "prctl") 6 (fun () ->
      i ld_abs 0 0 (arg 0); i jeq 2 0 15; i jeq 1 0 16; i jeq 0 1 0x53564d41; allow (); deny eperm);
  (* tgkill: to itself only, as abort() does. *)
  when_nr (n "tgkill") 4 (fun () -> arg_is 0 pid);
  (* fstat as the C library makes it: AT_EMPTY_PATH (0x1000), a descriptor, never a path. *)
  when_nr (n "newfstatat") 4 (fun () -> if_arg 3 0x1000);
  when_nr (n "statx") 4 (fun () -> if_arg 2 0x1000);
  (* ftruncate: the shared memory only, to grow it for an answer (RLIMIT_FSIZE bounds it). *)
  when_nr (n "ftruncate") 4 (fun () -> arg_is 0 memfd);
  (* access and faccessat: answered yes without a look, so that nothing is learned of a path, not even that it exists;
     fontconfig asks before it opens a font, and Landlock then refuses what isn't one. *)
  List.iter (fun (x, a) -> let c = if arm then a else x in if c >= 0 then (i jeq 0 1 c; deny 0)) [ 21, -1; 269, 48; 439, 439 ];
  (* openat: Landlock decides, when it is there; else no file at all. *)
  when_nr (n "openat") 1 (fun () -> if landlock then allow () else deny eperm);
  List.iter (fun (_, x, a) -> let c = if arm then a else x in if c >= 0 then (i jeq 0 1 c; i ret 0 0 ret_kill_process)) killed;
  deny eperm;
  Buffer.contents b

(* Landlock: read-only access beneath the folders of fonts; every other right on every other file denied. *)
let landlock_create = 444 and landlock_add = 445 and landlock_restrict = 446
let read_file = 4 and read_dir = 8

let landlock dirs =
  let abi = Libc.syscall landlock_create [ 0; 0; 1 ] in
  if abi < 1 then false
  else begin
    let fs = if abi >= 5 then (1 lsl 16) - 1 else if abi >= 3 then (1 lsl 15) - 1 else if abi >= 2 then (1 lsl 14) - 1 else (1 lsl 13) - 1 in
    (* Signals to processes outside and abstract unix sockets: ABI 6. *)
    let scoped = if abi >= 6 then 3 else 0 in
    let attr = cells 3 in
    set_cell attr 0 fs;
    set_cell attr 1 0;
    set_cell attr 2 scoped;
    let size = if abi >= 6 then 24 else 8 in
    let ruleset = Libc.syscall landlock_create [ attr; size; 0 ] in
    free attr;
    if ruleset < 0 then false
    else begin
      let rule = cells 2 in
      List.iter
        (fun dir ->
           let fd = vcall (Libc.fn "open") ~fixed:2 [ S dir; I (0x200000 lor 0x80000) ] in
           if fd >= 0 then begin
             set_cell rule 0 (read_file lor read_dir);
             set_cell rule 1 fd;
             ignore (Libc.syscall landlock_add [ ruleset; 1; rule; 0 ]);
             Libc.close fd
           end)
        dirs;
      free rule;
      let ok = Libc.syscall landlock_restrict [ ruleset; 0 ] = 0 in
      Libc.close ruleset;
      ok
    end
  end

let font_dirs () =
  let home = match Sys.getenv_opt "HOME" with Some h when h <> "" -> [ h ^ "/.local/share/fonts"; h ^ "/.fonts"; h ^ "/.cache/fontconfig"; h ^ "/.config/fontconfig" ] | _ -> [] in
  [ "/etc/fonts"; "/usr/share/fonts"; "/usr/local/share/fonts"; "/var/cache/fontconfig"; "/usr/share/fontconfig";
    "/sys/devices/system/cpu" ] @ home

(* What the worker runs under, for Stats: "seccomp+landlock", "seccomp". *)
let level = ref "none"

let pr_set_no_new_privs = 38 and pr_set_dumpable = 4 and pr_set_seccomp = 22 and seccomp_mode_filter = 2

(* macOS: the folders of fonts that fontconfig reads (its default configuration on macOS, and Homebrew's), and the caches
   and settings of the user's; then their parents, whose metadata only is read when a path is made canonical. A HOME with
   a quote, a backslash or a control character is left out rather than written into the profile. *)
let mac_font_dirs () =
  let plain h = h <> "" && h.[0] = '/' && String.for_all (fun c -> c >= ' ' && c <> '"' && c <> '\\' && c <> '\127') h in
  let home = match Sys.getenv_opt "HOME" with
    | Some h when plain h -> [ h ^ "/Library/Fonts"; h ^ "/.cache/fontconfig"; h ^ "/.config/fontconfig"; h ^ "/.fontconfig"; h ^ "/.local/share/fonts"; h ^ "/.fonts" ]
    | _ -> [] in
  [ "/System/Library/Fonts"; "/Library/Fonts"; "/usr/local/etc/fonts"; "/usr/local/share/fontconfig"; "/usr/local/share/fonts";
    "/usr/local/var/cache/fontconfig"; "/opt/homebrew/etc/fonts"; "/opt/homebrew/share/fontconfig"; "/opt/homebrew/share/fonts";
    "/opt/homebrew/var/cache/fontconfig" ] @ home

let parents dirs =
  let rec up d acc = let p = Filename.dirname d in if p = d then acc else up p (if List.mem p acc then acc else p :: acc) in
  List.fold_left (fun acc d -> up d acc) [] dirs

(* The profile, in the Scheme of Seatbelt (SBPL): what isn't allowed is denied. *)
let seatbelt dirs =
  let quoted f d = Printf.sprintf "(%s \"%s\")" f d in
  String.concat "\n"
    [ "(version 1)"; "(deny default)"; "(allow sysctl-read)"; "(allow signal (target self))";
      "(allow file-read* " ^ String.concat " " (List.map (quoted "subpath") dirs) ^ ")";
      "(allow file-read-metadata " ^ String.concat " " (List.map (quoted "literal") (parents dirs)) ^ ")" ]

(* proc_pidinfo(pid, PROC_PIDTASKINFO, 0, buffer, sizeof (struct proc_taskinfo)): its first word, the size of the address
   space, which RLIMIT_AS bounds on macOS (the kernel's vm_map size). *)
let address_space () =
  let info = cells 12 in
  let n = int32 (Int64.of_int (c5 (Libc.fn "proc_pidinfo") (Libc.getpid ()) 4 0 info 96)) in
  let size = cell info 0 in
  free info;
  if n = 96 && size > 0 then Some size else None

let enter_macos ~memory =
  let limit which v = if not (Libc.set_limit which v v) then failwith (Printf.sprintf "setrlimit %d: errno %d" which (Libc.errno ())) in
  try
    (* What is mapped already, libvips and the shared memory included, then the memory allowed: macOS counts every
       mapping, those of the system's shared libraries too, so a limit of the memory alone could not even be set. *)
    (match address_space () with
     | Some size -> limit (Libc.rlimit_as ()) (size + memory)
     | None -> failwith "proc_pidinfo gave no size of the address space");
    limit Libc.rlimit_core 0;
    limit (Libc.rlimit_nofile ()) 64;
    let profile = strdup (seatbelt (mac_font_dirs ())) in
    let error = cells 1 in
    let r = int32 (Int64.of_int (c3 (Libc.fn "sandbox_init") profile 0 error)) in
    free profile;
    let message = if cell error 0 <> 0 then cstring (cell error 0) else "" in
    if cell error 0 <> 0 then ignore (c1 (Libc.fn "sandbox_free_error") (cell error 0));
    free error;
    if r <> 0 then failwith ("Seatbelt refused its profile: " ^ message);
    level := "seatbelt";
    Ok ()
  with Failure m -> Error m

let enter ~memfd ~memory =
  if !Libc.macos then enter_macos ~memory
  else
  (* The machine, from uname(2): its fifth field of 65 bytes, "x86_64" or "aarch64". *)
  let arm =
    let buf = cells 50 in
    ignore (c1 (Libc.fn "uname") buf);
    let m = cstring (buf + (65 * 4)) in
    free buf;
    if m = "aarch64" then Some true else if m = "x86_64" then Some false else None
  in
  match arm with
  | None -> Error "no sandbox for this processor: std/image runs on x86-64 and arm64 Linux, and on macOS"
  | Some arm ->
    let limit which v = if not (Libc.set_limit which v v) then failwith "setrlimit" in
    (try
       limit (Libc.rlimit_as ()) memory;
       limit Libc.rlimit_fsize memory;
       limit Libc.rlimit_core 0;
       limit (Libc.rlimit_nofile ()) 64;
       if Libc.prctl pr_set_no_new_privs 1 0 <> 0 then failwith "no_new_privs";
       ignore (Libc.prctl pr_set_dumpable 0 0);
       let landlock = landlock (font_dirs ()) in
       let prog = filter ~arm ~pid:(Libc.getpid ()) ~memfd ~landlock in
       let code = strdup prog in
       let fprog = cells 2 in
       set_cell fprog 0 (String.length prog / 8);
       set_cell fprog 1 code;
       let r =
         if Sys.getenv_opt "CESIA_SANDBOX_LOG" = Some "1" then
           (* seccomp(SECCOMP_SET_MODE_FILTER, SECCOMP_FILTER_FLAG_LOG, prog): every refused call in the kernel's log. *)
           Libc.syscall (if arm then 277 else 317) [ 1; 2; fprog ]
         else Libc.prctl pr_set_seccomp seccomp_mode_filter fprog
       in
       if r <> 0 then failwith (Printf.sprintf "seccomp refused (errno %d)" (Libc.errno ()));
       level := if landlock then "seccomp+landlock" else "seccomp";
       Ok ()
     with Failure m -> Error m)
