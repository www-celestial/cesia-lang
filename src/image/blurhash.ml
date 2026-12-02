(* BlurHash (Wolt, github.com/woltapp/blurhash, algorithm.md): a few cosine components of an image, sRGB pixels of 3
   bands, as about 20 to 30 characters of base 83. *)

let chars = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz#$%*+,-.:;=?@[]^_{|}~"

let base83 b value length =
  for k = 1 to length do
    let rec power n = if n = 0 then 1 else 83 * power (n - 1) in
    Buffer.add_char b chars.[value / power (length - k) mod 83]
  done

let linear v =
  let v = float_of_int v /. 255. in
  if v <= 0.04045 then v /. 12.92 else ((v +. 0.055) /. 1.055) ** 2.4

let srgb v =
  let v = Float.max 0. (Float.min 1. v) in
  if v <= 0.0031308 then
    let scaled = v *. 12.92 *. 255. in
    int_of_float (scaled +. 0.5)
  else
    let curved = 1.055 *. (v ** (1. /. 2.4)) in
    let scaled = (curved -. 0.055) *. 255. in
    int_of_float (scaled +. 0.5)

let sign_pow v e = Float.copy_sign (Float.abs v ** e) v

(* [encode pixels width height cx cy]: pixels holds width * height * 3 bytes, row by row. *)
let encode pixels width height cx cy =
  let table = Array.init 256 linear in
  let factor i j =
    let r = ref 0. and g = ref 0. and b = ref 0. in
    let norm = if i = 0 && j = 0 then 1. else 2. in
    for y = 0 to height - 1 do
      let along_y = cos (Float.pi *. float_of_int j *. float_of_int y /. float_of_int height) in
      for x = 0 to width - 1 do
        let basis = norm *. cos (Float.pi *. float_of_int i *. float_of_int x /. float_of_int width) *. along_y in
        let at = 3 * ((y * width) + x) in
        let dr = basis *. table.(Char.code (String.get pixels at)) in
        let dg = basis *. table.(Char.code (String.get pixels (at + 1))) in
        let db = basis *. table.(Char.code (String.get pixels (at + 2))) in
        r := !r +. dr;
        g := !g +. dg;
        b := !b +. db
      done
    done;
    let scale = 1. /. float_of_int (width * height) in
    (!r *. scale, !g *. scale, !b *. scale)
  in
  let factors = Array.init (cx * cy) (fun k -> factor (k mod cx) (k / cx)) in
  let b = Buffer.create 32 in
  base83 b (cx - 1 + ((cy - 1) * 9)) 1;
  let ac = Array.sub factors 1 (Array.length factors - 1) in
  let maximum =
    if Array.length ac = 0 then (base83 b 0 1; 1.)
    else begin
      let m =
        Array.fold_left
          (fun m (r, g, bl) -> Float.max m (Float.max (Float.abs r) (Float.max (Float.abs g) (Float.abs bl))))
          0. ac
      in
      let scaled = m *. 166. in
      let q = max 0 (min 82 (int_of_float (Float.floor (scaled -. 0.5)))) in
      base83 b q 1;
      float_of_int (q + 1) /. 166.
    end
  in
  let r, g, bl = factors.(0) in
  base83 b ((srgb r lsl 16) + (srgb g lsl 8) + srgb bl) 4;
  let quant v =
    let scaled = sign_pow (v /. maximum) 0.5 *. 9. in
    max 0 (min 18 (int_of_float (Float.floor (scaled +. 9.5))))
  in
  Array.iter (fun (r, g, bl) -> base83 b ((quant r * 19 * 19) + (quant g * 19) + quant bl) 2) ac;
  Buffer.contents b
