(** The [c] module: calling C libraries from Cesia. A granted library is total trust. Without one, a program can't reach
    any memory outside its own blocks. *)

type t

(** The types of [direct], among those of a program. *)
type ty = I8 | U8 | I16 | U16 | I32 | U32 | I64 | U64 | F32 | F64 | Bool | Ptr | Text | Void | Callback | Aggregate of layout
and layout

val create : unit -> t

(** Forgets the fibers waiting to make a slow call: a test ended, and its fibers with it. *)
val reset : unit -> unit
val natives : t -> (string * Cesia.Types.t) list

(** The same file names in the lib/ of a release, beside the bin/ that holds the running binary, links followed; none outside
    a release. A path is never one of them. *)
val in_release : string list -> string list

(** The files to try for a library's short name and version, in order: the release's own first. *)
val candidates : string -> string option -> string list

(** [call_ints address args]: the int that the C function at [address] gives for up to 6 int arguments; for a function
    of no result, what its register holds. *)
val call_ints : int -> int array -> int

(** [call_text address first s last]: the same for the arguments [first], the address of [s]'s bytes and [last]. *)
val call_text : int -> int -> string -> int -> int

(** [direct ctx address args ret]: the C function at an address, which may call back, as a function of numbers, pointers
    included. A library must be open. *)
val direct : Cesia.Types.ctx -> int -> ty array -> ty -> int array -> int

(** A C callback, kept for good, that gives 0: it gets how to read its argument k, from 0. *)
val direct_callback : Cesia.Types.ctx -> ty array -> ((int -> int) -> unit) -> Cesia.Types.t

(** The address of a new block of this many bytes, which is never freed. *)
val room : int -> int

(** The [width] bytes at an address, as a number without a sign, and 8 bytes written at one. *)
val peek : int -> int -> int64

val poke : int -> int64 -> unit

(** A text of the bytes at an address. *)
val bytes_at : int -> int -> string

(** The address that a pointer from C holds, as c.Symbol gives one, or a panic. *)
val address_of : Cesia.Types.ctx -> Cesia.Types.t -> int
