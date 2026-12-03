(** The documentation as cesia doc and the natives Doc, DocNames and DocEntry give it: the modules of Cesia and of the
    project, the names of a module, a name's entry, read from the sources when it is asked for. *)
open Types

(** [Doc(name)]: the documentation of a name, a module or a function, or missing. *)
val doc : ctx -> t array -> t

(** [DocNames(module)]: the names of a module; [DocNames()]: the modules. *)
val doc_names : ctx -> t array -> t

(** [cesia.DocEntry(name)]: [{Name, Module, Signature, Text, Parts, Examples, Builtin, File, Line}] of a name or a keyword, or
    missing. *)
val doc_entry : ctx -> t array -> t

(** [cesia doc]: the modules, the names of a module, or the documentation of a name. Gives the exit code. [home] gives the
    package of std/ of a name written without it, as list for Map, which the message names. *)
val command : home:(string -> string option) -> world -> string list -> int
