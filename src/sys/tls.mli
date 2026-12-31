(** The natives of std/tls that touch a connection's OpenSSL objects: each makes its calls in one go, since a fiber may
    give its turn to another between two calls of a program, which could use the same memory, close the connection or
    leave an error in OpenSSL's queue. *)

val natives : (string * Cesia.Types.t) list
