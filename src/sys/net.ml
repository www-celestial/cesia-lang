open Cesia
open Types

(* The listener that a worker of cesia run --workers takes from its supervisor, as its standard input: the host and port
   its program listens on, the path of the supervisor's socket, and its slot of [slots] in the counts (see Workers). *)
type inherited = { listener : Unix.file_descr; at : string * int; path : string; mutable taken : bool; slot : int; slots : int }

(* The tables of the sockets, hashed as numbers: OCaml's generic hash and compare cost every read and write a C call. *)
module Ids = Hashtbl.Make (struct type t = int let equal = Int.equal let hash x = x land max_int end)

type t = {
  poll : Poll.t;
  sockets : Unix.file_descr Ids.t;
  deadlines : float Ids.t;  (* arm of std/http: when a socket gets closed *)
  held : int Ids.t;  (* hold of std/http: the bytes of the bodies each socket is reading *)
  told : unit Ids.t;  (* the sockets whose read has heard of the stop *)
  mutable held_total : int;
  buffer : Bytes.t;  (* shared by reads: nothing suspends between a read and copying its bytes *)
  mutable stopping : bool;
  mutable serving : bool;  (* a listener or a window takes the stop signals: they ask the program to stop *)
  mutable handlers : bool;
  mutable windows : int;  (* how many windows hear of the stop signals: see [take_stops] *)
  mutable unheard : bool;  (* a stop signal has come since a window last heard of one *)
  own : (Unix.inet_addr * int) Ids.t;  (* the address and port of each open listener, by socket: what net=own reaches *)
  inherited : inherited option;
  mutable supervisor : (Unix.file_descr -> string -> int -> unit) option;  (* cesia run --workers: see Workers *)
  mutable stops : (Types.t * (unit -> unit)) option;  (* sys.Stops: its channel, and what closes it *)
  mutable counts : ((int, Bigarray.int_elt, Bigarray.c_layout) Bigarray.Array1.t * int) option;  (* a worker's, its slot: [accept] *)
}

let chunk_size = 65536

(* A worker's listener, taken at once: its standard input becomes /dev/null, and the variable is emptied, so that the
   processes it starts are no workers. *)
let taken_over () =
  match Sys.getenv_opt Workers.variable with
  | None | Some "" -> None
  | Some line ->
    Unix.putenv Workers.variable "";
    match String.split_on_char ' ' line with
    | [ path; port; host; slot; slots ] when int_of_string_opt port <> None ->
      let listener = Unix.dup ~cloexec:true Unix.stdin in
      let null = Unix.openfile "/dev/null" [ Unix.O_RDONLY ] 0 in
      Unix.dup2 null Unix.stdin;
      Unix.close null;
      Some { listener; at = host, int_of_string port; path; taken = false; slot = int_of_string slot; slots = int_of_string slots }
    | _ -> None

let current = ref None

let create poll =
  { poll; sockets = Ids.create 64; deadlines = Ids.create 64; held = Ids.create 64; held_total = 0; told = Ids.create 8;
    buffer = Bytes.create chunk_size; stopping = false; serving = false;
    handlers = false; windows = 0; unheard = false; own = Ids.create 8; inherited = taken_over (); supervisor = None; stops = None; counts = None }

let supervise_with n f = n.supervisor <- Some f

let worker_slot n = Option.map (fun i -> Filename.dirname i.path, i.slot, i.slots) n.inherited

let stopping n = n.stopping

(* The number of a stop signal for the system, the same everywhere for TERM, INT and HUP; and the exit code of a program
   that one ends, as a shell gives it: 128 and that number. *)
let number s = if s = Sys.sigterm then 15 else if s = Sys.sighup then 1 else 2
let signal_code s = 128 + number s

(* The handler of C that a library put on a signal before Cesia's, as SDL's on TERM and INT, or 0: the first word of the
   struct sigaction that the C library's sigaction fills, on Linux and macOS alike, where 0 and 1 are SIG_DFL and SIG_IGN.
   A handler runs as (signal, info, context), with an info that gives the signal first: one that takes the signal alone
   reads only that. Both are called through C.call_ints, as a program's calls of C are: Cesia has no C of its own here. *)
type words = (char, Bigarray.int8_unsigned_elt, Bigarray.c_layout) Bigarray.Array1.t
external dlopen : string -> int = "cesia_dlopen"
external dlsym : int -> string -> int = "cesia_dlsym"
external address : words -> int = "cesia_block_address"
external get64 : words -> int -> int64 = "%caml_bigstring_get64"
external set32 : words -> int -> int32 -> unit = "%caml_bigstring_set32"
let words : words Lazy.t = lazy (Bigarray.Array1.create Bigarray.char Bigarray.c_layout 256)
let libc symbol =
  lazy
    (let opened name = match dlopen name with 0 -> None | h -> Some h in
     match List.find_map opened [ "libc.so.6"; "libc.so"; "/usr/lib/libSystem.B.dylib" ] with
     | Some lib -> dlsym lib symbol
     | None -> 0)
let sigaction = libc "sigaction"
let setsockopt = libc "setsockopt"
external int_of : Unix.file_descr -> int = "%identity"

(* Sets an option of TCP that Unix doesn't name, a number; nothing where the C library has no setsockopt. *)
let tcp_option fd name v =
  let f = if Sys.win32 then 0 else Lazy.force setsockopt in
  if f <> 0 then begin
    let w = Lazy.force words in
    set32 w 0 (Int32.of_int v);
    ignore (C.call_ints f [| int_of fd; 6; name; address w; 4 |])
  end

let foreign_of s =
  let w = Lazy.force words and f = Lazy.force sigaction in
  Bigarray.Array1.fill w '\000';
  let h = if f = 0 || C.call_ints f [| number s; 0; address w |] <> 0 then 0 else Int64.to_int (get64 w 0) in
  if h = 0 || h = 1 then 0 else h

let call_foreign s h =
  let w = Lazy.force words in
  Bigarray.Array1.fill w '\000';
  set32 w 0 (Int32.of_int (number s));
  ignore (C.call_ints h [| number s; address w; 0 |])

(* The stop signals are TERM, INT and HUP. In a program that serves, the first one asks accept to end, and the requests
   in progress end by their deadlines; the second one doesn't wait. With a window open, no signal cuts the program short:
   it hears of them and decides, as it may have a question to ask, and two can come at once from timeout and cesia do. A
   program that doesn't serve, but has started others, ends at the first one, as it would without a handler; unless a
   library of C took that signal before Cesia did, as SDL takes TERM and INT to make them a quit event: then the library
   hears of it, as it would without Cesia, and the program ends as the library makes it. Either way, the processes it
   started hear of the first one: see Proc.pass_on. *)
let catch n ~serving =
  if serving then n.serving <- true;
  if not n.handlers then begin
    n.handlers <- true;
    let foreign = Hashtbl.create 3 in
    let rec stop =
      Sys.Signal_handle
        (fun s ->
           if not n.stopping then Proc.pass_on s;
           match Hashtbl.find_opt foreign s with
           | Some h when not n.serving -> call_foreign s h; Sys.set_signal s stop
           | _ ->
             if (not n.serving) || (n.stopping && n.windows = 0) then exit (signal_code s);
             n.stopping <- true;
             Option.iter (fun (c, k) -> c.{k} <- -1) n.counts;
             n.unheard <- true;
             Poll.interrupt n.poll)
    in
    List.iter
      (fun s ->
         let h = foreign_of s in
         match Sys.signal s stop with Sys.Signal_handle _ -> () | _ -> if h <> 0 then Hashtbl.replace foreign s h)
      [ Sys.sigint; Sys.sigterm; Sys.sighup ]
  end

let install_handlers n =
  Sys.set_signal Sys.sigpipe Sys.Signal_ignore;
  catch n ~serving:true

let follow n = catch n ~serving:false

let take_stops n taken =
  if taken then catch n ~serving:true;
  n.windows <- max 0 (n.windows + if taken then 1 else -1)

(* sys.Stops: one channel for the whole program, made at the first call, which fiber.Close closes at the first stop
   signal, from the scheduler. A program that asks for it takes the stops on itself, as one that serves: the first
   signal closes the channel, the second ends the program. *)
let stops n ctx =
  match n.stops with
  | Some (ch, _) -> ch
  | None ->
    let call name args = match List.assoc name Fiber.natives with Native f -> f.run ctx args | _ -> Missing in
    let ch = call "Channel" [||] in
    let closed = ref false in
    let close () = if not !closed then (closed := true; ignore (call "Close" [| ch |])) in
    n.stops <- Some (ch, close);
    catch n ~serving:true;
    Poll.on_interrupt n.poll (fun () -> if n.stopping then close ());
    if n.stopping then close ();
    ch

let stop_asked n =
  let asked = n.windows > 0 && n.unheard in
  if asked then n.unheard <- false;
  asked

let handle ?(listener = false) ?level n (ctx : ctx) fd =
  let s = ctx.w.sched in
  let id = s.next_id in
  s.next_id <- id + 1;
  Ids.replace n.sockets id fd;
  if listener then Poll.watch_listener ?level n.poll fd else Poll.watch n.poll fd;
  Handle { kind = "socket"; id; task = None }

let socket_arg ctx name (v : Types.t) =
  match v with
  | Handle { kind = "socket"; id; _ } -> id
  | _ -> Runtime.fail ctx Type (Messages.need_socket name (Value.describe v))

let closed ctx = Fs.io_error ctx.w Messages.socket_closed.text

(* Runs [f] on an open socket. A closed one is an Err, not a panic. *)
let with_socket n ctx name v f =
  match Ids.find_opt n.sockets (socket_arg ctx name v) with
  | Some fd -> f fd
  | None -> closed ctx

let stopped ctx = Fs.failure ctx.w "stopped" Messages.server_stopped.text

let port_arg ctx (v : Types.t) =
  match v with
  | Int p when p >= 0 && p < 65536 -> p
  | _ -> Runtime.fail ctx Type (Messages.need_port (Value.describe v))

let resolver = ref (fun host -> (Unix.gethostbyname host).Unix.h_addr_list.(0))

(* The fiber waits on a pipe that a domain of the pool closes when it has the answer. With no domain left, it asks by itself. *)
let looked_up n ctx host =
  let resolve = !resolver in
  let reader, writer = Unix.pipe ~cloexec:true () in
  let answer = Atomic.make None in
  let work () = Atomic.set answer (Some (match resolve host with addr -> Some addr | exception _ -> None)) in
  if not (Pool.run work (fun () -> Unix.close writer)) then (List.iter Unix.close [ reader; writer ]; resolve host)
  else begin
    Poll.watch n.poll reader;
    while Atomic.get answer = None do
      Poll.read_ready n.poll ctx reader
    done;
    Poll.forget n.poll reader;
    Unix.close reader;
    match Atomic.get answer with Some (Some addr) -> addr | _ -> raise Not_found
  end

(* An address written out, or localhost: what needs no lookup. *)
let literal host =
  if host = "localhost" then Some Unix.inet_addr_loopback
  else match Unix.inet_addr_of_string host with a -> Some a | exception Failure _ -> None

let address n ctx host = match literal host with Some a -> a | None -> looked_up n ctx host

let family addr = Unix.domain_of_sockaddr (Unix.ADDR_INET (addr, 0))

(* An address of this machine only: 127.0.0.0/8 or ::1. *)
let is_loopback addr =
  if family addr = Unix.PF_INET6 then addr = Unix.inet6_addr_loopback
  else String.starts_with ~prefix:"127." (Unix.string_of_inet_addr addr)

(* Is a listener of this program open at this loopback address and port? One on every address of its family counts too. *)
let is_own n addr port =
  let any = if family addr = Unix.PF_INET6 then Unix.inet6_addr_any else Unix.inet_addr_any in
  Ids.fold (fun _ (a, p) found -> found || (p = port && (a = addr || a = any))) n.own false

(* The address to listen on, checked: the one bound is the one checked, with no second lookup. net=:PORT listens on this
   machine only, on the address a name resolves to when it is of this machine; net=own looks up no name. Other machines
   reach any other address, so it needs its own grant: net=0.0.0.0:8080, net=[::]:8080, or the address of one interface. *)
let listen_address n ctx host port target =
  if Runtime.granted ctx.w Net (Some target) then address n ctx host
  else
    let here = Printf.sprintf ":%d" port in
    let addr =
      if Runtime.granted ctx.w Net (Some here) then address n ctx host
      else
        match literal host with
        | Some a when is_loopback a && Runtime.granted ctx.w Net (Some "own") -> a
        | Some a when is_loopback a -> Runtime.check_perm ctx Net (Some here); a
        | Some a -> a
        | None -> Runtime.fail ctx Permission (Messages.denied "net" (Some target))
    in
    if is_loopback addr then addr else Runtime.fail ctx Permission (Messages.listen_denied target port)

(* A read that would wait gives an Err of the kind "stopped" once the program has heard a stop signal, once for each
   socket: a program that reads again wants what comes. *)
let heard_stop n id =
  n.stopping && not (Ids.mem n.told id) && (Ids.replace n.told id (); true)

(* A worker says its number on a connection to the supervisor, once it can accept, and keeps the connection open: when it
   ends, the supervisor is gone, and the worker stops as on TERM. *)
let told_supervisor n path =
  let c = Unix.socket ~cloexec:true Unix.PF_UNIX Unix.SOCK_STREAM 0 in
  match
    Unix.connect c (Unix.ADDR_UNIX path);
    let line = string_of_int (Unix.getpid ()) ^ "\n" in
    ignore (Unix.write_substring c line 0 (String.length line))
  with
  | () ->
    Poll.watch n.poll c;
    let byte = Bytes.create 1 in
    let rec watch () =
      Poll.notify n.poll c (fun () ->
          match Unix.read c byte 0 1 with
          | exception Unix.Unix_error ((Unix.EAGAIN | Unix.EWOULDBLOCK | Unix.EINTR), _, _) -> watch ()
          | _ when n.stopping -> ()
          | _ ->
            Proc.pass_on Sys.sigterm;
            n.stopping <- true;
            n.unheard <- true;
            Poll.interrupt n.poll)
    in
    watch ()
  | exception Unix.Unix_error _ -> Unix.close c

let listen n ctx (a : Types.t array) =
  let port = port_arg ctx a.(0) in
  let host = if Array.length a > 1 && a.(1) != Undef then Native.text_arg ctx "Listen" a.(1) else "127.0.0.1" in
  let target = Printf.sprintf "%s:%d" (if String.contains host ':' then "[" ^ host ^ "]" else host) port in
  let opened ?level fd =
    let socket = handle ~listener:true ?level n ctx fd in
    (match socket, Unix.getsockname fd with
     | Handle { id; _ }, Unix.ADDR_INET (a, p) -> Ids.replace n.own id (a, p)
     | _ -> ());
    Value.ok ctx.w socket
  in
  match listen_address n ctx host port target with
  | exception Not_found -> Fs.io_error ctx.w (Messages.io_failure "find" host "unknown host").text
  | _ when (match n.inherited with Some i -> (not i.taken) && i.at = (host, port) | None -> false) ->
    let i = Option.get n.inherited in
    i.taken <- true;
    install_handlers n;
    let socket = opened ~level:true i.listener in  (* told ready while a connection waits: see [fair] *)
    if i.slot >= 0 then
      (match Unix.openfile (Filename.concat (Filename.dirname i.path) "connections") [ Unix.O_RDWR; Unix.O_CLOEXEC ] 0 with
       | fd -> n.counts <- Some (Bigarray.array1_of_genarray (Unix.map_file fd Bigarray.Int Bigarray.C_layout true [| i.slots |]), i.slot); Unix.close fd
       | exception Unix.Unix_error _ -> ());
    told_supervisor n i.path;
    socket
  | addr ->
    if n.supervisor = None then install_handlers n;
    match
      let fd = Unix.socket ~cloexec:true (family addr) Unix.SOCK_STREAM 0 in
      (try
         Unix.setsockopt fd Unix.SO_REUSEADDR true;
         Unix.bind fd (Unix.ADDR_INET (addr, port));
         Unix.listen fd 4096;
         fd
       with e ->
         Unix.close fd;
         raise e)
    with
    | fd ->
      (match n.supervisor with
       | Some supervise ->
         Runtime.flush_out ctx.w;
         flush stdout;
         supervise fd host port
       | None -> ());
      opened fd
    | exception Unix.Unix_error (e, _, _) -> Fs.failed ctx "listen on" target e

(* A worker takes a connection only while it holds at most two more than the least of the others (-1: a slot free), or the
   first awake would keep a burst's every one; past that, it stops watching the listener 0.5 ms, four times at most. *)
let fair n mine =
  match n.counts with None -> true | Some (c, k) ->
    c.{k} <- mine;
    let least = ref max_int in
    for j = 0 to Bigarray.Array1.dim c - 1 do if j <> k && c.{j} >= 0 && c.{j} < !least then least := c.{j} done;
    mine - 2 <= !least

let accept n ctx (a : Types.t array) =
  with_socket n ctx "Accept" a.(0) (fun fd ->
      let rec go declined =
        if n.stopping then stopped ctx
        else if Ids.length n.sockets >= Backend.capacity then Fs.io_error ctx.w Messages.too_many_sockets.text
        else if declined < 4 && (match n.inherited with Some i -> i.listener == fd | None -> false) && not (fair n (Ids.length n.sockets)) then begin
          Poll.unwatch n.poll fd; Poll.sleep n.poll ctx 0.0005; Poll.watch_listener ~level:true n.poll fd;
          if Ids.mem n.sockets (socket_arg ctx "Accept" a.(0)) then go (declined + 1) else closed ctx
        end
        else
          match Unix.accept ~cloexec:true fd with
          | c, _ ->
            Unix.setsockopt c Unix.TCP_NODELAY true;
            Value.ok ctx.w (handle n ctx c)
          | exception Unix.Unix_error (e, _, _) when Fs.retry e ->
            Poll.read_ready n.poll ctx fd;
            if Ids.mem n.sockets (socket_arg ctx "Accept" a.(0)) then go 0 else closed ctx
          | exception Unix.Unix_error (e, _, _) -> Fs.failed ctx "accept on" "this socket" e
      in
      go 0)

(* A socket connected to host:port, checked as net.Connect checks it, non-blocking and watched by no one: net.Connect makes
   it a socket of the program, std/sql's drivers keep it as their own. *)
let dial n ctx host port =
  let target = Printf.sprintf "%s:%d" host port in
  (* net=own reaches the listeners of this program only, while they are open, at an address written out or localhost: it
     looks up no name, since a lookup would already say something to the outside. *)
  let chosen =
    if Runtime.granted ctx.w Net (Some target) then None
    else if Runtime.granted ctx.w Net (Some "own") then begin
      match literal host with
      | Some addr when is_loopback addr && is_own n addr port -> Some addr
      | _ -> Runtime.fail ctx Permission (Messages.not_own target)
    end
    else (Runtime.check_perm ctx Net (Some target); None)
  in
  Sys.set_signal Sys.sigpipe Sys.Signal_ignore;
  match (match chosen with Some addr -> addr | None -> address n ctx host) with
  | exception Not_found -> Error (Fs.io_error ctx.w (Messages.io_failure "find" host "unknown host").text)
  | addr ->
    match Unix.socket ~cloexec:true (family addr) Unix.SOCK_STREAM 0 with
    | exception Unix.Unix_error (e, _, _) -> Error (Fs.failed ctx "connect to" target e)
    | fd ->
      let give_up e =
        Unix.close fd;
        Error (Fs.failed ctx "connect to" target e)
      in
      Unix.set_nonblock fd;
      let finish () =
        Unix.setsockopt fd Unix.TCP_NODELAY true;
        Ok fd
      in
      (match Unix.connect fd (Unix.ADDR_INET (addr, port)) with
       | () -> finish ()
       | exception Unix.Unix_error (Unix.EINPROGRESS, _, _) ->
         Poll.watch n.poll fd;
         (* A fiber cancelled while it connects, as websocket.Dial past its timeout, leaves no socket open. *)
         (try Poll.write_ready n.poll ctx fd with e -> Poll.forget n.poll fd; Unix.close fd; raise e);
         Poll.forget n.poll fd;
         (match Unix.getsockopt_error fd with
          | None -> finish ()
          | Some e -> give_up e)
       | exception Unix.Unix_error (e, _, _) -> give_up e)

let poll n = n.poll

let connect n ctx (a : Types.t array) =
  let host = Native.text_arg ctx "Connect" a.(0) and port = port_arg ctx a.(1) in
  match dial n ctx host port with
  | Ok fd -> Value.ok ctx.w (handle n ctx fd)
  | Error e -> e

let read n ctx (a : Types.t array) =
  let id = socket_arg ctx "Read" a.(0) in
  let rec go () =
    match Ids.find_opt n.sockets id with
    | None -> closed ctx
    | Some fd ->
      (match Unix.read fd n.buffer 0 chunk_size with
       | got -> Value.ok ctx.w (Text (Bytes.sub_string n.buffer 0 got))
       | exception Unix.Unix_error (e, _, _) when Fs.retry e ->
         if heard_stop n id then stopped ctx
         else begin
           Poll.read_ready n.poll ctx fd;
           go ()
         end
       | exception Unix.Unix_error (e, _, _) -> Fs.failed ctx "read from" "this socket" e)
  in
  go ()

let write n ctx (a : Types.t array) =
  let id = socket_arg ctx "Write" a.(0) in
  let text = Native.text_arg ctx "Write" a.(1) in
  let size = String.length text in
  let rec go at =
    match Ids.find_opt n.sockets id with
    | None -> closed ctx
    | Some _ when at >= size -> Value.ok ctx.w Missing
    | Some fd ->
      (match Unix.single_write_substring fd text at (size - at) with
       | sent -> go (at + sent)
       | exception Unix.Unix_error (e, _, _) when Fs.retry e ->
         Poll.write_ready n.poll ctx fd;
         go at
       | exception Unix.Unix_error (e, _, _) -> Fs.failed ctx "write to" "this socket" e)
  in
  go 0

(* The end of what this side sends: the other reads it as the end of the stream, and may go on sending. *)
(* TCP's keep-alive (RFC 1122, section 4.2.3.6; RFC 9293, section 3.8.4): after [seconds] of silence, three probes spread
   over as long, then the connection ends. Their times are options that Unix doesn't name: TCP_KEEPIDLE, TCP_KEEPINTVL and
   TCP_KEEPCNT of Linux, then of macOS; elsewhere the system's own times hold. *)
let keep_alive n ctx (a : Types.t array) =
  let seconds = Arrays.whole_index ctx a.(1) in
  (match Ids.find_opt n.sockets (socket_arg ctx "KeepAlive" a.(0)) with
   | None -> ()
   | Some fd ->
     (try Unix.setsockopt fd Unix.SO_KEEPALIVE true with Unix.Unix_error _ -> ());
     let idle, every, count = if Sys.file_exists "/proc/self" then 4, 5, 6 else 0x10, 0x101, 0x102 in
     let within v = max 1 (min 32767 v) in
     tcp_option fd idle (within seconds); tcp_option fd every (within (seconds / 3)); tcp_option fd count 3);
  Missing

(* TCP_NOTSENT_LOWAT of Linux: a write waits while more bytes than these haven't left yet. That of macOS bounds what poll
   says, not what a write takes, so it would change nothing here. *)
let unsent n ctx (a : Types.t array) =
  let bytes = Arrays.whole_index ctx a.(1) in
  let socket = Ids.find_opt n.sockets (socket_arg ctx "Unsent" a.(0)) in
  if Sys.file_exists "/proc/self" then Option.iter (fun fd -> tcp_option fd 25 (max 1 (min 0x3fffffff bytes))) socket;
  Missing

let end_sending n ctx (a : Types.t array) =
  match Ids.find_opt n.sockets (socket_arg ctx "End" a.(0)) with
  | None -> closed ctx
  | Some fd ->
    (match Unix.shutdown fd Unix.SHUTDOWN_SEND with
     | () | (exception Unix.Unix_error (Unix.ENOTCONN, _, _)) -> Value.ok ctx.w Missing
     | exception Unix.Unix_error (e, _, _) -> Fs.failed ctx "end the sending of" "this socket" e)

let release n id =
  match Ids.find_opt n.held id with
  | Some bytes ->
    Ids.remove n.held id;
    n.held_total <- n.held_total - bytes
  | None -> ()

let close_socket n id =
  release n id;
  Ids.remove n.told id;
  Ids.remove n.deadlines id;
  Ids.remove n.own id;
  match Ids.find_opt n.sockets id with
  | None -> ()
  | Some fd ->
    Ids.remove n.sockets id;
    Poll.forget n.poll fd;
    Unix.close fd

let close n ctx (a : Types.t array) =
  close_socket n (socket_arg ctx "Close" a.(0));
  Missing

(* A socket that outlives its deadline is closed by reap, which wakes whoever waits on it: a slow client can't hold a fiber
   forever. 0 removes the deadline, while a handler runs. Another deadline starts the time of the next request: what the
   last one held, by hold, is released. *)
let arm n ctx (a : Types.t array) =
  let id = socket_arg ctx "arm" a.(0) in
  let seconds = match a.(1) with
    | Int i -> float_of_int i
    | Float x -> x
    | v -> Runtime.fail ctx Type (Messages.need_number "arm" (Value.describe v))
  in
  if seconds <= 0. then Ids.remove n.deadlines id
  else if Ids.mem n.sockets id then begin
    release n id;
    Ids.replace n.deadlines id (Unix.gettimeofday () +. seconds)
  end;
  Missing

(* The bodies that std/http reads at once take at most a quarter of the memory limit: past it, a request gets a 503 at
   once, and the server lives on, where reading them all would reach the limit. A socket holds what it reads until it
   holds 0 again, or closes. *)
let hold n ctx (a : Types.t array) : Types.t =
  let id = socket_arg ctx "hold" a.(0) in
  let bytes = match a.(1) with Int b when b >= 0 -> b | v -> Runtime.fail ctx Type (Messages.need_count "hold" (Value.describe v)) in
  release n id;
  let most = ctx.w.limits.memory_words in
  let budget = if most = max_int then max_int else most * 2 in
  if bytes = 0 then True
  else if bytes > budget - n.held_total then False
  else begin
    Ids.replace n.held id bytes;
    n.held_total <- n.held_total + bytes;
    True
  end

let reap n _ _ : Types.t =
  let now = Unix.gettimeofday () in
  let late = Ids.fold (fun id t acc -> if t <= now then id :: acc else acc) n.deadlines [] in
  List.iter (close_socket n) late;
  Int (List.length late)

(* A header name, as RFC 9110 writes it. *)
let is_token_byte = function
  | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9'
  | '!' | '#' | '$' | '%' | '&' | '\'' | '*' | '+' | '-' | '.' | '^' | '_' | '`' | '|' | '~' -> true
  | _ -> false

(* Is this a header line with its colon at this position? A name with a space, a folded line or a lone line end could be
   read otherwise by a proxy in front: that is how a second request gets smuggled in. In one pass, because every header
   of every request comes through here. *)
let header_ok line at =
  let rec clean i =
    i >= String.length line
    || (let c = line.[i] in
        c <> '\r' && c <> '\n' && (i >= at || is_token_byte c) && clean (i + 1))
  in
  at > 0 && clean 0

let is_header ctx (a : Types.t array) =
  let line = Native.text_arg ctx "isHeader" a.(1) in
  match a.(0) with
  | Int at when at >= 0 && at <= String.length line ->
    Runtime.pay_bytes ctx (String.length line);
    Value.of_bool (header_ok line at)
  | v -> Runtime.fail ctx Type (Messages.need_size "isHeader" (Value.describe v))

let header_keys = Trie.names [| "Name"; "Value" |]
let request_keys = Trie.names [| "Method"; "Path"; "Query"; "Headers"; "Body" |]
let parsed_keys = Trie.names [| "Request"; "Rest"; "Close"; "Chunked" |]
let needs_keys = Trie.names [| "Needs" |]

(* Where part first starts in s between from and until, or -1. *)
let find part s from until =
  let m = String.length part in
  let rec at i k = k = m || (s.[i + k] = part.[k] && at i (k + 1)) in
  let rec go i = if i + m > until then -1 else if at i 0 then i else go (i + 1) in
  go from

let line_end s from until = find "\r\n" s from until

(* The first request of a buffer, in one pass, since every request comes through here: Ok(missing) if its head isn't all
   there, Ok({Needs}) with the size of the whole request if its body isn't, Ok({Request, Rest, Close, Chunked}), or Err of the
   status that refuses it. Its line holds three words between single spaces and no line end; each header line holds a
   name, as is_header checks it, and its value, trimmed. A body comes with one content-length, of digits, no larger than
   [limit]; transfer-encoding is not implemented. Close says that the connection ends after it, as asked by HTTP/1.0 or by
   connection: close; Chunked, that the client reads a chunked body, as HTTP/1.1 does. *)
let request ctx (a : Types.t array) : Types.t =
  let s = Native.text_arg ctx "request" a.(0) in
  let int k = match a.(k) with Int i -> i | v -> Runtime.fail ctx Type (Messages.need_count "request" (Value.describe v)) in
  let limit = int 1 and most = int 2 in
  let fail status = Value.err ctx.w (Int status) in
  let at = find "\r\n\r\n" s 0 (String.length s) in
  Runtime.pay_bytes ctx (if at < 0 then String.length s else at);
  if at < 0 then if String.length s > most then fail 431 else Value.ok ctx.w Missing
  else if at > most then fail 431
  else
    let first = match line_end s 0 at with -1 -> at | e -> e in
    let line = String.sub s 0 first in
    match String.split_on_char ' ' line with
    | [ meth; target; version ]
      when meth <> "" && target <> "" && (version = "HTTP/1.1" || version = "HTTP/1.0")
           && not (String.contains line '\r' || String.contains line '\n') ->
      let rec headers from acc =
        if from >= at then Some (List.rev acc)
        else
          let stop = match line_end s from at with -1 -> at | e -> e in
          let l = String.sub s from (stop - from) in
          match String.index_opt l ':' with
          | Some colon when header_ok l colon ->
            let name = String.lowercase_ascii (String.sub l 0 colon) in
            let v = String.trim (String.sub l (colon + 1) (String.length l - colon - 1)) in
            headers (stop + 2) ((name, v) :: acc)
          | _ -> None
      in
      (match headers (first + 2) [] with
       | None -> fail 400
       | Some hs ->
         let named n = List.filter_map (fun (k, v) -> if k = n then Some v else None) hs in
         let digits v = v <> "" && String.length v <= 18 && String.for_all (fun c -> c >= '0' && c <= '9') v in
         let size = match named "content-length" with [] -> Some 0 | [ v ] when digits v -> Some (int_of_string v) | _ -> None in
         let body_at = at + 4 in
         if named "transfer-encoding" <> [] then fail 501
         else
           match size with
           | None -> fail 400
           | Some n when n > limit -> fail 413
           | Some n when String.length s - body_at < n -> Value.ok ctx.w (Trie.record needs_keys [| Int (body_at + n) |])
           | Some n ->
             let path, query =
               match String.index_opt target '?' with
               | Some q -> String.sub target 0 q, String.sub target (q + 1) (String.length target - q - 1)
               | None -> target, ""
             in
             let items = Array.of_list (List.map (fun (k, v) -> Trie.record header_keys [| Text k; Text v |]) hs) in
             let list = Types.Array { rows = 1; cols = Array.length items; store = V items; a_owned = true; a_tip = true; dims = [||] } in
             Runtime.build ctx ((String.length s / 4) + (8 * Array.length items) + 32);
             let body = String.sub s body_at n and rest = String.sub s (body_at + n) (String.length s - body_at - n) in
             let close = version = "HTTP/1.0" || (match named "connection" with v :: _ -> String.lowercase_ascii v = "close" | [] -> false) in
             let req = Trie.record request_keys [| Text meth; Text path; Text query; list; Text body |] in
             Value.ok ctx.w (Trie.record parsed_keys [| req; Text rest; Value.of_bool close; Value.of_bool (version = "HTTP/1.1") |]))
    | _ -> fail 400

(* The port a socket is bound to: the one the system chose for a Listen on port 0. *)
let port n ctx (a : Types.t array) =
  with_socket n ctx "Port" a.(0) (fun fd ->
      match Unix.getsockname fd with
      | Unix.ADDR_INET (_, p) -> Int p
      | _ -> Missing)

(* The address of the other end of a connection, without its port: what a server limits a client by. *)
let peer n ctx (a : Types.t array) =
  with_socket n ctx "Peer" a.(0) (fun fd ->
      match Unix.getpeername fd with
      | Unix.ADDR_INET (h, _) -> Text (Unix.string_of_inet_addr h)
      | _ | (exception Unix.Unix_error _) -> Missing)

let reset n =
  Ids.iter (fun _ fd -> Poll.forget n.poll fd; (try Unix.close fd with Unix.Unix_error _ -> ())) n.sockets;
  Ids.reset n.sockets;
  Ids.reset n.deadlines;
  Ids.reset n.held;
  Ids.reset n.told;
  n.held_total <- 0;
  Ids.reset n.own

let natives n =
  [ "Listen", Native.nat ~result:true ~params:[| "port"; "host" |] "Listen" 1 2 (listen n);
    "Port", Native.nat "Port" 1 1 (port n);
    "Peer", Native.nat "Peer" 1 1 (peer n);
    "Accept", Native.nat ~result:true "Accept" 1 1 (accept n);
    "Connect", Native.nat ~result:true "Connect" 2 2 (connect n);
    "Read", Native.nat ~result:true "Read" 1 1 (read n);
    "Write", Native.nat ~result:true "Write" 2 2 (write n);
    "Unsent", Native.nat ~params:[| "socket"; "bytes" |] "Unsent" 2 2 (unsent n);
    "KeepAlive", Native.nat ~params:[| "socket"; "seconds" |] "KeepAlive" 2 2 (keep_alive n);
    "End", Native.nat ~result:true "End" 1 1 (end_sending n);
    "Close", Native.nat "Close" 1 1 (close n) ]

(* The parts of a path between its slashes, the empty ones left out: "/notes//12/" gives notes and 12. In one pass, because
   every request is routed through here. *)
let segments ctx (a : Types.t array) =
  let path = Native.text_arg ctx "segments" a.(0) in
  Runtime.build ctx ((String.length path / 8) + 1);
  let parts = List.filter (fun p -> p <> "") (String.split_on_char '/' path) in
  let items = Array.of_list (List.map (fun p -> Types.Text p) parts) in
  Types.Array { rows = 1; cols = Array.length items; store = V items; a_owned = true; a_tip = true; dims = [||] }

(* The routes of an app as a tree of the parts of their paths, built once by http.Handler: a request walks the segments of
   its own path, so that finding its route costs the same with 500 routes as with 5. A route keeps its number, its place in
   the order the routes were added, and the first one that takes the path and the method answers, as when each was tried
   in its order: static parts and :name parts are both followed, since an earlier route of either may take the same path,
   and a branch whose first route comes after the one found is left out. A * takes the rest of the path, none of it too,
   and ends its route there, as http's matchPath does. *)
module Parts = Hashtbl.Make (String)

type node = {
  mutable ends : (int * string option) list;  (* the routes that end at this node, by number, with their method *)
  mutable rest : (int * string option) list;  (* the routes whose * stands here *)
  fixed : node Parts.t;  (* a child for each static part *)
  mutable param : node option;  (* one child for every :name part *)
  mutable least : int;  (* the number of the first route under this node *)
}

let leaf () = { ends = []; rest = []; fixed = Parts.create 2; param = None; least = max_int }

let rec grow node route meth parts k =
  node.least <- min node.least route;
  if k = Array.length parts then node.ends <- (route, meth) :: node.ends
  else
    let part = parts.(k) in
    if part = "*" then node.rest <- (route, meth) :: node.rest
    else
      let child =
        if part <> "" && part.[0] = ':' then (match node.param with Some c -> c | None -> let c = leaf () in node.param <- Some c; c)
        else match Parts.find_opt node.fixed part with Some c -> c | None -> let c = leaf () in Parts.add node.fixed part c; c
      in
      grow child route meth parts (k + 1)

(* Does a route's method take a request's? HEAD is GET without its body; [any] takes every method, to tell a 405 from a
   404. A method that isn't a text takes nothing, and only a route of "*" takes a request whose method isn't one. *)
let fits any asked = function
  | Some "*" -> true
  | _ when any -> true
  | Some m -> (match asked with Some a -> String.equal m a || (String.equal m "GET" && String.equal a "HEAD") | None -> false)
  | None -> false

let earliest routes any asked found = List.fold_left (fun best (r, m) -> if r < best && fits any asked m then r else best) found routes

let rec walk node path k any asked found =
  if node.least >= found then found
  else
    let found = earliest node.rest any asked found in
    if k = Array.length path then earliest node.ends any asked found
    else
      let found = match Parts.find_opt node.fixed path.(k) with Some c -> walk c path (k + 1) any asked found | None -> found in
      match node.param with Some c -> walk c path (k + 1) any asked found | None -> found

(* The cells of a list of texts, or a panic naming the function: only std/http gives them. *)
let texts ctx name = function
  | Array a -> Array.init (a.rows * a.cols) (fun i -> Native.text_arg ctx name (Value.elt a i))
  | v -> Runtime.fail ctx Type (Messages.need_array name (Value.describe v))

let method_of = function Text m -> Some m | _ -> None

(* router(methods, parts), the methods and the parts of the routes in their order, gives find(segments, method): the number
   of the route that answers, 0 when no route takes the path, -1 when only routes of other methods do, for a 405. *)
let router ctx (a : Types.t array) =
  let root = leaf () in
  (match a.(0), a.(1) with
   | Array ms, Array ps when ms.rows * ms.cols = ps.rows * ps.cols ->
     for i = 0 to (ms.rows * ms.cols) - 1 do
       grow root (i + 1) (method_of (Value.elt ms i)) (texts ctx "router" (Value.elt ps i)) 0
     done
   | v, _ -> Runtime.fail ctx Type (Messages.need_array "router" (Value.describe v)));
  Native.nat "find" 2 2 (fun ctx a ->
      let path = texts ctx "find" a.(0) and asked = method_of a.(1) in
      let found = walk root path 0 false asked max_int in
      if found < max_int then Int found else if walk root path 0 true asked max_int < max_int then Int (-1) else Int 0)

(* The Date header of a response, RFC 9110 section 6.6.1, in its IMF-fixdate form: made again when the second changes, not
   for each response. *)
let date_second = ref (-1)
let date_line = ref (Text "")
let days = [| "Sun"; "Mon"; "Tue"; "Wed"; "Thu"; "Fri"; "Sat" |]
let months = [| "Jan"; "Feb"; "Mar"; "Apr"; "May"; "Jun"; "Jul"; "Aug"; "Sep"; "Oct"; "Nov"; "Dec" |]

let date _ _ =
  let now = Float.to_int (Unix.time ()) in
  if now <> !date_second then begin
    let t = Unix.gmtime (Float.of_int now) in
    date_line :=
      Text (Printf.sprintf "date: %s, %02d %s %04d %02d:%02d:%02d GMT\r\n" days.(t.tm_wday) t.tm_mday months.(t.tm_mon) (t.tm_year + 1900) t.tm_hour t.tm_min t.tm_sec);
    date_second := now
  end;
  !date_line

(* The names of std/quic, which only its file sees: OpenSSL reads and writes the UDP socket it made, and the fiber that
   drives it waits here, its fiber alone, until a datagram may be read. Nothing on Windows, whose sockets aren't numbers:
   watch says so, and std/quic doesn't start there. *)
external descr : int -> Unix.file_descr = "%identity"

let quic_natives n =
  let on f ctx (a : Types.t array) = (if not Sys.win32 then f (descr (Arrays.whole_index ctx a.(0))) ctx); Missing in
  [ "watch", Native.nat "watch" 1 1 (fun ctx a -> ignore (on (fun fd _ -> Poll.watch n.poll fd) ctx a); Value.of_bool (not Sys.win32));
    "readable", Native.nat "readable" 1 1 (on (fun fd ctx -> Poll.read_ready n.poll ctx fd));
    "forget", Native.nat "forget" 1 1 (on (fun fd _ -> Poll.forget n.poll fd));
    "stopping", Native.nat "stopping" 0 0 (fun _ _ -> Value.of_bool n.stopping) ]

(* HPACK's Huffman code (RFC 7541, appendix B), which HTTP/3 shares (RFC 9204, section 4.1.2), decoded a bit at a time:
   in Cesia the 400 bytes of a browser's request took 145 us. std/http3 gives the codes and lengths of the 257 symbols;
   the tree is made at the first call, node k's children at 2k and 2k + 1, a symbol s as -1 - s. Missing for bits that
   are no code, the end of string (256), or a padding that isn't 1s or is 8 bits or more. *)
let huff = ref [||]

let huffman ctx (a : Types.t array) =
  let s = Native.text_arg ctx "huffman" a.(0) in
  let int k = function Array x when x.rows * x.cols = 257 -> Arrays.whole_index ctx (Value.elt x k) | v -> Runtime.fail ctx Type (Messages.need_array "huffman" (Value.describe v)) in
  if !huff = [||] then begin
    let t = Array.make 1024 0 and next = ref 1 in
    for sym = 0 to 256 do
      let code = int sym a.(1) and n = int sym a.(2) and node = ref 0 in
      for b = n - 1 downto 0 do
        let slot = (2 * !node) + ((code lsr b) land 1) in
        if b = 0 then t.(slot) <- -1 - sym
        else (if t.(slot) = 0 then (t.(slot) <- !next; incr next); node := t.(slot))
      done
    done;
    huff := t
  end;
  Runtime.pay_bytes ctx (String.length s);
  let t = !huff and out = Buffer.create (2 * String.length s) and node = ref 0 and pad = ref 0 and ones = ref true and bad = ref false in
  String.iter (fun ch -> for k = 7 downto 0 do
      let bit = (Char.code ch lsr k) land 1 in
      let v = t.((2 * !node) + bit) in
      incr pad; if bit = 0 then ones := false;
      if v = 0 || v = -257 then bad := true
      else if v > 0 then node := v
      else (Buffer.add_char out (Char.chr (-1 - v)); node := 0; pad := 0; ones := true) done) s;
  if !bad || !pad > 7 || not !ones then Missing else Text (Buffer.contents out)

(* Small names: only the files of std/http see them, which keep the deadlines of the connections they serve. *)
let http_natives n =
  [ "arm", Native.nat "arm" 2 2 (arm n);
    "hold", Native.nat "hold" 2 2 (hold n);
    "reap", Native.nat "reap" 0 0 (reap n);
    "isHeader", Native.nat "isHeader" 2 2 is_header;
    "request", Native.nat "request" 3 3 request;
    "segments", Native.nat "segments" 1 1 segments;
    "router", Native.nat "router" 2 2 router;
    "dateLine", Native.nat "dateLine" 0 0 date;
    "openCount", Native.nat "openCount" 0 0 (fun _ _ -> Int (Ids.length n.sockets));
    "stopping", Native.nat "stopping" 0 0 (fun _ _ -> Value.of_bool n.stopping) ]
