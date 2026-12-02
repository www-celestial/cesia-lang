(* libvips, in the worker only: the parent never loads it. Each image made here is kept in [made] and unreferenced when
   the request ends, since an image holds the ones it is made from. *)

open Ffi

exception Error of string * string  (** a code of std/image, and libvips' words *)

let lib = ref 0
let fns : (string, int) Hashtbl.t = Hashtbl.create 128

let fn s =
  match Hashtbl.find_opt fns s with
  | Some a -> a
  | None -> let a = sym !lib s in Hashtbl.replace fns s a; a

let open_library () =
  let rec go reason = function
    | [] -> Stdlib.Error reason
    | path :: rest ->
      let h = dlopen path in
      if h <> 0 then (lib := h; Ok ()) else go (if reason = "" then dlerror () else reason) rest
  in
  go "" (Cesia_sys.C.candidates "vips" (Some "42"))

let last_error () =
  let t = cstring (c0 (fn "vips_error_buffer")) in
  ignore (c0 (fn "vips_error_clear"));
  String.trim t

let fail code = raise (Error (code, last_error ()))

(* A write that failed: libvips decodes as it writes, so a damaged file shows only then; its loaders and their libraries
   name themselves in the message ("jpegload_buffer: ...", "VipsJpeg: Premature end of input file", "tiff2vips: ...",
   "vipspng: libpng read error", "source: bad seek"). *)
let fail_lazy () =
  let m = last_error () in
  let has sub = let n = String.length m and k = String.length sub in
    let rec go i = i + k <= n && (String.sub m i k = sub || go (i + 1)) in go 0 in
  let read = List.exists has [ "load"; "VipsJpeg"; "2vips"; "Premature"; "Corrupt"; "read error"; "bad seek"; "Invalid input";
                               "truncated"; "out of data"; "Not a "; "decode" ] in
  raise (Error ((if read then "decode" else "encode"), m))

(* The images of the request, and the one cell where libvips writes an image it makes. *)
let made = ref []
let out = lazy (cells 4)
let keep p = made := p :: !made; p
let unref p = if p <> 0 then ignore (c1 (fn "g_object_unref") p)
let release () = List.iter unref !made; made := []

(* [op code name fixed args]: the operation name(args..., NULL), its image out of the cell; an Err of [code] when it fails. *)
let op ?(code = "decode") name ~fixed args =
  let cell = Lazy.force out in
  set_cell cell 0 0;
  let args = List.map (function `Out -> P cell | `A a -> a) args in
  if vcall (fn name) ~fixed (args @ [ P 0 ]) <> 0 then fail code;
  let img = Ffi.cell cell 0 in
  if img = 0 then fail code;
  keep img

let width img = int32 (Int64.of_int (c1 (fn "vips_image_get_width") img))
let height img = int32 (Int64.of_int (c1 (fn "vips_image_get_height") img))
let bands img = int32 (Int64.of_int (c1 (fn "vips_image_get_bands") img))
let format img = int32 (Int64.of_int (c1 (fn "vips_image_get_format") img))
let space img = int32 (Int64.of_int (c1 (fn "vips_image_get_interpretation") img))
let pages img = int32 (Int64.of_int (c1 (fn "vips_image_get_n_pages") img))
let page_height img = int32 (Int64.of_int (c1 (fn "vips_image_get_page_height") img))
let has_alpha img = int32 (Int64.of_int (c1 (fn "vips_image_hasalpha") img)) <> 0
let has img field = set 0 img; texts.(1) <- field; word (run (fn "vips_image_get_typeof") 2 2) <> 0

let get_int img field =
  if not (has img field) then None else
  let c = cells 1 in
  set 0 img; texts.(1) <- field; set 2 c;
  let r = int32 (run (fn "vips_image_get_int") 3 2) in
  let v = int32 (peek c 4) in
  free c;
  if r = 0 then Some v else None

let get_double img field =
  if not (has img field) then None else
  let c = cells 1 in
  set 0 img; texts.(1) <- field; set 2 c;
  let r = int32 (run (fn "vips_image_get_double") 3 2) in
  let v = Int64.float_of_bits (peek c 8) in
  free c;
  if r = 0 then Some v else None

(* A field as libvips writes it as text: for Exif, "6 (Right-top, Short, 1 components, 2 bytes)". *)
let get_text img field =
  if not (has img field) then None else
  let c = cells 1 in
  set 0 img; texts.(1) <- field; set 2 c;
  let r = int32 (run (fn "vips_image_get_as_string") 3 2) in
  let p = cell c 0 in
  free c;
  if r <> 0 || p = 0 then None
  else begin
    let s = cstring p in
    ignore (c1 (fn "g_free") p);
    Some s
  end

let get_blob img field =
  if not (has img field) then None else
  let c = cells 2 in
  set 0 img; texts.(1) <- field; set 2 c; set 3 (c + 8);
  let r = int32 (run (fn "vips_image_get_blob") 4 2) in
  let p = cell c 0 and n = cell c 1 in
  free c;
  if r <> 0 || p = 0 then None else Some (bytes_at p n)

(* The names of the fields of an image's header. *)
let fields img =
  let p = c1 (fn "vips_image_get_fields") img in
  let rec go k acc =
    let s = cell p k in
    if s = 0 then List.rev acc else go (k + 1) (cstring s :: acc)
  in
  let names = if p = 0 then [] else go 0 [] in
  if p <> 0 then ignore (c1 (fn "g_strfreev") p);
  names

let remove img field = set 0 img; texts.(1) <- field; ignore (run (fn "vips_image_remove") 2 2)
let set_blob img field data =
  set 0 img; texts.(1) <- field; texts.(2) <- data; set 3 (String.length data);
  ignore (run (fn "vips_image_set_blob_copy") 4 6)
let set_int img field v = set 0 img; texts.(1) <- field; set 2 v; ignore (run (fn "vips_image_set_int") 3 2)

(* An array of ints for a field, as "delay": vips_image_set_array_int(image, name, const int *array, n). *)
let set_ints img field values =
  let n = List.length values in
  let c = cells ((n / 2) + 2) in
  List.iteri (fun k v -> let w = Int64.logand (peek (c + (4 * k)) 8) 0xFFFFFFFF00000000L in
               poke (c + (4 * k)) (Int64.logor w (Int64.logand (Int64.of_int v) 0xFFFFFFFFL))) values;
  set 0 img; texts.(1) <- field; set 2 c; set 3 n;
  ignore (run (fn "vips_image_set_array_int") 4 2);
  free c

let get_ints img field =
  if not (has img field) then None else
  let c = cells 2 in
  set 0 img; texts.(1) <- field; set 2 c; set 3 (c + 8);
  let r = int32 (run (fn "vips_image_get_array_int") 4 2) in
  let p = cell c 0 and n = int32 (peek (c + 8) 4) in
  free c;
  if r <> 0 || p = 0 then None else Some (List.init (max 0 (min n 100_000)) (fun k -> int32 (peek (p + (4 * k)) 4)))

let areas = ref []

(* A VipsArrayDouble of a colour, for "background": freed with the request's images, as libvips keeps its own ref. *)
let doubles xs =
  let n = Array.length xs in
  let c = cells (max 1 n) in
  Array.iteri (fun k x -> poke (c + (8 * k)) (Int64.bits_of_float x)) xs;
  let a = c2 (fn "vips_array_double_new") c n in
  free c;
  areas := a :: !areas;
  a

let release_areas () = List.iter (fun a -> ignore (c1 (fn "vips_area_unref") a)) !areas; areas := []

(* The bytes of an encoded image: vips_image_write_to_buffer(in, ".webp[Q=80]", &buf, &len, NULL). *)
let write_to_buffer img suffix =
  let c = cells 2 in
  let r = vcall (fn "vips_image_write_to_buffer") ~fixed:4 [ P img; S suffix; P c; P (c + 8); P 0 ] in
  let p = cell c 0 and n = cell c 1 in
  free c;
  if r <> 0 || p = 0 then fail_lazy ();
  p, n

let g_free p = if p <> 0 then ignore (c1 (fn "g_free") p)

(* The pixels in memory, 8 bits a value: vips_image_write_to_memory(in, &size). *)
let write_to_memory img =
  let c = cells 1 in
  let p = c2 (fn "vips_image_write_to_memory") img c in
  let n = cell c 0 in
  free c;
  if p = 0 then fail_lazy ();
  p, n

let version () = cstring (c0 (fn "vips_version_string"))
let find_loader buf len = let p = c2 (fn "vips_foreign_find_load_buffer") buf len in if p = 0 then "" else cstring p
