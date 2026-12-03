(* The worker: `cesia image-worker FD THREADS MEMORY`, started by the parent (pool.ml) with its requests on standard
   input, its answers on standard output, and FD the shared memory that holds the bytes of the sources and of the answer.
   It loads libvips, warms what loads lazily (codecs, fonts), then shuts itself in (sandbox.ml) before it reads the first
   byte of an image: no file it may open but fonts, no network, no other program, bounded memory.

   A request is a program for a stack of pictures: [load 1 ...] pushes the picture of source 1, [resize ...] changes the
   picture on top, [compose ...] lays the top picture on the one below, and one last instruction answers: [encode],
   [info], [metadata], [pixels], [blurhash] or [version]. libvips makes nothing until the answer asks for pixels, so the
   whole program runs as one pass over the image, by strips, on [THREADS] threads. *)

open Ffi

(* A picture: one image per frame, as a still image is an animation of one frame. *)
type pic = {
  frames : int array;  (** VipsImage pointers *)
  delays : int array;  (** milliseconds per frame; empty for a still image *)
  loop : int;  (** 0: for ever *)
  source : string;  (** "jpeg", ..., or "new", "text", "pixels" *)
  orientation : int;  (** Exif's, before it was applied *)
  pages : int;  (** in the file *)
}

let bad m = raise (Vips.Error ("args", m))

(* The shared memory, mapped here as large as the parent says it is, or as this worker grew it for an answer. *)
let memfd = ref (-1)
let region = ref 0
let region_size = ref 0

let map size =
  if size > !region_size then begin
    if !region <> 0 then Libc.munmap !region !region_size;
    region := 0;
    region_size := 0;
    match Libc.mmap !memfd size with
    | Some a -> region := a; region_size := size
    | None -> raise (Vips.Error ("memory", "the shared memory can't be mapped"))
  end

(* The bytes at [p], [n] of them, put in the shared memory at [at], which grows to hold them. *)
let put_at at p n =
  let need = at + n in
  if need > Libc.size_of !memfd then begin
    let size = (need + 0xFFFFF) land lnot 0xFFFFF in
    if not (Libc.grow !memfd size) then raise (Vips.Error ("memory", "the answer doesn't fit in the memory allowed"))
  end;
  map need;
  ignore (c3 !memcpy (!region + at) p n)

(* The program, read value by value. *)
type cursor = { vs : Wire.v array; mutable at : int }

let next c =
  if c.at >= Array.length c.vs then bad "a program cut short";
  let v = c.vs.(c.at) in
  c.at <- c.at + 1;
  v

let peek c = if c.at < Array.length c.vs then c.vs.(c.at) else Wire.None
let int c = match next c with Wire.Int n -> n | v -> bad ("a number of pixels, not " ^ Wire.show v)
let opt_int c = match next c with Wire.Int n -> Some n | Wire.None -> None | v -> bad ("a number, not " ^ Wire.show v)
let num c = match next c with Wire.Int n -> float_of_int n | Wire.Float x -> x | v -> bad ("a number, not " ^ Wire.show v)
let text c = match next c with Wire.Text s -> s | v -> bad ("a text, not " ^ Wire.show v)
let flag c = match next c with Wire.Bool b -> b | v -> bad ("true or false, not " ^ Wire.show v)

(* A colour: red, green, blue from 0 to 255, alpha from 0 (clear) to 255. *)
let colour c = let r = num c in let g = num c in let b = num c in let a = num c in [| r; g; b; a |]

(* libvips' enums, as its headers number them. *)
let access_random = 0 and access_sequential = 1
let fail_on_error = 2
let srgb = 22 and b_w = 1 and cmyk = 15 and rgb16 = 25 and grey16 = 26
let uchar = 0
let extend_background = 5
let size_both = 0 and size_down = 2 and size_force = 3

let kernel = function
  | "nearest" -> 0 | "linear" -> 1 | "cubic" -> 2 | "mitchell" -> 3 | "lanczos2" -> 4 | "lanczos3" -> 5
  | "mks2013" -> 6 | "mks2021" -> 7
  | k -> bad ("no kernel " ^ k)

let interesting = function
  | "center" -> Some 1 | "entropy" -> Some 2 | "attention" -> Some 3
  | _ -> None

(* A compass point: libvips' direction, and the fractions of the room left of the picture and above it. *)
let gravity = function
  | "center" -> 0, 0.5, 0.5
  | "top" -> 1, 0.5, 0. | "right" -> 2, 1., 0.5 | "bottom" -> 3, 0.5, 1. | "left" -> 4, 0., 0.5
  | "top-right" -> 5, 1., 0. | "bottom-right" -> 6, 1., 1. | "bottom-left" -> 7, 0., 1. | "top-left" -> 8, 0., 0.
  | p -> bad ("no position " ^ p)

let blend = function
  | "over" -> 2 | "add" -> 12 | "multiply" -> 14 | "screen" -> 15 | "overlay" -> 16 | "darken" -> 17
  | "lighten" -> 18 | "difference" -> 23 | "exclusion" -> 24 | "soft-light" -> 22 | "hard-light" -> 21
  | m -> bad ("no blend mode " ^ m)

(* The loaders, by the format the parent read in the first bytes: only these, the rest of libvips' are blocked. *)
let loader = function
  | "jpeg" -> "vips_jpegload_buffer", "VipsForeignLoadJpegBuffer"
  | "png" -> "vips_pngload_buffer", "VipsForeignLoadPngBuffer"
  | "webp" -> "vips_webpload_buffer", "VipsForeignLoadWebpBuffer"
  | "avif" | "heic" -> "vips_heifload_buffer", "VipsForeignLoadHeifBuffer"
  | "jxl" -> "vips_jxlload_buffer", "VipsForeignLoadJxlBuffer"
  | "gif" -> "vips_gifload_buffer", "VipsForeignLoadNsgifBuffer"
  | "tiff" -> "vips_tiffload_buffer", "VipsForeignLoadTiffBuffer"
  | "svg" -> "vips_svgload_buffer", "VipsForeignLoadSvgBuffer"
  | f -> raise (Vips.Error ("format", "no loader for " ^ f))

let can_animate = function "gif" | "webp" | "avif" | "heic" | "tiff" -> true | _ -> false
let loaders = List.map (fun f -> snd (loader f)) [ "jpeg"; "png"; "webp"; "avif"; "jxl"; "gif"; "tiff"; "svg" ]
(* The savers, by the format asked: only these, the rest of libvips' are blocked. *)
let saver = function
  | "jpeg" -> Some "VipsForeignSaveJpegBuffer" | "png" -> Some "VipsForeignSavePngBuffer"
  | "webp" -> Some "VipsForeignSaveWebpBuffer" | "avif" -> Some "VipsForeignSaveHeifBuffer"
  | "jxl" -> Some "VipsForeignSaveJxlBuffer" | "gif" -> Some "VipsForeignSaveCgifBuffer" | "tiff" -> Some "VipsForeignSaveTiffBuffer"
  | _ -> None

let savers = List.filter_map saver [ "jpeg"; "png"; "webp"; "avif"; "jxl"; "gif"; "tiff" ]

(* A codec this libvips was built without: Arch's and Homebrew's have them all; the one a release holds, sharp's, has no
   JPEG XL. Said by name, as an Err of Code "format", before anything is read or made. *)
let format_name = function
  | "jpeg" -> "JPEG" | "png" -> "PNG" | "webp" -> "WebP" | "avif" -> "AVIF" | "heic" -> "HEIC" | "jxl" -> "JPEG XL"
  | "gif" -> "GIF" | "tiff" -> "TIFF" | "svg" -> "SVG" | f -> f

let built cls = t1 (Vips.fn "g_type_from_name") cls <> 0

let without verb format =
  raise (Vips.Error ("format", Printf.sprintf "libvips %s %s no %s: it was built without it" (Vips.version ()) verb (format_name format)))

(* The sources of the request: their place in the shared memory. *)
let sources : (int * int) array ref = ref [||]

let source k =
  if k < 1 || k > Array.length !sources then bad "no such source";
  let off, len = !sources.(k - 1) in
  !region + off, len

(* [open_source] gives the image of a source as its loader reads it, lazily: the header only, for now. *)
let open_source buf len format ~animated ~dpi ~access =
  let fname, nick = loader format in
  if not (built nick) then without "reads" format;
  (* libvips must read the same format in these bytes: a file whose first bytes say JPEG and that a loader of libvips
     takes for something else is refused. *)
  let found = Vips.find_loader buf len in
  if found <> nick then
    raise (Vips.Error ("format", Printf.sprintf "these bytes are no %s for libvips (%s)" format (if found = "" then "no loader" else found)));
  let opts =
    [ `A (name "access"); `A (I access); `A (name "fail_on"); `A (I fail_on_error) ]
    @ (if animated && can_animate format then [ `A (name "n"); `A (I (-1)) ] else [])
    @ if format = "svg" then [ `A (name "dpi"); `A (D dpi) ] else []
  in
  Vips.op fname ~fixed:3 ([ `A (P buf); `A (L len); `Out ] @ opts)

let orientation img = match Vips.get_int img "orientation" with Some o when o >= 1 && o <= 8 -> o | _ -> 1
let pages_of img = match Vips.get_int img "n-pages" with Some n when n >= 1 -> n | _ -> 1

(* The frames of an image that holds them one above the other, page-height pixels each. *)
let split img =
  let w = Vips.width img and h = Vips.height img in
  let ph = Vips.page_height img in
  if ph <= 0 || ph >= h || h mod ph <> 0 then [| img |]
  else Array.init (h / ph) (fun k -> Vips.op "vips_extract_area" ~fixed:6 [ `A (P img); `Out; `A (I 0); `A (I (k * ph)); `A (I w); `A (I ph) ])

let delays_of img n =
  match Vips.get_ints img "delay" with
  | Some ds when List.length ds >= n -> Array.of_list (List.filteri (fun k _ -> k < n) ds)
  | _ -> Array.make n 100

let map_frames f p = { p with frames = Array.map f p.frames }

(* An alpha band, if the picture has none: opaque. *)
let with_alpha img = if Vips.has_alpha img then img else Vips.op "vips_bandjoin_const1" ~fixed:3 [ `A (P img); `Out; `A (D 255.) ]

(* The colour as the bands of the image take it: grey for one or two bands, without alpha when it has none. *)
let colour_for img (c : float array) =
  let grey = Vips.bands img <= 2 in
  let base =
    if grey then
      let red = 0.2126 *. c.(0) and green = 0.7152 *. c.(1) and blue = 0.0722 *. c.(2) in
      [| red +. green +. blue |]
    else [| c.(0); c.(1); c.(2) |]
  in
  if Vips.has_alpha img then Array.append base [| c.(3) |] else base

let background img c = [ `A (name "background"); `A (P (Vips.doubles (colour_for img c))) ]

(* Room around an image, the image placed by its compass point: vips_gravity. *)
let pad img w h pos c =
  let dir, _, _ = gravity pos in
  let img = if c.(3) < 255. then with_alpha img else img in
  Vips.op "vips_gravity" ~fixed:5
    ([ `A (P img); `Out; `A (I dir); `A (I w); `A (I h); `A (name "extend"); `A (I extend_background) ] @ background img c)

(* The part of [w] x [h] of an image, placed by its compass point. *)
let cut img w h pos =
  let iw = Vips.width img and ih = Vips.height img in
  let w = min w iw and h = min h ih in
  if w = iw && h = ih then img
  else begin
    let _, fx, fy = gravity pos in
    let left = int_of_float (Float.round (fx *. float_of_int (iw - w))) and top = int_of_float (Float.round (fy *. float_of_int (ih - h))) in
    Vips.op "vips_extract_area" ~fixed:6 [ `A (P img); `Out; `A (I left); `A (I top); `A (I w); `A (I h) ]
  end

let scaled img sx sy k =
  if sx = 1. && sy = 1. then img
  else Vips.op "vips_resize" ~fixed:3 [ `A (P img); `Out; `A (D sx); `A (name "vscale"); `A (D sy); `A (name "kernel"); `A (I k) ]

(* The scales of a resize, from the size asked: a side not given follows the other. *)
let scales iw ih w h fit enlarge =
  let fw = Option.map float_of_int w and fh = Option.map float_of_int h in
  let iw = float_of_int iw and ih = float_of_int ih in
  let cap s = if enlarge then s else Float.min s 1. in
  match fit, fw, fh with
  | _, None, None -> 1., 1.
  | "fill", Some w, Some h -> w /. iw, h /. ih
  | ("fill" | "inside" | "cover" | "contain"), Some w, None -> let s = cap (w /. iw) in s, s
  | ("fill" | "inside" | "cover" | "contain"), None, Some h -> let s = cap (h /. ih) in s, s
  | ("inside" | "contain"), Some w, Some h -> let s = cap (Float.min (w /. iw) (h /. ih)) in s, s
  | "cover", Some w, Some h -> let s = cap (Float.max (w /. iw) (h /. ih)) in s, s
  | f, _, _ -> bad ("no fit " ^ f)

let resize_image img w h fit pos k enlarge c =
  let iw = Vips.width img and ih = Vips.height img in
  let sx, sy = scales iw ih w h fit enlarge in
  let r = scaled img sx sy k in
  match fit, w, h with
  | "cover", Some w, Some h ->
    (match interesting pos with
     | Some i when Vips.width r > w || Vips.height r > h ->
       Vips.op "vips_smartcrop" ~fixed:4
         [ `A (P r); `Out; `A (I (min w (Vips.width r))); `A (I (min h (Vips.height r))); `A (name "interesting"); `A (I i) ]
     | Some _ -> r
     | None -> cut r w h pos)
  | "contain", Some w, Some h -> pad r (max w (Vips.width r)) (max h (Vips.height r)) (if interesting pos <> None then "center" else pos) c
  | _ -> r

(* Loads a source. A resize right after it, of a still image by the usual kernel, is made by vips_thumbnail_buffer, which
   asks the decoder for a smaller image first (JPEG's DCT scaling, WebP's and HEIF's own), the shrink-on-load that makes
   libvips fast and lean (libvips' docs, "How it works"). *)
let load ~most c =
  let k = int c in
  let format = text c in
  let animated = flag c in
  let dpi = num c in
  let max_pixels = Option.value (opt_int c) ~default:most in
  let max_frames = int c in
  let buf, len = source k in
  let head = open_source buf len format ~animated:false ~dpi ~access:access_random in
  let w = Vips.width head and h = Vips.height head in
  let pages = pages_of head in
  let loaded = if animated && can_animate format then pages else 1 in
  if animated && pages > max_frames then
    raise (Vips.Error ("frames", Printf.sprintf "%d frames, more than the %d allowed" pages max_frames));
  (* The product of the sides, the frames counted, before a single pixel is decoded: a bomb of a few kilobytes that says
     it holds 100,000 x 100,000 pixels stops here. *)
  if w <= 0 || h <= 0 || w > max_pixels / h || w * h > max_pixels / loaded then
    raise (Vips.Error ("pixels", Printf.sprintf "%d x %d pixels%s, more than the %d allowed" w h
                                   (if loaded > 1 then Printf.sprintf " x %d frames" loaded else "") max_pixels));
  let orient = orientation head in
  let fusable =
    match peek c with
    | Wire.Text "resize" when loaded = 1 ->
      let at = c.at in
      c.at <- at + 1;
      let rw = opt_int c in
      let rh = opt_int c in
      let fit = text c in
      let pos = text c in
      let kern = text c in
      let enlarge = flag c in
      let bg = colour c in
      let ow, oh = if orient >= 5 then h, w else w, h in
      let plain = kern = "lanczos3" && (rw <> None || rh <> None) in
      let fits =
        match fit, rw, rh with
        | "inside", _, _ -> true
        | "fill", Some _, Some _ -> true
        | "cover", Some a, Some b -> interesting pos <> None && ow >= a && oh >= b
        | _ -> false
      in
      ignore bg;
      if plain && fits then Some (rw, rh, fit, pos, enlarge)
      else (c.at <- at; None)
    | _ -> None
  in
  let pic frames delays loop = { frames; delays; loop; source = format; orientation = orient; pages } in
  match fusable with
  | Some (rw, rh, fit, pos, enlarge) ->
    let big = 10_000_000 in
    let width = Option.value rw ~default:big and height = Option.value rh ~default:big in
    let size = if fit = "fill" then size_force else if enlarge then size_both else size_down in
    let crop = if fit = "cover" then [ `A (name "crop"); `A (I (Option.get (interesting pos))) ] else [] in
    let opts = if format = "svg" then Printf.sprintf "[dpi=%g,fail_on=error]" dpi else "[fail_on=error]" in
    let img =
      Vips.op "vips_thumbnail_buffer" ~fixed:4
        ([ `A (P buf); `A (L len); `Out; `A (I width); `A (name "height"); `A (I height); `A (name "size"); `A (I size);
           `A (name "option_string"); `A (S opts) ] @ crop)
    in
    pic [| img |] [||] 0
  | None ->
    if loaded = 1 then begin
      let img = if orient <> 1 then Vips.op "vips_autorot" ~fixed:2 [ `A (P head); `Out ] else head in
      pic [| img |] [||] 0
    end
    else begin
      let all = open_source buf len format ~animated:true ~dpi ~access:access_random in
      let frames = split all in
      pic frames (delays_of all (Array.length frames)) (Option.value (Vips.get_int all "loop") ~default:0)
    end

(* A plain canvas: [new width height colour], without alpha when the colour is opaque. *)
let canvas c =
  let w = int c in
  let h = int c in
  let col = colour c in
  if w < 1 || h < 1 || w > 100_000 || h > 100_000 then bad "a canvas from 1 to 100,000 pixels a side";
  let black = Vips.op "vips_black" ~fixed:3 [ `Out; `A (I w); `A (I h) ] in
  let bands = if col.(3) < 255. then col else Array.sub col 0 3 in
  let n = Array.length bands in
  let values = cells n in
  Array.iteri (fun k x -> poke (values + (8 * k)) (Int64.bits_of_float x)) bands;
  let base = c3 (Vips.fn "vips_image_new_from_image") black values n in
  free values;
  if base = 0 then Vips.fail "decode";
  let base = Vips.keep base in
  let img = Vips.op "vips_cast" ~fixed:3 [ `A (P base); `Out; `A (I uchar) ] in
  let img = Vips.op "vips_copy" ~fixed:2 [ `A (P img); `Out; `A (name "interpretation"); `A (I srgb) ] in
  { frames = [| img |]; delays = [||]; loop = 0; source = "new"; orientation = 1; pages = 1 }

(* Text drawn by Pango: [text words font width dpi align colour]. *)
let text_pic c =
  let words = text c in
  let font = text c in
  let width = opt_int c in
  let dpi = int c in
  let align = match text c with "left" -> 0 | "center" -> 1 | "right" -> 2 | a -> bad ("no alignment " ^ a) in
  let col = colour c in
  if String.length words > 100_000 then bad "a text of at most 100,000 bytes";
  let mask =
    Vips.op "vips_text" ~fixed:2
      ([ `Out; `A (S words); `A (name "font"); `A (S font); `A (name "dpi"); `A (I dpi); `A (name "align"); `A (I align) ]
       @ match width with Some w -> [ `A (name "width"); `A (I w) ] | None -> [])
  in
  let rgb = cells 3 in
  Array.iteri (fun k x -> poke (rgb + (8 * k)) (Int64.bits_of_float x)) (Array.sub col 0 3);
  let fill = Vips.keep (c3 (Vips.fn "vips_image_new_from_image") mask rgb 3) in
  free rgb;
  let fill = Vips.op "vips_cast" ~fixed:3 [ `A (P fill); `Out; `A (I uchar) ] in
  let a = cells 1 and b = cells 1 in
  poke a (Int64.bits_of_float (col.(3) /. 255.));
  poke b 0L;
  let alpha = Vips.op "vips_linear" ~fixed:5 [ `A (P mask); `Out; `A (P a); `A (P b); `A (I 1) ] in
  free a;
  free b;
  let alpha = Vips.op "vips_cast" ~fixed:3 [ `A (P alpha); `Out; `A (I uchar) ] in
  let img = Vips.op "vips_bandjoin2" ~fixed:3 [ `A (P fill); `A (P alpha); `Out ] in
  let img = Vips.op "vips_copy" ~fixed:2 [ `A (P img); `Out; `A (name "interpretation"); `A (I srgb) ] in
  { frames = [| img |]; delays = [||]; loop = 0; source = "text"; orientation = 1; pages = 1 }

(* Pixels the program made: [pixels source width height bands], 8 bits a value, row by row. *)
let from_pixels c =
  let k = int c in
  let w = int c in
  let h = int c in
  let bands = int c in
  let buf, len = source k in
  if bands < 1 || bands > 4 || w < 1 || h < 1 || w * h * bands <> len then bad "pixels of width x height x bands bytes";
  let img = Vips.keep (c6 (Vips.fn "vips_image_new_from_memory_copy") buf len w h bands uchar) in
  if img = 0 then Vips.fail "decode";
  let space = if bands <= 2 then b_w else srgb in
  let img = Vips.op "vips_copy" ~fixed:2 [ `A (P img); `Out; `A (name "interpretation"); `A (I space) ] in
  { frames = [| img |]; delays = [||]; loop = 0; source = "pixels"; orientation = 1; pages = 1 }

let profile_of img = Vips.has img "icc-profile-data"

(* sRGB: through the image's own ICC profile when it has one (Display P3, Adobe RGB, a printer's CMYK), else by
   libvips' own formulas; the profile is then dropped, sRGB being what a file without one means. *)
let to_srgb img =
  let s = Vips.space img in
  let img =
    if profile_of img then
      Vips.op "vips_icc_transform" ~fixed:3 [ `A (P img); `Out; `A (S "srgb"); `A (name "embedded"); `A (I 1) ]
    else if s <> srgb && s <> b_w then Vips.op "vips_colourspace" ~fixed:3 [ `A (P img); `Out; `A (I srgb) ]
    else img
  in
  let img = if Vips.format img <> uchar then Vips.op "vips_cast" ~fixed:3 [ `A (P img); `Out; `A (I uchar) ] else img in
  let img = Vips.op "vips_copy" ~fixed:2 [ `A (P img); `Out ] in
  Vips.remove img "icc-profile-data";
  img

let resize c p =
  let rw = opt_int c in
  let rh = opt_int c in
  let fit = text c in
  let pos = text c in
  let k = kernel (text c) in
  let enlarge = flag c in
  let bg = colour c in
  (match rw, rh with Some w, _ when w < 1 -> bad "a width of 1 pixel or more" | _, Some h when h < 1 -> bad "a height of 1 pixel or more" | _ -> ());
  map_frames (fun img -> resize_image img rw rh fit pos k enlarge bg) p

let crop c p =
  let left = int c in
  let top = int c in
  let w = int c in
  let h = int c in
  map_frames
    (fun img ->
       let iw = Vips.width img and ih = Vips.height img in
       if left < 0 || top < 0 || w < 1 || h < 1 || left + w > iw || top + h > ih then
         bad (Printf.sprintf "the part %d, %d, %d x %d is not inside the image of %d x %d" left top w h iw ih);
       Vips.op "vips_extract_area" ~fixed:6 [ `A (P img); `Out; `A (I left); `A (I top); `A (I w); `A (I h) ])
    p

let smartcrop c p =
  let w = int c in
  let h = int c in
  let by = text c in
  let i = match interesting by with Some i -> i | None -> bad ("no way to choose " ^ by) in
  if w < 1 || h < 1 then bad "a part of 1 pixel or more";
  map_frames
    (fun img ->
       Vips.op "vips_smartcrop" ~fixed:4
         [ `A (P img); `Out; `A (I (min w (Vips.width img))); `A (I (min h (Vips.height img))); `A (name "interesting"); `A (I i) ])
    p

let rotate c p =
  let deg = num c in
  let bg = colour c in
  let turn = Float.rem (Float.rem deg 360. +. 360.) 360. in
  map_frames
    (fun img ->
       if turn = 0. then img
       else if Float.rem turn 90. = 0. then Vips.op "vips_rot" ~fixed:3 [ `A (P img); `Out; `A (I (int_of_float turn / 90)) ]
       else begin
         let img = if bg.(3) < 255. then with_alpha img else img in
         Vips.op "vips_rotate" ~fixed:3 ([ `A (P img); `Out; `A (D turn) ] @ background img bg)
       end)
    p

let flip c p =
  let horizontal = flag c in
  map_frames (fun img -> Vips.op "vips_flip" ~fixed:3 [ `A (P img); `Out; `A (I (if horizontal then 0 else 1)) ]) p

let gray p =
  map_frames
    (fun img ->
       let img = if profile_of img then to_srgb img else img in
       Vips.op "vips_colourspace" ~fixed:3 [ `A (P img); `Out; `A (I b_w) ])
    p

let sharpen c p =
  let sigma = num c in
  if sigma <= 0. || sigma > 100. then bad "a sigma above 0 and at most 100";
  map_frames (fun img -> Vips.op "vips_sharpen" ~fixed:2 [ `A (P img); `Out; `A (name "sigma"); `A (D sigma) ]) p

let blur c p =
  let sigma = num c in
  if sigma < 0. || sigma > 1000. then bad "a sigma from 0 to 1000";
  if sigma = 0. then p else map_frames (fun img -> Vips.op "vips_gaussblur" ~fixed:3 [ `A (P img); `Out; `A (D sigma) ]) p

(* The alpha of an image times [k]: its other bands as they are. *)
let fade img k =
  if k >= 1. then img
  else begin
    let img = with_alpha img in
    let n = Vips.bands img in
    let a = cells n and b = cells n in
    for j = 0 to n - 1 do
      poke (a + (8 * j)) (Int64.bits_of_float (if j = n - 1 then k else 1.));
      poke (b + (8 * j)) 0L
    done;
    let r = Vips.op "vips_linear" ~fixed:5 [ `A (P img); `Out; `A (P a); `A (P b); `A (I n) ] in
    free a;
    free b;
    Vips.op "vips_cast" ~fixed:3 [ `A (P r); `Out; `A (I uchar) ]
  end

(* [compose x y position margin opacity mode tile]: the top picture laid on the one below it. *)
let compose c ~over ~base =
  let x = opt_int c in
  let y = opt_int c in
  let pos = text c in
  let margin = int c in
  let opacity = num c in
  let mode = blend (text c) in
  let tile = flag c in
  if opacity < 0. || opacity > 1. then bad "an opacity from 0 to 1";
  let mark k = over.frames.(k mod Array.length over.frames) in
  let frames =
    Array.mapi
      (fun k img ->
         let m = fade (mark k) opacity in
         let w = Vips.width img and h = Vips.height img in
         let m, x, y =
           if tile then begin
             let mw = Vips.width m and mh = Vips.height m in
             let across = (w + mw - 1) / mw and down = (h + mh - 1) / mh in
             let r = Vips.op "vips_replicate" ~fixed:4 [ `A (P m); `Out; `A (I across); `A (I down) ] in
             Vips.op "vips_extract_area" ~fixed:6 [ `A (P r); `Out; `A (I 0); `A (I 0); `A (I w); `A (I h) ], 0, 0
           end
           else
             match x, y with
             | Some x, Some y -> m, x, y
             | _ ->
               let _, fx, fy = gravity pos in
               let room_x = w - Vips.width m - (2 * margin) and room_y = h - Vips.height m - (2 * margin) in
               m, margin + int_of_float (Float.round (fx *. float_of_int room_x)), margin + int_of_float (Float.round (fy *. float_of_int room_y))
         in
         let img = if Vips.bands img < 3 && Vips.bands m >= 3 then Vips.op "vips_colourspace" ~fixed:3 [ `A (P img); `Out; `A (I srgb) ] else img in
         Vips.op "vips_composite2" ~fixed:4
           [ `A (P img); `A (P m); `Out; `A (I mode); `A (name "x"); `A (I x); `A (name "y"); `A (I y) ])
      base.frames
  in
  { base with frames }

let frames c p =
  let first = int c in
  let last = int c in
  let n = Array.length p.frames in
  if first < 1 || last < first || last > n then bad (Printf.sprintf "frames from 1 to %d" n);
  { p with frames = Array.sub p.frames (first - 1) (last - first + 1);
           delays = (if Array.length p.delays = n then Array.sub p.delays (first - 1) (last - first + 1) else p.delays) }

(* [animate n delay loop]: the n pictures below as the frames of one animation, each shown delay milliseconds. *)
let animate c stack =
  let n = int c in
  let delay = int c in
  let loop = int c in
  if n < 1 || n > List.length stack then bad "an animation of pictures on the stack";
  let rec take k acc s = if k = 0 then acc, s else match s with p :: s -> take (k - 1) (p :: acc) s | [] -> acc, s in
  let pics, rest = take n [] stack in
  let frames = Array.concat (List.map (fun p -> p.frames) pics) in
  let w = Vips.width frames.(0) and h = Vips.height frames.(0) in
  Array.iter (fun f -> if Vips.width f <> w || Vips.height f <> h then bad "frames of one size: resize them first") frames;
  { frames; delays = Array.make (Array.length frames) (max 10 delay); loop; source = "new"; orientation = 1; pages = Array.length frames }
  :: rest

(* What an output format takes: Exif, XMP and IPTC as libvips' keep flags; ICC as the profile. *)
let keep_flags flags = (flags land 1) lor (flags land 2) lor (flags land 4) lor (flags land 8)

(* The one image to encode: the frames one above the other, page-height pixels each, for a format that animates. *)
let joined p animates =
  if Array.length p.frames = 1 || not animates then p.frames.(0)
  else begin
    let n = Array.length p.frames in
    let arr = cells n in
    Array.iteri (fun k f -> set_cell arr k f) p.frames;
    let img = Vips.op "vips_arrayjoin" ~fixed:3 [ `A (P arr); `Out; `A (I n); `A (name "across"); `A (I 1) ] in
    free arr;
    let img = Vips.op "vips_copy" ~fixed:2 [ `A (P img); `Out ] in
    Vips.set_int img "page-height" (Vips.height p.frames.(0));
    Vips.set_int img "loop" p.loop;
    Vips.set_ints img "delay" (Array.to_list (if Array.length p.delays = n then p.delays else Array.make n 100));
    img
  end

(* Exif's position tags and XMP's (Xmp.strip), kept only when asked for by name: a photo's place is a secret more
   often than not. *)
let drop_gps ~exif ~xmp img =
  if exif then List.iter (fun f -> if String.length f > 9 && String.sub f 0 9 = "exif-ifd3" then Vips.remove img f) (Vips.fields img);
  if xmp then
    match Vips.get_blob img "xmp-data" with
    | Some x when Xmp.contains x "GPS" ->
      (match Xmp.strip x with Some clean -> Vips.set_blob img "xmp-data" clean | None -> Vips.remove img "xmp-data")
    | _ -> ()

(* [encode format quality effort lossless progressive keep background]: the bytes of a file. *)
let encode c p =
  let format = text c in
  let quality = opt_int c in
  let effort = opt_int c in
  let lossless = flag c in
  let progressive = flag c in
  let keep = int c in
  let bg = colour c in
  (match quality with Some q when q < 1 || q > 100 -> bad "a quality from 1 to 100" | _ -> ());
  (match effort with Some e when e < 1 || e > 10 -> bad "an effort from 1 to 10" | _ -> ());
  (match saver format with Some cls when not (built cls) -> without "writes" format | _ -> ());
  let animates = format = "gif" || format = "webp" in
  let img = joined p animates in
  let img = if format = "jpeg" && Vips.has_alpha img then
      Vips.op "vips_flatten" ~fixed:2 ([ `A (P img); `Out ] @ [ `A (name "background"); `A (P (Vips.doubles (Array.sub bg 0 (if Vips.bands img <= 2 then 1 else 3)))) ])
    else img in
  (* CMYK only as JPEG or TIFF: the other formats are RGB, through the image's own profile. *)
  let img = if Vips.space img = cmyk && format <> "jpeg" && format <> "tiff" then to_srgb img else img in
  let img =
    if keep land 3 <> 0 && keep land 16 = 0 then begin
      let i = Vips.op "vips_copy" ~fixed:2 [ `A (P img); `Out ] in
      drop_gps ~exif:(keep land 1 <> 0) ~xmp:(keep land 2 <> 0) i;
      i
    end
    else img
  in
  let scale lo hi e = lo + int_of_float (Float.round (float_of_int ((e - 1) * (hi - lo)) /. 9.)) in
  let opts = Buffer.create 64 in
  let opt fmt = Printf.ksprintf (fun s -> if Buffer.length opts > 0 then Buffer.add_char opts ','; Buffer.add_string opts s) fmt in
  opt "keep=%d" (keep_flags keep);
  let q () = Option.iter (opt "Q=%d") quality in
  let suffix =
    match format with
    | "jpeg" ->
      if lossless then bad "JPEG has no lossless mode: write PNG, WebP, AVIF or JPEG XL";
      q (); opt "optimize_coding=true"; if progressive then opt "interlace=true"; ".jpg"
    | "png" ->
      Option.iter (fun e -> opt "compression=%d" (scale 0 9 e)) effort;
      (match quality with Some qv -> opt "palette=true"; opt "Q=%d" qv | None -> ());
      if progressive then opt "interlace=true"; ".png"
    | "webp" ->
      q (); Option.iter (fun e -> opt "effort=%d" (scale 0 6 e)) effort;
      if lossless then opt "lossless=true"; ".webp"
    | "avif" ->
      (* libvips writes AVIF to memory as HEIF compressed with AV1: its buffer saver knows .heif, not .avif. *)
      opt "compression=av1";
      q (); Option.iter (fun e -> opt "effort=%d" (scale 0 9 e)) effort;
      if lossless then opt "lossless=true"; ".heif"
    | "jxl" ->
      q (); Option.iter (fun e -> opt "effort=%d" (scale 1 9 e)) effort;
      if lossless then opt "lossless=true"; ".jxl"
    | "gif" ->
      Option.iter (fun e -> opt "effort=%d" (scale 1 10 e)) effort;
      if progressive then opt "interlace=true"; ".gif"
    | "tiff" ->
      if lossless || quality = None then opt "compression=deflate,predictor=horizontal" else (opt "compression=jpeg"; q ());
      ".tif"
    | "heic" -> raise (Vips.Error ("format", "HEIC can be read, not written (HEVC's patents): write AVIF"))
    | f -> raise (Vips.Error ("format", "no encoder for " ^ f))
  in
  let buf, n = Vips.write_to_buffer img (suffix ^ "[" ^ Buffer.contents opts ^ "]") in
  n, buf

let space_name s =
  if s = srgb then "srgb" else if s = b_w then "b-w" else if s = cmyk then "cmyk" else if s = rgb16 then "rgb16"
  else if s = grey16 then "grey16" else if s = 17 then "rgb" else if s = 13 then "lab" else if s = 28 then "scrgb"
  else "other"

let depth f = match f with 0 | 1 -> 8 | 2 | 3 -> 16 | 4 | 5 | 6 -> 32 | 7 | 8 -> 64 | _ -> 0

let info p =
  let img = p.frames.(0) in
  [ Wire.Text "Width"; Int (Vips.width img); Text "Height"; Int (Vips.height img);
    Text "Format"; Text p.source; Text "Frames"; Int (Array.length p.frames); Text "Pages"; Int p.pages;
    Text "Bands"; Int (Vips.bands img); Text "Alpha"; Bool (Vips.has_alpha img);
    Text "Space"; Text (space_name (Vips.space img)); Text "Depth"; Int (depth (Vips.format img));
    Text "Orientation"; Int p.orientation; Text "Profile"; Bool (profile_of img);
    Text "Density"; Float (Float.round (25.4 *. Option.value (Vips.get_double img "xres") ~default:(72. /. 25.4)));
    Text "Loop"; Int p.loop; Text "Delays"; Text (String.concat "," (Array.to_list (Array.map string_of_int p.delays))) ]

(* "48/1 51/1 2943/100 (48, 51, 29.43, Rational, 3 components, 24 bytes)": the value before libvips' words in
   parentheses, which close the text. *)
let exif_value s =
  let n = String.length s in
  if n = 0 || s.[n - 1] <> ')' then s
  else begin
    let rec back k depth =
      if k < 0 then None
      else match s.[k] with
        | ')' -> back (k - 1) (depth + 1)
        | '(' -> if depth = 1 then Some k else back (k - 1) (depth - 1)
        | _ -> back (k - 1) depth
    in
    match back (n - 1) 0 with Some k when k > 0 -> String.trim (String.sub s 0 k) | _ -> s
  end

let rational s =
  match String.split_on_char '/' s with
  | [ a; b ] -> (match float_of_string_opt a, float_of_string_opt b with Some a, Some b when b <> 0. -> Some (a /. b) | _ -> None)
  | [ a ] -> float_of_string_opt a
  | _ -> None

let degrees s =
  match List.filter_map rational (String.split_on_char ' ' (String.trim s)) with
  | [ d; m; s ] -> Some (d +. (m /. 60.) +. (s /. 3600.))
  | [ d; m ] -> Some (d +. (m /. 60.))
  | [ d ] -> Some d
  | _ -> None

(* An ICC profile's description: its 'desc' tag, text (v2) or the first record of multilocalized Unicode (v4). *)
let icc_name b =
  let n = String.length b in
  let u32 at = if at + 4 <= n then Int32.to_int (String.get_int32_be b at) land 0xFFFFFFFF else 0 in
  let count = u32 128 in
  let rec find k =
    if k >= min count 1000 then None
    else
      let at = 132 + (12 * k) in
      if at + 12 <= n && String.sub b at 4 = "desc" then Some (u32 (at + 4), u32 (at + 8)) else find (k + 1)
  in
  match find 0 with
  | Some (off, len) when off + len <= n && len >= 12 ->
    (match String.sub b off 4 with
     | "desc" -> let k = u32 (off + 8) in if off + 12 + k <= n && k > 0 then Some (String.trim (String.sub b (off + 12) (k - 1))) else None
     | "mluc" ->
       let size = u32 (off + 20) and at = u32 (off + 24) in
       if off + at + size <= n && size >= 2 then
         Some (String.init (size / 2) (fun k -> let c = String.get_uint16_be b (off + at + (2 * k)) in if c < 128 then Char.chr c else '?'))
       else None
     | _ -> None)
  | _ -> None

let metadata p =
  let img = p.frames.(0) in
  let names = Vips.fields img in
  let prefix pre f = String.length f > String.length pre && String.sub f 0 (String.length pre) = pre in
  let exif =
    List.filter_map
      (fun f ->
         if prefix "exif-ifd" f && String.length f > 10 then
           Option.map (fun v -> Wire.Text (String.sub f 10 (String.length f - 10)), Wire.Text (exif_value v)) (Vips.get_text img f)
         else None)
      names
  in
  let field k = List.assoc_opt (Wire.Text k) exif in
  let gps =
    match field "GPSLatitude", field "GPSLongitude" with
    | Some (Wire.Text la), Some (Wire.Text lo) ->
      (match degrees la, degrees lo with
       | Some la, Some lo ->
         let la = if field "GPSLatitudeRef" = Some (Wire.Text "S") then -.la else la in
         let lo = if field "GPSLongitudeRef" = Some (Wire.Text "W") then -.lo else lo in
         let alt = match field "GPSAltitude" with Some (Wire.Text a) -> rational (exif_value a) | _ -> None in
         [ Wire.Text "Latitude"; Float la; Text "Longitude"; Float lo; Text "Altitude"; (match alt with Some a -> Float a | None -> None) ]
       | _ -> [])
    | _ -> []
  in
  let comments =
    List.filter_map
      (fun f ->
         if prefix "png-comment-" f then
           match String.index_from_opt f 12 '-' with
           | Some k -> Option.map (fun v -> Wire.Text (String.sub f (k + 1) (String.length f - k - 1)), Wire.Text v) (Vips.get_text img f)
           | None -> None
         else None)
      names
  in
  let icc = Vips.get_blob img "icc-profile-data" in
  let xmp = Vips.get_blob img "xmp-data" in
  let pairs l = List.concat_map (fun (k, v) -> [ k; v ]) l in
  [ Wire.Text "Exif"; Int (List.length exif) ] @ pairs exif
  @ [ Wire.Text "Gps"; Int (List.length gps / 2) ] @ gps
  @ [ Wire.Text "Comments"; Int (List.length comments) ] @ pairs comments
  @ [ Wire.Text "Xmp"; (match xmp with Some x -> Text x | None -> None);
      Text "Iptc"; Bool (Vips.has img "iptc-data");
      Text "Profile"; (match icc with Some b -> (match icc_name b with Some n -> Text n | None -> Text "") | None -> None) ]

(* The pixels of the first frame, sRGB or grey, 8 bits a value. *)
let pixels p =
  let img = p.frames.(0) in
  let s = Vips.space img in
  let img = if s = b_w || s = srgb then img else to_srgb img in
  let img = if Vips.format img <> uchar then Vips.op "vips_cast" ~fixed:3 [ `A (P img); `Out; `A (I uchar) ] else img in
  let buf, n = Vips.write_to_memory img in
  buf, n, Vips.width img, Vips.height img, Vips.bands img

let blurhash c p =
  let cx = int c in
  let cy = int c in
  if cx < 1 || cx > 9 || cy < 1 || cy > 9 then bad "from 1 to 9 components each way";
  let img = p.frames.(0) in
  let img = to_srgb img in
  let img = if Vips.has_alpha img then
      Vips.op "vips_flatten" ~fixed:2 [ `A (P img); `Out; `A (name "background"); `A (P (Vips.doubles [| 255.; 255.; 255. |])) ]
    else img in
  let img = if Vips.bands img = 1 then Vips.op "vips_colourspace" ~fixed:3 [ `A (P img); `Out; `A (I srgb) ] else img in
  let img = if Vips.format img <> uchar then Vips.op "vips_cast" ~fixed:3 [ `A (P img); `Out; `A (I uchar) ] else img in
  let w = Vips.width img and h = Vips.height img in
  if w * h > 4096 then bad "a BlurHash of an image of at most 4,096 pixels: resize it first";
  let buf, n = Vips.write_to_memory img in
  let px = bytes_at buf n in
  Vips.g_free buf;
  if n <> w * h * 3 then bad "pixels of 3 bands";
  Blurhash.encode px w h cx cy

(* Runs a program: the answer's values, the bytes it made put in the shared memory after the sources. *)
let run ~most c =
  (* Every picture a step makes, checked against the most pixels allowed before a pixel of it is computed: libvips
     knows its size from the start. *)
  let sized p =
    let f = p.frames.(0) in
    let w = Vips.width f and h = Vips.height f and n = Array.length p.frames in
    if w > most / max 1 h || w * h > most / max 1 n then
      raise (Vips.Error ("pixels", Printf.sprintf "%d x %d pixels%s made, more than the %d allowed" w h
                                     (if n > 1 then Printf.sprintf " x %d frames" n else "") most));
    p
  in
  let out_at () = let e = Array.fold_left (fun m (o, l) -> max m (o + l)) 0 !sources in (e + 63) land lnot 63 in
  let rec go stack =
    let stack = match stack with p :: s -> sized p :: s | [] -> [] in
    let top () = match stack with p :: _ -> p | [] -> bad "no picture" in
    let rest () = match stack with _ :: s -> s | [] -> [] in
    match next c with
    | Wire.Text "load" -> go (load ~most c :: stack)
    | Text "new" -> go (canvas c :: stack)
    | Text "text" -> go (text_pic c :: stack)
    | Text "pixels-in" -> go (from_pixels c :: stack)
    | Text "resize" -> go (resize c (top ()) :: rest ())
    | Text "crop" -> go (crop c (top ()) :: rest ())
    | Text "smartcrop" -> go (smartcrop c (top ()) :: rest ())
    | Text "rotate" -> go (rotate c (top ()) :: rest ())
    | Text "flip" -> go (flip c (top ()) :: rest ())
    | Text "srgb" -> go (map_frames to_srgb (top ()) :: rest ())
    | Text "gray" -> go (gray (top ()) :: rest ())
    | Text "sharpen" -> go (sharpen c (top ()) :: rest ())
    | Text "blur" -> go (blur c (top ()) :: rest ())
    | Text "frames" -> go (frames c (top ()) :: rest ())
    | Text "compose" ->
      (match stack with
       | over :: base :: s -> go (compose c ~over ~base :: s)
       | _ -> bad "compose needs two pictures")
    | Text "animate" -> go (animate c stack)
    | Text "encode" ->
      let n, buf = encode c (top ()) in
      let at = out_at () in
      Fun.protect ~finally:(fun () -> Vips.g_free buf) (fun () -> put_at at buf n);
      [ Wire.Text "bytes"; Int at; Int n ]
    | Text "info" -> Wire.Text "info" :: info (top ())
    | Text "metadata" -> Wire.Text "metadata" :: metadata (top ())
    | Text "pixels" ->
      let buf, n, w, h, b = pixels (top ()) in
      let at = out_at () in
      Fun.protect ~finally:(fun () -> Vips.g_free buf) (fun () -> put_at at buf n);
      [ Wire.Text "pixels"; Int at; Int n; Int w; Int h; Int b ]
    | Text "blurhash" -> [ Wire.Text "text"; Text (blurhash c (top ())) ]
    | Text "version" -> [ Wire.Text "text"; Text (Vips.version ()) ]
    | v -> bad ("no instruction " ^ Wire.show v)
  in
  go []

(* A request: [size of the shared memory; number of sources; offset and length of each; the program]. *)
let serve vs =
  let c = { vs = Array.of_list vs; at = 0 } in
  let size = int c in
  map size;
  let most = int c in
  let n = int c in
  if n < 0 || n > 64 then bad "at most 64 sources";
  sources := Array.init n (fun _ -> let off = int c in let len = int c in
                            if off < 0 || len < 0 || off + len > size then bad "a source outside the shared memory";
                            off, len);
  run ~most c

let read_exact fd n =
  let b = Bytes.create n in
  let rec go at = if at < n then match Unix.read fd b at (n - at) with 0 -> raise End_of_file | k -> go (at + k) in
  go 0;
  Bytes.unsafe_to_string b

let write_all fd s =
  let rec go at = if at < String.length s then go (at + Unix.write_substring fd s at (String.length s - at)) in
  go 0

let answer vs = write_all Unix.stdout (Wire.message vs)

(* A codec libheif was built without shows only when the pixels are made, its header read: HEIC in sharp's build, which
   has no HEVC. An Err of Code "format" that names it, not "decode": the file is sound. *)
let unbuilt code m =
  let mark = "has not been built in: " in
  let n = String.length m and k = String.length mark in
  let rec find i = if i + k > n then None else if String.sub m i k = mark then Some (i + k) else find (i + 1) in
  match find 0 with
  | None -> code, m
  | Some at ->
    let stop = match String.index_from_opt m at ' ' with Some j -> j | None -> n in
    "format", Printf.sprintf "libvips %s decodes no %s: its libheif was built without it" (Vips.version ()) (String.sub m at (stop - at))

let loop () =
  try
    while true do
      let head = read_exact Unix.stdin 4 in
      let n = Int32.to_int (String.get_int32_le head 0) land 0xFFFFFFFF in
      if n > Wire.most then exit 3;
      let body = read_exact Unix.stdin n in
      let reply =
        try Wire.Bool true :: serve (Wire.values body) with
        | Vips.Error (code, m) -> let code, m = unbuilt code m in [ Wire.Bool false; Text code; Text m ]
        | Wire.Bad m -> [ Wire.Bool false; Text "args"; Text m ]
        | Missing_symbol s -> [ Wire.Bool false; Text "library"; Text ("libvips lacks " ^ s) ]
      in
      Vips.release ();
      Vips.release_areas ();
      ignore (Vips.last_error ());
      answer reply;
      (* The heap given back to the system once no request follows within 100 ms: a burst of requests doesn't pay
         malloc_trim's 3 ms each, and a worker left idle holds no more than its libraries. *)
      if Libc.quiet 0 100 then Libc.malloc_trim ()
    done
  with End_of_file -> exit 0

(* The modules of libvips this worker needs, of those a distribution may build apart: HEIF (AVIF and HEIC, with libheif's
   decoders and encoders, which it loads as it starts) and JPEG XL. The parent starts the worker with VIPSHOME on a
   folder that doesn't exist, so that vips_init loads none of them: not ImageMagick's, Poppler's nor OpenSlide's, whose
   loaders are blocked anyway, and whose libraries took 20 ms of each start (a worker starts in 40 ms, not 62). They come
   from the folder of modules beside libvips itself, found by dladdr: struct Dl_info { fname; fbase; sname; saddr }. *)
let modules () =
  let info = cells 4 in
  let found = int32 (Int64.of_int (c2 (Libc.fn "dladdr") (Vips.fn "vips_init") info)) <> 0 in
  let file = if found && cell info 0 <> 0 then cstring (cell info 0) else "" in
  free info;
  if file <> "" then begin
    let dir =
      Printf.sprintf "%s/vips-modules-%d.%d" (Filename.dirname file) (c1 (Vips.fn "vips_version") 0)
        (c1 (Vips.fn "vips_version") 1)
    in
    List.iter
      (fun m ->
         let path = Filename.concat dir m in
         (* G_MODULE_BIND_LAZY; GModule runs the module's g_module_check_init, which registers its classes. *)
         if Sys.file_exists path then ignore (t2 (Vips.fn "g_module_open") path 1))
      (* GModule's modules end with .so on every system, macOS's included; Meson may have made them .dylib there. *)
      [ "vips-heif.so"; "vips-jxl.so"; "vips-heif.dylib"; "vips-jxl.dylib" ]
  end

(* What loads at its first use, loaded now, before the walls close the files: fontconfig's configuration and caches,
   and a font of Pango's, by a text drawn once. The codecs need nothing: their libraries are loaded with libvips and its
   modules, libheif's plugins as it starts. *)
let warm () =
  (try ignore (Vips.op "vips_text" ~fixed:2 [ `Out; `A (S "Warm"); `A (name "font"); `A (S "sans 12") ]) with Vips.Error _ -> ());
  Vips.release ();
  ignore (Vips.last_error ())

(* The oldest libvips std/image runs on: 8.13 blocks loaders by name (vips_operation_block_set), 8.15 writes metadata by
   kind (the option keep of the savers). An older one is refused at the start, by name, never midway in an image. *)
let oldest = 8, 15

let start fd threads memory =
  memfd := fd;
  (* Every descriptor but the three standard ones and the shared memory: whatever the parent held open, a listening
     socket included, is closed before anything else runs. *)
  if Libc.load () then begin
    if fd > 3 then Libc.close_range 3 (fd - 1);
    Libc.close_range (fd + 1) 0x7FFFFFFF
  end;
  let fail m = answer [ Wire.Bool false; Text "library"; Text m ]; exit 2 in
  if not (Libc.load ()) then fail "no C library";
  if not (load_ffi ()) then fail "no libffi";
  (match Vips.open_library () with Ok () -> () | Error m -> fail ("libvips: " ^ m));
  (try
     let v k = c1 (Vips.fn "vips_version") k in
     if (v 0, v 1) < oldest then
       fail (Printf.sprintf "libvips %d.%d.%d is too old: std/image needs %d.%d or later, which a release of Cesia holds in its lib/"
               (v 0) (v 1) (v 2) (fst oldest) (snd oldest));
     if vcall (Vips.fn "vips_init") ~fixed:1 [ S "cesia" ] <> 0 then fail ("libvips: " ^ Vips.last_error ());
     modules ();
     ignore (c1 (Vips.fn "vips_cache_set_max") 0);
     ignore (c1 (Vips.fn "vips_cache_set_max_mem") 0);
     ignore (c1 (Vips.fn "vips_cache_set_max_files") 0);
     ignore (c1 (Vips.fn "vips_concurrency_set") threads);
     let block name on = ignore (t2 (Vips.fn "vips_operation_block_set") name (if on then 1 else 0)) in
     block "VipsForeignLoad" true;
     block "VipsForeignSave" true;
     List.iter (fun n -> block n false) (loaders @ savers);
     block "VipsSystem" true
   with Missing_symbol s -> fail ("libvips lacks " ^ s));
  (* macOS: the shared memory, of a size set once, mapped whole now, before the walls: Seatbelt may refuse to map it
     later. *)
  if !Libc.macos then begin
    Libc.adopt fd memory;
    (try map memory with Vips.Error (_, m) -> fail m)
  end;
  warm ();
  (match Sandbox.enter ~memfd:fd ~memory with Ok () -> () | Error m -> fail ("sandbox: " ^ m));
  answer [ Wire.Bool true; Text "ready"; Text (Vips.version ()); Text !Sandbox.level ];
  loop ()
