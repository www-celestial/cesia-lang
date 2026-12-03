(** The native modules of [sys/], for [bin/main.ml] and the tests. *)
open Cesia
open Types

(** Adds [sys] and [net] to the world and makes it able to wait. [max_sleep] caps [sys.Sleep] and every timer, as the
    timeout of [Receive]: the fuzzer would hang on a huge duration otherwise. [tick] is a period and a function called at least that often while the program is blocked.
    [watching] is for [cesia run --watch], which must know of a stop signal even if a window hears of it: only then does
    [sys.TakeStops] do anything. [reset] receives a function that closes every socket and forgets every waiting fiber, for
    the end of a test. [workers] is the number of workers and their command line, for [cesia run --workers]: see
    Workers. The function returned says whether a stop signal arrived. *)
val register :
  ?max_sleep:float ->
  ?tick:float * (unit -> unit) ->
  ?watching:bool ->
  ?reset:(unit -> unit) ref ->
  ?workers:int * string array ->
  world ->
  unit ->
  bool

(** The RAM of the machine in bytes, or 0 if it can't be known. *)
val ram : unit -> int

(** The memory the workers of cesia run --workers share (its file, a worker's column, their number): tables, rings, metrics;
    from the plugin cesia_shared.cmxs, which [shared_loader] (set by bin/main.ml) loads at a worker's first of them. *)
type shared = { table : string -> int -> link option; ring : string -> int -> ring option; cells : Observe.cells option }
val shared : (string -> column:int -> columns:int -> shared option) ref
val shared_loader : (unit -> (unit, string) result) ref

(** The code of sqlite3's natives by name, which its plugin cesia_sqlite.cmxs gives when it loads; empty before. *)
val sqlite3 : (string * (ctx -> t array -> t)) list ref

(** Loads that plugin, at the first call of sqlite3: [Error] says why it didn't. [bin/main.ml] sets it. *)
val sqlite_loader : (unit -> (unit, string) result) ref

(** std/sql's servers and lists of statements, which the SQLite plugin hands over: the native [name] ("sqlite3.Pool"...)
    of the plugin cesia_sqlnet.cmxs, loaded at the first; an Err with Code "library" if it can't load. *)
val sqlnet : string -> ctx -> t array -> t

val template : (ctx -> t array -> t) option ref   (** http.Template's filled, which cesia_template.cmxs gives when it loads. *)
(** std/image's natives, the module vips, by name, which its plugin cesia_image.cmxs gives when it loads; empty before. *)
val vips : (string * (Poll.t -> ctx -> t array -> t)) list ref

(** Loads that plugin, at the first call of vips. [bin/main.ml] sets it. *)
val image_loader : (unit -> (unit, string) result) ref

(** What a test's end does to that plugin: the fibers waiting for a worker forgotten. *)
val image_reset : (unit -> unit) ref

(** The worker of the plugin, [cesia image-worker FD THREADS MEMORY]: its shared memory, libvips' threads, its memory. *)
val image_worker : (int -> int -> int -> unit) ref

(** The code of std/debug's engine, which its plugin cesia_debug.cmxs gives when it loads: its natives, the test of a
    condition of a breakpoint, and the line editor of ReadLine on a terminal. *)
val debugger :
  ((string * t) list * (ctx -> int -> string -> (bool, string) result) * (string -> (unit -> char option) -> string option))
  option ref

(** Loads that plugin, at the first call of one of its natives: [Error] says why it didn't. [bin/main.ml] sets it. *)
val debug_loader : (unit -> (unit, string) result) ref
