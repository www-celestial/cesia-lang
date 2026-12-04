(* What OCaml's Dynlink does for one native plugin, through the same primitives of the runtime: the library itself, linked
   in, would cost every start-up its initialisation, about 100,000 instructions. The types are those of OCaml 5.5
   (Cmxs_format and the globals map of the link), checked by the plugin's magic number before anything else is read. *)

type handle

type unit_ = {
  name : string;
  crc : string;
  imports_cmi : (string * string option) list;
  imports_cmx : (string * string option) list;
  defines : string list;
}

type header = { magic : string; units : unit_ list }
type global = { gname : string; crc_intf : string option; crc_impl : string option; syms : string list }

external ndl_open : string -> bool -> handle * header = "caml_natdynlink_open"
external ndl_register : handle -> string array -> unit = "caml_natdynlink_register"
external ndl_run : handle -> string -> unit = "caml_natdynlink_run"
external ndl_getmap : unit -> global list = "caml_natdynlink_getmap"
external globals_map : unit -> (int, Bigarray.int8_unsigned_elt, Bigarray.c_layout) Bigarray.Array1.t = "cesia_globals_map"

(* The program's units as OCaml unmarshals them from the globals map of the link, read where it lies (stubs.c) by the
   codes of intext.h that such a list holds, their symbols skipped, as no check reads them: caml_natdynlink_getmap
   unmarshals it whole, symbols too. Not_found for a map of another layout, which [ndl_getmap] reads. *)
let program_units () =
  let m = globals_map () in
  let len = Bigarray.Array1.dim m in
  let byte i = if i < len then Bigarray.Array1.unsafe_get m i else raise Not_found in
  let count = if len = 0 then raise Not_found else (byte 8 lsl 24) lor (byte 9 lsl 16) lor (byte 10 lsl 8) lor byte 11 in
  (* each object's place by its number (a byte at least each), for the strings shared later; [n] of them; [p]: next byte *)
  let count = min count len in
  let places = Bytes.create (4 * count) and n = ref 0 and p = ref 20 and at = ref 0 and size = ref 0 in
  let next () = let c = byte !p in incr p; c in
  let obj i = if !n >= count then raise Not_found; Bytes.set_int32_le places (4 * !n) (Int32.of_int i); incr n in
  let block size = if next () <> 0x80 + (size lsl 4) then raise Not_found; obj (!p - 1) in
  (* a string, new or shared: its bytes from [!at], [!size] of them *)
  let span () =
    let c = next () in
    let shared = c = 0x04 || c = 0x05 in
    if shared then begin
      let d = next () in
      let d = if c = 0x05 then (d lsl 8) lor next () else d in
      if d = 0 || d > !n then raise Not_found;
      at := Int32.to_int (Bytes.get_int32_le places (4 * (!n - d)))
    end
    else (at := !p - 1; obj !at);
    let c = byte !at in
    if c >= 0x20 && c < 0x40 then (size := c land 31; incr at)
    else if c = 0x09 then (size := byte (!at + 1); at := !at + 2)
    else raise Not_found;
    if !at + !size > len then raise Not_found;
    if not shared then p := !at + !size
  in
  let text () = span (); Bytes.unsafe_to_string (Bytes.init !size (fun i -> Char.unsafe_chr (byte (!at + i)))) in
  let digest () = if byte !p = 0x40 then (incr p; None) else (block 1; Some (text ())) in
  let rec skip () = if byte !p = 0x40 then incr p else (block 2; span (); skip ()) in
  let rec units acc =
    if byte !p = 0x40 then if !p + 1 = len then List.rev acc else raise Not_found
    else begin
      block 2; block 4;
      let gname = text () in let crc_intf = digest () in let crc_impl = digest () in
      skip ();
      units ({ gname; crc_intf; crc_impl; syms = [] } :: acc)
    end
  in
  units []

(* Config.cmxs_magic_number of OCaml 5.5: another OCaml writes other headers, which this reading would get wrong. *)
let magic = "Caml1999D037"

(* The units of the plugins loaded so far, and the file of each: a later plugin is checked against them, as against the
   program's own. *)
let loaded : (string, global * string) Hashtbl.t = Hashtbl.create 16

let reserved name = String.starts_with ~prefix:"Cesia" name
let frozen name = name = "Cesia_v1" || String.starts_with ~prefix:"Cesia_v1_" name

(* The plugin's units against the program's: each interface it was compiled with, and each implementation it calls, the
   program's own, else the plugin is from another build. [strict], for the engine of a native package: none of its units
   is named as Cesia's, it sees no interface of Cesia's but the frozen ones, and every implementation it calls is there. *)
let consistent ~strict units =
  let program = Hashtbl.create 256 in
  let map = try program_units () with Not_found -> ndl_getmap () in
  List.iter (fun g -> Hashtbl.replace program g.gname g) map;
  Hashtbl.iter (fun name (g, _) -> Hashtbl.replace program name g) loaded;
  let ours = Hashtbl.create 16 in
  List.iter (fun u -> Hashtbl.replace ours u.name u.crc) units;
  let intf (name, crc) =
    match crc, Hashtbl.find_opt program name with
    | _ when strict && reserved name && not (frozen name || Hashtbl.mem ours name) -> Error ("it uses " ^ name ^ ", inside Cesia")
    | Some c, Some { crc_intf = Some c'; _ } when c <> c' -> Error ("interface of " ^ name ^ " differs")
    | _ -> Ok ()
  in
  let impl (name, crc) =
    match crc, Hashtbl.find_opt ours name, Hashtbl.find_opt program name with
    | None, None, None when strict -> Error (Cesia.Messages.engine_lacks name).text
    | None, _, _ -> Ok ()
    | Some c, Some c', _ -> if c = c' then Ok () else Error ("implementation of " ^ name ^ " differs")
    | Some c, None, Some { crc_impl = Some c'; _ } -> if c = c' then Ok () else Error ("implementation of " ^ name ^ " differs")
    | Some _, None, _ -> Error (Cesia.Messages.engine_lacks name).text
  in
  let rec all f = function [] -> Ok () | x :: rest -> (match f x with Ok () -> all f rest | e -> e) in
  all
    (fun u ->
       match Hashtbl.find_opt loaded u.name with
       | Some (_, path) -> Error (u.name ^ " came already with " ^ path)
       | None when Hashtbl.mem program u.name -> Error (u.name ^ " is in the program already")
       | None when strict && reserved u.name -> Error (u.name ^ " is a name of Cesia")
       | None -> (match all intf u.imports_cmi with Ok () -> all impl u.imports_cmx | e -> e))
    units

let load ?(global = false) ?(strict = false) path =
  match ndl_open path global with
  | exception e -> Error (Printexc.to_string e)
  | handle, header ->
    if header.magic <> magic then Error "made by another OCaml"
    else begin
      match consistent ~strict header.units with
      | Error _ as e -> e
      | Ok () ->
        ndl_register handle (Array.of_list ("_shared_startup" :: List.concat_map (fun u -> u.defines) header.units));
        List.iter
          (fun u ->
             let g = { gname = u.name; crc_intf = Option.join (List.assoc_opt u.name u.imports_cmi); crc_impl = Some u.crc; syms = [] } in
             Hashtbl.replace loaded u.name (g, path))
          header.units;
        (match
           ndl_run handle "_shared_startup";
           List.iter (fun u -> List.iter (ndl_run handle) u.defines) header.units
         with
         | () -> Ok ()
         | exception e -> Error ("its initialisation raised " ^ Printexc.to_string e))
    end

let beside ?global dir plugin =
  let found =
    match Unix.realpath Sys.executable_name with
    | exception Unix.Unix_error _ -> None
    | exe ->
      let bin = Filename.dirname exe in
      let up = Filename.dirname bin in
      let lib = Filename.concat up "lib" and build = Filename.concat (Filename.concat up dir) plugin in
      if Filename.basename bin <> "bin" then None
      else if Sys.file_exists (Filename.concat lib "licenses/Cesia.txt") then Some (Filename.concat lib plugin)
      else if Sys.file_exists build then Some build
      else None
  in
  match found with
  | None -> Error ("no " ^ plugin ^ " beside the binary")
  | Some path -> Result.map_error (fun m -> path ^ ": " ^ m) (load ?global path)
