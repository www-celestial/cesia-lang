(** The readings of a source that tools ask for, without running it: the natives cesia.Uses, cesia.Reads and
    cesia.SameTree, whose names the binary keeps (src/lib/tooling.ml). *)
open Types

(** [cesia.Uses(src)]: the paths of the uses of a source, as the loader reads them, or an Err of its Line and Message. *)
val uses : ctx -> t array -> t

(** [cesia.Reads(src)]: [{Name, Line, Column}] of each name the source reads and doesn't define, at its first place. *)
val reads : ctx -> t array -> t

(** [cesia.SameTree(a, b)]: whether two sources differ only by their spaces, line ends and comments. *)
val same_tree : ctx -> t array -> t
