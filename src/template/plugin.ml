(* The plugin's entry: loaded at the first call of filled (std/http's Template), it gives the binary its code. *)
let () = Tooling.template := Some [ "filled", Template.filled ]
