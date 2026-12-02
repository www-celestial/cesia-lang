(** Resolution: scopes, captures, definite assignment, tail positions. *)

(** What a file defines for its package: the name inside the core, the name to show, where, and whether it is a function. *)
val definitions : Ast.func -> (string * string * Pos.t * bool) list

(** The files of a package, with their paths: two of them can't define one name. [report] gets each error, which it raises by
    default; a check records it and goes on. *)
val check_package : ?report:(exn -> unit) -> (string * Ast.func) list -> unit

(** Fills in the [binding]s of file [fn], for the module of index [m]. The names in [keep] keep their cell index: a
    reload moves nothing for already compiled code. [peers] are the files of its package: their structs, interfaces and
    fields count as its own, and each name in [keep] lives in its cell. [is_type] says whether a name of another package is a
    struct or an interface, which a type or a pattern can name. [home] gives the package of std/ of a name that no file
    defines, which its message names. [report] gets each error as a {!Pos.Load_error}: it raises by default, and a check
    records it and goes on, a wrong name left unresolved. [outer] gives, for code run at a prompt, the variable of a name
    that code run there before holds: the top of the file assigns it in place, and makes no variable of its own. *)
val file :
  ?keep:string array -> ?peers:Ast.func list -> ?is_type:(Ast.binding -> bool) -> ?home:(string -> string option) ->
  ?report:(exn -> unit) -> ?outer:(string -> Ast.binding option) -> file:string -> m:int ->
  lookup:(string -> Ast.binding option) ->
  spaces:(string * (string -> Ast.binding option)) list -> Ast.func -> Ast.layout

(** The kinds a type names whatever the file defines or imports: Int, Float, Number, Bool, Text, Array, Dict, Function. *)
val kinds : string list

(** The fields of a constructor, which is how a struct looks once parsed, or [None] for another function. *)
val struct_fields : Ast.func -> (string * Ast.expr) array option

(** Applies a function to the direct subexpressions, without entering nested functions. *)
val children : (Ast.expr -> unit) -> Ast.expr -> unit

(** Says that parameter [k] must not be lent: the function can write it, reassign it or return it. *)
val keeps : Ast.func -> int -> bool
