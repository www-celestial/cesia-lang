(* The plugin's entry: loaded at the first URL, handle or list of statements that the SQLite plugin finds none of its own,
   it adds its code to that plugin's, each under the full name of the native it stands for, "sqlite3.Pool"... *)
let () =
  Cesia_sys.Sys_modules.sqlite3 :=
    !Cesia_sys.Sys_modules.sqlite3 @ List.map (fun (name, f) -> "sqlite3." ^ name, f) Api.natives
