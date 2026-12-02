(** The loaded form of a package, kept between runs, so that a package unchanged since the last run is not lexed, parsed
    or resolved again. An entry is untrusted bytes: its head is decoded only once its checksum and what it was made from
    are checked, the record of a body only once its own checksum is, at the first need of that body, by a decoder that
    raises on anything wrong, and any failure only means that the package, or that body, loads as without it. *)

(** The checksum of an entry, XXH64 with seed 0, of [len] bytes of a text from [off]. *)
val checksum : string -> int -> int -> int64

(** Where entries are kept, which the binary gives: its build, which an entry must name, and how an entry is replaced by
    its name and found by it, as its size and a function that copies [len] of its bytes from [off], raising
    [Invalid_argument] past its end; each fails in silence. Without it, nothing is cached. *)
type store = { build : string; map : string -> (int * (int -> int -> string)) option; write : string -> string -> unit }

val store : store option ref

(** Where the entry of a package goes, and what it must match: its sources and the nesting limit. *)
type slot

(** The slot of a package, from its key in the loaded packages and its sources, or [None] when it isn't cached: no build,
    no cache folder, or sources too small to be worth it. [fixed src] is the length of a text of the binary itself,
    which is not read, and [None] for another source. *)
val slot : key:string -> nesting:int -> fixed:(string -> int option) -> (string * string) list -> slot option

(** The place of a package among the modules: a binding is kept relative to it, as the modules have other numbers in
    another run. [used] is the module of each use of its files, in order; [package] the modules of a module's package. *)
type place = { first : int; count : int; natives : int option; used : int array; package : int -> int array }

(** What a use of a file says: the path, the alias, its place, the names the file reads from it, and those its braces list. *)
type use = { upath : string; ualias : string; upos : Pos.t; unames : string list; uimports : string list }

(** An entry that matches its slot, its uses read. *)
type saved

val read : slot -> saved option

(** The uses of each file, in order. *)
val uses : saved -> use list array

(** The questions that resolving a package asked about other modules, with their answers: a name of the package's
    lookup, a name of a package that file [i] uses by an alias, whether a binding is a type. *)
type log

val log : unit -> log
val lookup : log -> (string -> Ast.binding option) -> string -> Ast.binding option
val space : log -> int -> string -> (string -> Ast.binding option) -> string -> Ast.binding option
val is_type : log -> (Ast.binding -> bool) -> Ast.binding -> bool

(** What an entry says of its package before its trees: whether its top level may run at the first code that names the
    package instead of at its use, or never ({!inert}), and for each file the names of its cells, each with what it holds:
    0 a variable, 1 a function, 2 a struct, 3 an interface, 4 a function that gives no number. *)
type index = { inert : bool; files : (string array * int array) array }

(** Asks the questions of the entry again: its index when every answer is the same, else [None]. Then [decode] gives the
    trees of each file and their layouts, at once or later in the run; [again], the tree of each file resolved again from
    its source, for a body whose record doesn't read. *)
val asked :
  saved -> place -> lookup:(string -> Ast.binding option) -> spaces:(string * (string -> Ast.binding option)) list array ->
  is_type:(Ast.binding -> bool) -> index option

val decode : saved -> index -> again:(unit -> Ast.func list) -> (Ast.func * Ast.layout) list option

(** [f], its body read: a function read from an entry gets the names of its variables and those that can be read unset
    with its body, at its first need, and has none before. *)
val ready : Ast.func -> Ast.func

(** Keeps a package just resolved, to save when the run ends: its uses, the questions asked and its trees; [quiet], asked
    then, says which of its functions give no number. *)
val write : slot -> place -> log -> use list array -> (Ast.func * Ast.layout) list -> quiet:(Ast.func -> bool) -> unit

(** Some entry waits to be saved. *)
val pending : unit -> bool

(** Saves the entries that wait. *)
val save : unit -> unit
