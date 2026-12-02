(* The plugin's entry: loaded by a worker at its first shared table, ring or metric, it gives the binary the memory that
   the workers share. *)
let () = Cesia_sys.Sys_modules.shared := Shared.attach
