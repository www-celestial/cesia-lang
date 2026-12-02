(* XMP without a position: a packet kept by name ("xmp") loses its GPS properties unless "gps" is kept too. XMP writes
   them as exif:GPSLatitude, as an attribute (exif:GPSLatitude="48,51.48N") or as an element
   (<exif:GPSLatitude>48,51.48N</exif:GPSLatitude>), under whatever prefix the packet bound to Exif's namespace. Each
   attribute or element whose local name starts with GPS goes, whatever its prefix; when "GPS" still shows after that, in
   a form this reader doesn't know, the whole packet goes: a place is never kept by mistake. *)

let is_name_char c =
  match c with 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '-' | '.' | ':' -> true | _ -> false

(* The name that starts at i, and where it ends. *)
let name_at s i =
  let j = ref i in
  while !j < String.length s && is_name_char s.[!j] do incr j done;
  String.sub s i (!j - i), !j

let local name = match String.rindex_opt name ':' with Some k -> String.sub name (k + 1) (String.length name - k - 1) | None -> name
let gps name = let l = local name in String.length l >= 3 && String.sub l 0 3 = "GPS"

let find s sub from =
  let n = String.length s and m = String.length sub in
  let rec go i = if i + m > n then -1 else if String.sub s i m = sub then i else go (i + 1) in
  go from

let contains s sub = find s sub 0 >= 0

let strip s =
  let n = String.length s in
  let b = Buffer.create n in
  let rec go i =
    if i >= n then ()
    else if s.[i] = '<' && i + 1 < n && is_name_char s.[i + 1] then begin
      let name, e = name_at s (i + 1) in
      if gps name then begin
        (* An element: to its end tag, or to "/>" when it closes itself. *)
        let close = find s ("</" ^ name ^ ">") e and gt = try String.index_from s e '>' with Not_found -> n - 1 in
        if gt > 0 && s.[gt - 1] = '/' then go (gt + 1)
        else if close >= 0 then go (close + String.length name + 3)
        else go n
      end
      else (Buffer.add_char b '<'; go (i + 1))
    end
    else if (s.[i] = ' ' || s.[i] = '\t' || s.[i] = '\n' || s.[i] = '\r') && i + 1 < n && is_name_char s.[i + 1] then begin
      let name, e = name_at s (i + 1) in
      let k = ref e in
      while !k < n && (s.[!k] = ' ' || s.[!k] = '\t' || s.[!k] = '\n' || s.[!k] = '\r') do incr k done;
      if gps name && !k < n && s.[!k] = '=' then begin
        incr k;
        while !k < n && (s.[!k] = ' ' || s.[!k] = '\t' || s.[!k] = '\n' || s.[!k] = '\r') do incr k done;
        if !k < n && (s.[!k] = '"' || s.[!k] = '\'') then
          match String.index_from_opt s (!k + 1) s.[!k] with Some q -> go (q + 1) | None -> go n
        else go n
      end
      else (Buffer.add_char b s.[i]; go (i + 1))
    end
    else (Buffer.add_char b s.[i]; go (i + 1))
  in
  go 0;
  let out = Buffer.contents b in
  if contains out "GPS" then None else Some out
