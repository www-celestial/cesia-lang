(** The module [cesia], for the tools of [src/tools/]: this Cesia's version and libraries, fingerprints, and readers of
    cesia.toml and of the uses of a source. *)
open Types

(** The natives of the module, given the libraries of this Cesia, names and sources. *)
val natives : libraries:(unit -> (string * string) list) -> (string * t) list

(** The documentation's code, which its plugin cesia_docs.cmxs gives when it loads: the natives Doc, DocNames and DocEntry by
    name, and cesia doc. *)
type docs = {
  natives : (string * (ctx -> t array -> t)) list;
  command : home:(string -> string option) -> world -> string list -> int;
  wrap : world -> int -> unit;  (** at load, what an annotation with a Wrap labels in a module, wrapped *)
}

(** Set by the plugin when it loads. *)
val docs : docs option ref

(** Loads that plugin: [Error] says why it didn't. [bin/main.ml] sets it. *)
val docs_loader : (unit -> (unit, string) result) ref

(** The documentation's code, its plugin loaded at the first ask. *)
val docs_code : unit -> (docs, string) result

(** At load, through the plugin, wraps what an annotation that has a Wrap labels in a module; then the natives of std/program. *)
val labelled : world -> int -> unit
val program : (string * t) list
