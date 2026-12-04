(* The units of a program as Plugin checks a plugin against them: read where the link left the globals map
   (Plugin.program_units, over the bytes that src/sys/stubs.c hands it), they are those that OCaml's runtime unmarshals
   from the same map, in the same order, with the same digests of interfaces and implementations (only the symbols,
   which no check reads, are left out). This test's own map is read: one of the same layout as Cesia's, of a smaller
   program. *)
type global = Cesia_sys.Plugin.global = { gname : string; crc_intf : string option; crc_impl : string option; syms : string list }

external whole : unit -> global list = "caml_natdynlink_getmap"
let read = Cesia_sys.Plugin.program_units

let () =
  let key g = (g.gname, g.crc_intf, g.crc_impl) in
  let units = List.map key (whole ()) and got = read () in
  let failures = ref 0 in
  let check name ok = if not ok then (incr failures; prerr_endline ("FAILED: " ^ name)) in
  check "the map holds Stdlib and this test" (List.exists (fun (n, _, _) -> n = "Stdlib") units && List.exists (fun (n, _, _) -> n = "Dune__exe__Plugin_test") units);
  check "as many units" (List.length units = List.length got);
  check "no symbol read" (List.for_all (fun g -> g.syms = []) got);
  List.iteri
    (fun i (n, intf, impl) ->
       match List.nth_opt got i with
       | Some g -> check ("unit " ^ n) (key g = (n, intf, impl))
       | None -> ())
    units;
  (* Read twice, the same units: nothing of the map is changed by a reading. *)
  check "read twice" (List.map key (read ()) = units);
  if !failures > 0 then exit 1;
  Printf.printf "plugin: %d units, read as unmarshalled\n" (List.length units)
