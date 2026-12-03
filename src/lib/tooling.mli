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
}

(** Set by the plugin when it loads. *)
val docs : docs option ref

(** Loads that plugin: [Error] says why it didn't. [bin/main.ml] sets it. *)
val docs_loader : (unit -> (unit, string) result) ref

(** The documentation's code, its plugin loaded at the first ask. *)
val docs_code : unit -> (docs, string) result

(** http.Template's native filled (std/http) by name, which its plugin cesia_template.cmxs gives when it
    loads. *)
val template : (string * (ctx -> t array -> t)) list option ref

(** Loads that plugin: [Error] says why it didn't. [bin/main.ml] sets it. *)
val template_loader : (unit -> (unit, string) result) ref

(** The native of std/http of that name and number of arguments, its code found in the plugin at its first call. *)
val template_native : string -> int -> string * t
