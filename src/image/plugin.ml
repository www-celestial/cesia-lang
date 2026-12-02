(* The plugin's entry: loaded by the binary at the first call of vips, it gives the binary the natives' code; loaded by
   `cesia image-worker`, the worker's. *)
let () =
  Cesia_sys.Sys_modules.vips := Pool.natives;
  Cesia_sys.Sys_modules.image_reset := Pool.reset;
  Cesia_sys.Sys_modules.image_worker := Worker.start
