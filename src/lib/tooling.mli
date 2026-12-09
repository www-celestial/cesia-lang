(** The module [cesia], for the tools of [src/tools/]: this Cesia's version and libraries, fingerprints, and readers of
    cesia.toml and of the uses of a source. *)
open Types

(** The natives of the module, given the libraries of this Cesia, names and sources. *)
val natives : libraries:(unit -> (string * string) list) -> (string * t) list

(** The documentation's code, which its plugin cesia_docs.cmxs gives when it loads: the natives Doc, DocNames and DocEntry by
    name, and cesia doc; and the codes of errors and the checks of cesia check (src/docs/). *)
type docs = {
  natives : (string * (ctx -> t array -> t)) list;
  command : home:(string -> string option) -> world -> string list -> int;
  wrap : world -> int -> unit;  (** at load, what an annotation with a Wrap labels in a module, wrapped *)
  check : world -> (string * int * Ast.func) list -> (string -> Pos.t -> bool -> Messages.t -> unit) -> unit;
      (** the checks of the files prepared, each (path, host, code), and what keeps what they find *)
  marks : world -> text:(string -> string) -> (string * Pos.t * bool * Messages.t) list -> t;  (** the records of cesia.Check *)
  describe : world option -> file:string -> string -> string option -> string * string option;
      (** an error's code, " [E0201]", and its hint, else a name near the one it names, else the help of its page *)
}

(** Set by the plugin when it loads. *)
val docs : docs option ref

(** Loads that plugin: [Error] says why it didn't. [bin/main.ml] sets it. *)
val docs_loader : (unit -> (unit, string) result) ref

(** The documentation's code, its plugin loaded at the first ask. *)
val docs_code : unit -> (docs, string) result
val docs_or_fail : ctx -> docs

(** At load, through the plugin, wraps what a module's labels with a Wrap are on (no plugin: an error at a label). *)
val labelled : world -> int -> unit
val program : (string * t) list
val texts : string list -> t
