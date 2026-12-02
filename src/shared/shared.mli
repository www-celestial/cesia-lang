(** The memory that the workers of a server share (cesia run --workers): the tables that its program shares by their
    names (fiber.Table(most, shared = name)), their rate limits counted there, and the keys forgotten and the times
    emptied, which each worker applies to the values it keeps; the rings shared by name; the metrics of every worker. *)

(** A worker's, at its first shared table, ring or metric: the file at this path mapped (made by the first worker),
    written in this worker's column of [columns]; [None] if it can't be. *)
val attach : string -> column:int -> columns:int -> Cesia_sys.Sys_modules.shared option
