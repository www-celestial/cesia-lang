(** The reader of the documentation in the sources, which cesia test and cesia.Definitions need: the rest of it, cesia doc
    and the natives Doc, DocNames and DocEntry, is the plugin cesia_docs.cmxs (src/docs/). A [(** *)] documents what it
    belongs to: the definition whose body it opens, or the one-line definition at the end of whose line or just above which
    it is; a field, a parameter or the result at the end of its line. Natives have no source: [std/natives.ce] holds a
    [(** *)] for each, whose first line is its signature. *)
open Types

(** A documented name: its [lines], numbered from 1, are those of its documentation; its [parts] document its fields,
    parameters and result; [file] and [line] are where it is defined. *)
type entry = {
  name : string;
  signature : string;
  text : string;
  lines : (int * string) list;
  parts : (string * string) list;
  file : string;
  line : int;
}

(** The documented names of a source, in their order. *)
val entries : ?file:string -> string -> entry list

(** The lines of a block of documentation, newest first, as one text. *)
val text_of_block : string list -> string

(** What the first [(** *)] of a source, before any code, says its module is for, or "". *)
val module_text : string -> string

(** [Some rest] when the text starts with the prefix. *)
val drop_prefix : string -> string -> string option

(** The files of std/ that are the language, not libraries: the documentation of the natives and of the keywords. *)
val language : string list

(** The lines of a documentation that are examples, indented under its text, each with its line number: those of the
    [(** *)] at the top of the file first, then those of its names. *)
val examples : string -> (int * string) list

(** [cesia.Definitions(source)]: an Ok of what a source defines at its top, as the parser reads it, each [{Name, Owner,
    Kind, Line, Column, Signature, Text}]; an Err of [{Line, Message}] for a source that doesn't read. *)
val definitions : ctx -> t array -> t
