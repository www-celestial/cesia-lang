(** Loads a native plugin (.cmxs) as OCaml's Dynlink does, without the cost of linking Dynlink: checks that the plugin was
    built against this program's interfaces and implementations, and those of the plugins loaded before, then runs its
    modules. [global]: later plugins may call its code, as engines call Cesia_v1. [strict]: the engine of a native package,
    which may see no interface of Cesia but Cesia_v1, nor bring a module named as Cesia's, and whose every implementation
    must be here. [Error] says why it didn't load; nothing of the plugin ran then. *)
val load : ?global:bool -> ?strict:bool -> string -> (unit, string) result

(** [load] of the plugin [plugin] beside the binary, found from the binary itself with its links followed: in the lib/ of a
    release (with its licenses/Cesia.txt, as the C libraries), or in src/[dir]/ of a build. [Error] says why it didn't
    load. *)
val beside : ?global:bool -> string -> string -> (unit, string) result

(** A unit of the program or of a plugin: its name, the digests of its interface and of its implementation, its symbols. *)
type global = { gname : string; crc_intf : string option; crc_impl : string option; syms : string list }

(** The program's units, read where the link left them in the binary, without their symbols; [Not_found] for a map of
    another layout. *)
val program_units : unit -> global list
