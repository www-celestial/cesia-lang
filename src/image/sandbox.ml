(* The worker's walls, raised once libvips is loaded and warm, before the first byte of an image is read. Filled in below. *)
let enter ~memfd ~memory = ignore memfd; ignore memory; Ok ()
