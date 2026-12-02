(* The few calls of the C library that OCaml's Unix lacks: shared memory (memfd, mmap), seals, closing every descriptor
   but some, limits, and the system calls of the sandbox. Linux first; macOS has no memfd: see [shared]. *)

open Ffi

let handle = ref 0
let fns : (string, int) Hashtbl.t = Hashtbl.create 32

let load () =
  if !handle = 0 then begin
    handle :=
      List.fold_left (fun h name -> if h <> 0 then h else dlopen name) 0
        [ "libc.so.6"; "libc.so"; "/usr/lib/libSystem.B.dylib"; "libSystem.B.dylib" ];
    if !handle <> 0 then memcpy := sym !handle "memcpy"
  end;
  !handle <> 0

let fn s =
  match Hashtbl.find_opt fns s with
  | Some a -> a
  | None -> let a = sym !handle s in Hashtbl.replace fns s a; a

let has s = !handle <> 0 && (Hashtbl.mem fns s || dlsym !handle s <> 0)
let errno () = Int64.to_int (peek (c0 (fn "__errno_location")) 4)

(* Linux's numbers: they are the same on x86-64 and arm64 for these. *)
let mfd_cloexec = 1 and mfd_allow_sealing = 2
let f_getfd = 1 and f_setfd = 2 and fd_cloexec = 1
let f_add_seals = 1033 and f_seal_seal = 1 and f_seal_shrink = 2
let prot_read = 1 and prot_write = 2 and map_shared = 1 and map_failed = -1

(* A memfd: anonymous memory with a descriptor, which a child inherits and maps. Sealed against shrinking, so that neither
   side can cut the memory under the other's reads (a read past its end would be a SIGBUS). *)
let memfd name =
  let fd = int32 (Int64.of_int (t2 (fn "memfd_create") name (mfd_cloexec lor mfd_allow_sealing))) in
  if fd < 0 then Error (Printf.sprintf "memfd_create: errno %d" (errno ()))
  else begin
    ignore (vcall (fn "fcntl") ~fixed:2 [ I fd; I f_add_seals; I (f_seal_shrink lor f_seal_seal) ]);
    Ok fd
  end

let set_cloexec fd on = ignore (vcall (fn "fcntl") ~fixed:2 [ I fd; I f_setfd; I (if on then fd_cloexec else 0) ])
let ftruncate fd size = int32 (Int64.of_int (c2 (fn "ftruncate") fd size)) = 0
let size_of fd = c3 (fn "lseek") fd 0 2  (* SEEK_END *)
let close fd = ignore (c1 (fn "close") fd)

let mmap fd size =
  let a = c6 (fn "mmap") 0 size (prot_read lor prot_write) map_shared fd 0 in
  if a = map_failed || a = 0 then None else Some a

let munmap a size = ignore (c2 (fn "munmap") a size)

(* close_range(first, last, 0): every descriptor from first to last closed. *)
let close_range first last = ignore (c3 (fn "close_range") first last 0)

(* getrlimit/setrlimit, struct rlimit = two 64-bit words. *)
let rlimit_cpu = 0 and rlimit_fsize = 1 and rlimit_data = 2 and rlimit_core = 4 and rlimit_nofile = 7 and rlimit_as = 9

let set_limit which soft hard =
  let p = cells 2 in
  set_cell p 0 soft;
  set_cell p 1 hard;
  let r = int32 (Int64.of_int (c2 (fn "setrlimit") which p)) in
  free p;
  r = 0

let malloc_trim () = if has "malloc_trim" then ignore (c1 (fn "malloc_trim") 0)

(* [quiet fd ms]: true when nothing comes to read on fd within ms milliseconds (ppoll: struct pollfd {int fd; short
   events; short revents}, POLLIN 1; struct timespec {seconds; nanoseconds}). *)
let quiet fd ms =
  let p = cells 3 in
  set_cell p 0 (fd lor (1 lsl 32));
  set_cell p 1 (ms / 1000);
  set_cell p 2 (ms mod 1000 * 1_000_000);
  let r = int32 (Int64.of_int (c4 (fn "ppoll") p 1 (p + 8) 0)) in
  free p;
  r = 0
let getpid () = int32 (Int64.of_int (c0 (fn "getpid")))

(* syscall(n, ...): variadic, through libffi. *)
let syscall n args = vcall ~ret:'l' (fn "syscall") ~fixed:1 (L n :: List.map (fun x -> L x) args)
let prctl option a b = vcall (fn "prctl") ~fixed:1 [ I option; L a; L b; L 0; L 0 ]
