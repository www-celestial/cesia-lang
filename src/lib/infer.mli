(** Inference: the types of a version's variables and nodes, and its return type. *)
open Types

(** The version for this signature: at most 8 per function, then the generic version. *)
val version_for : world -> proto -> ty array -> version

val generic_version : proto -> version
val make_version : proto -> ty array -> version

(** Arranges the arguments by parameter. *)
val bind_args : Ast.func -> Ast.arg array -> (Ast.expr option array, Messages.t) result

(** Fills in [tv], [tn], [ret], [map] and [frame]. *)
val run : world -> version -> unit

(** Loads the package of module [m] if it waits ({!Loader}), before what reads its cells. *)
val load : world -> int -> unit

(** Does a function give no number; with [load] (the default), a waiting package whose entry doesn't say loads first. *)
val gives_no_number : ?load:bool -> world -> Ast.func -> bool

(** Loads every waiting package that function [f] of module [pm] names, but inside the functions it holds: [run] does it
    first, so no code is inferred, compiled or made native before the packages it names are there. *)
val needs : world -> Ast.func -> int -> unit
