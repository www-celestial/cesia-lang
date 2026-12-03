(* The plugin's entry: loaded by the binary at the first call of sqlite3, it gives the binary the natives' code, and them
   the way to std/sql's servers. *)
let () =
  Sqlite.servers := Some Cesia_sys.Sys_modules.sqlnet;
  Cesia_sys.Sys_modules.sqlite3 := Sqlite.natives
