(** The [sqlite3] module: the C side of SQLite, called from OCaml so that a batch of rows costs Cesia one call. Connections
    open with safe settings; statements are cached by text; rows come by batches as flat cells. [std/sql] builds on it. *)

val natives : (string * (Cesia.Types.ctx -> Cesia.Types.t array -> Cesia.Types.t)) list

(** std/sql's servers and lists of statements, by the full name of the native they stand for: [Plugin] sets it to
    [Cesia_sys.Sys_modules.sqlnet] when this plugin loads. *)
val servers : (string -> Cesia.Types.ctx -> Cesia.Types.t array -> Cesia.Types.t) option ref
