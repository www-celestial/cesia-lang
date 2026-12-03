(* The few calls of the C library that OCaml's Unix lacks: shared memory (memfd or shm_open, mmap), seals, closing every
   descriptor but some, limits, and the system calls of the sandbox. Linux and macOS: each call below says where they
   differ. *)

open Ffi

let handle = ref 0
let fns : (string, int) Hashtbl.t = Hashtbl.create 32

(* The system, from the C library found: Linux's (glibc, musl), or macOS's libSystem. *)
let macos = ref false

let load () =
  if !handle = 0 then begin
    List.iter
      (fun name ->
         if !handle = 0 then begin
           let h = dlopen name in
           if h <> 0 then (handle := h; macos := Filename.check_suffix name ".dylib")
         end)
      [ "libc.so.6"; "libc.so"; "/usr/lib/libSystem.B.dylib"; "libSystem.B.dylib" ];
    if !handle <> 0 then memcpy := sym !handle "memcpy"
  end;
  !handle <> 0

let fn s =
  match Hashtbl.find_opt fns s with
  | Some a -> a
  | None -> let a = sym !handle s in Hashtbl.replace fns s a; a

let has s = !handle <> 0 && (Hashtbl.mem fns s || dlsym !handle s <> 0)
let errno () = Int64.to_int (peek (c0 (fn (if !macos then "__error" else "__errno_location"))) 4)

(* Linux's numbers: they are the same on x86-64 and arm64 for these; macOS has the same for fcntl and mmap. *)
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

(* macOS has no memfd: a POSIX shared memory object instead, its name removed as soon as it is made, so that only the
   descriptors reach it. macOS sets its size once and refuses every later ftruncate: that is its seal, which the kernel
   holds for both sides. It is made at once as large as it may ever be, [size], which costs nothing until written: its
   pages are made at their first touch. [fixed] keeps that size, by descriptor, in each process that holds one. *)
let fixed : (int, int) Hashtbl.t = Hashtbl.create 8
let o_rdwr = 2 and o_creat = 0x200 and o_excl = 0x800 and eexist = 17

let shm size =
  let rec make k =
    (* PSHMNAMLEN: 31 bytes at most. Random, so that another process can't guess it in the moment it exists. *)
    let name = Printf.sprintf "/cesia.%d.%08x" (c0 (fn "getpid")) (Random.State.bits (Random.State.make_self_init ())) in
    let fd = vcall (fn "shm_open") ~fixed:2 [ S name; I (o_rdwr lor o_creat lor o_excl); I 0o600 ] in
    if fd < 0 then
      if errno () = eexist && k < 8 then make (k + 1) else Error (Printf.sprintf "shm_open: errno %d" (errno ()))
    else begin
      ignore (vcall (fn "shm_unlink") ~fixed:1 [ S name ]);
      if int32 (Int64.of_int (c2 (fn "ftruncate") fd size)) <> 0 then begin
        let e = errno () in
        ignore (c1 (fn "close") fd);
        Error (Printf.sprintf "ftruncate of the shared memory: errno %d" e)
      end
      else (Hashtbl.replace fixed fd size; Ok fd)
    end
  in
  make 0

(* The shared memory of a worker: a memfd on Linux; on macOS, shared memory of [most] bytes, the most it may grow to. *)
let shared name ~most = if !macos then shm most else memfd name

(* A descriptor of shared memory this process got from its parent, of the size the parent made it (macOS). *)
let adopt fd size = if !macos then Hashtbl.replace fixed fd size

let set_cloexec fd on = ignore (vcall (fn "fcntl") ~fixed:2 [ I fd; I f_setfd; I (if on then fd_cloexec else 0) ])
let ftruncate fd size = int32 (Int64.of_int (c2 (fn "ftruncate") fd size)) = 0

(* The shared memory grown to [size] bytes: ftruncate on Linux; on macOS, whose size is set once, true while within it. *)
let grow fd size = match Hashtbl.find_opt fixed fd with Some most -> size <= most | None -> ftruncate fd size
let size_of fd = match Hashtbl.find_opt fixed fd with Some most -> most | None -> c3 (fn "lseek") fd 0 2  (* SEEK_END *)
let close fd = Hashtbl.remove fixed fd; ignore (c1 (fn "close") fd)

let mmap fd size =
  let a = c6 (fn "mmap") 0 size (prot_read lor prot_write) map_shared fd 0 in
  if a = map_failed || a = 0 then None else Some a

let munmap a size = ignore (c2 (fn "munmap") a size)

(* close_range(first, last, 0): every descriptor from first to last closed. macOS has no close_range: the descriptors open
   are those /dev/fd lists, which it reads with one of its own, closed before the list is returned. *)
let close_range first last =
  if not !macos then ignore (c3 (fn "close_range") first last 0)
  else
    Array.iter
      (fun n -> match int_of_string_opt n with Some fd when fd >= first && fd <= last -> ignore (c1 (fn "close") fd) | _ -> ())
      (try Sys.readdir "/dev/fd" with Sys_error _ -> [||])

(* getrlimit/setrlimit, struct rlimit = two 64-bit words. macOS numbers RLIMIT_AS 5 and RLIMIT_NOFILE 8. *)
let rlimit_cpu = 0 and rlimit_fsize = 1 and rlimit_data = 2 and rlimit_core = 4
let rlimit_nofile () = if !macos then 8 else 7
let rlimit_as () = if !macos then 5 else 9

let set_limit which soft hard =
  let p = cells 2 in
  set_cell p 0 soft;
  set_cell p 1 hard;
  let r = int32 (Int64.of_int (c2 (fn "setrlimit") which p)) in
  free p;
  r = 0

let malloc_trim () = if has "malloc_trim" then ignore (c1 (fn "malloc_trim") 0)

(* [quiet fd ms]: true when nothing comes to read on fd within ms milliseconds (ppoll: struct pollfd {int fd; short
   events; short revents}, POLLIN 1; struct timespec {seconds; nanoseconds}). macOS has no ppoll: poll, which takes the
   milliseconds. *)
let quiet fd ms =
  let p = cells 3 in
  set_cell p 0 (fd lor (1 lsl 32));
  set_cell p 1 (ms / 1000);
  set_cell p 2 (ms mod 1000 * 1_000_000);
  let r = int32 (Int64.of_int (if !macos then c3 (fn "poll") p 1 ms else c4 (fn "ppoll") p 1 (p + 8) 0)) in
  free p;
  r = 0
let getpid () = int32 (Int64.of_int (c0 (fn "getpid")))

(* syscall(n, ...): variadic, through libffi. *)
let syscall n args = vcall ~ret:'l' (fn "syscall") ~fixed:1 (L n :: List.map (fun x -> L x) args)
let prctl option a b = vcall (fn "prctl") ~fixed:1 [ I option; L a; L b; L 0; L 0 ]
