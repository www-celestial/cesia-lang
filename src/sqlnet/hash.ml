(* SHA-256 and SHA-1 (FIPS 180-4), HMAC (RFC 2104) and PBKDF2 (RFC 8018), for the logins of PostgreSQL (SCRAM-SHA-256,
   RFC 5802 and 7677) and MySQL (mysql_native_password, caching_sha2_password): they need no library, so a connection
   without TLS needs no OpenSSL. Words of 32 bits live in OCaml's 63-bit ints, masked after each sum. *)

let mask = 0xFFFF_FFFF
let rotr x n = ((x lsr n) lor (x lsl (32 - n))) land mask
let rotl x n = ((x lsl n) lor (x lsr (32 - n))) land mask
let get32 s k = (Char.code (Bytes.get s k) lsl 24) lor (Char.code (Bytes.get s (k + 1)) lsl 16) lor (Char.code (Bytes.get s (k + 2)) lsl 8) lor Char.code (Bytes.get s (k + 3))

let put32 b k x =
  Bytes.set b k (Char.unsafe_chr ((x lsr 24) land 0xFF));
  Bytes.set b (k + 1) (Char.unsafe_chr ((x lsr 16) land 0xFF));
  Bytes.set b (k + 2) (Char.unsafe_chr ((x lsr 8) land 0xFF));
  Bytes.set b (k + 3) (Char.unsafe_chr (x land 0xFF))

let k256 =
  [| 0x428a2f98; 0x71374491; 0xb5c0fbcf; 0xe9b5dba5; 0x3956c25b; 0x59f111f1; 0x923f82a4; 0xab1c5ed5; 0xd807aa98;
     0x12835b01; 0x243185be; 0x550c7dc3; 0x72be5d74; 0x80deb1fe; 0x9bdc06a7; 0xc19bf174; 0xe49b69c1; 0xefbe4786;
     0x0fc19dc6; 0x240ca1cc; 0x2de92c6f; 0x4a7484aa; 0x5cb0a9dc; 0x76f988da; 0x983e5152; 0xa831c66d; 0xb00327c8;
     0xbf597fc7; 0xc6e00bf3; 0xd5a79147; 0x06ca6351; 0x14292967; 0x27b70a85; 0x2e1b2138; 0x4d2c6dfc; 0x53380d13;
     0x650a7354; 0x766a0abb; 0x81c2c92e; 0x92722c85; 0xa2bfe8a1; 0xa81a664b; 0xc24b8b70; 0xc76c51a3; 0xd192e819;
     0xd6990624; 0xf40e3585; 0x106aa070; 0x19a4c116; 0x1e376c08; 0x2748774c; 0x34b0bcb5; 0x391c0cb3; 0x4ed8aa4a;
     0x5b9cca4f; 0x682e6ff3; 0x748f82ee; 0x78a5636f; 0x84c87814; 0x8cc70208; 0x90befffa; 0xa4506ceb; 0xbef9a3f7;
     0xc67178f2 |]

(* One block of 64 bytes at [at] into the state [h]; [w] is scratch. *)
let block256 h w b at =
  for t = 0 to 15 do w.(t) <- get32 b (at + (4 * t)) done;
  for t = 16 to 63 do
    let x = w.(t - 15) and y = w.(t - 2) in
    let s0 = rotr x 7 lxor rotr x 18 lxor (x lsr 3) and s1 = rotr y 17 lxor rotr y 19 lxor (y lsr 10) in
    w.(t) <- (w.(t - 16) + s0 + w.(t - 7) + s1) land mask
  done;
  let a = ref h.(0) and b' = ref h.(1) and c = ref h.(2) and d = ref h.(3) and e = ref h.(4) and f = ref h.(5)
  and g = ref h.(6) and hh = ref h.(7) in
  for t = 0 to 63 do
    let e0 = !e in
    let s1 = rotr e0 6 lxor rotr e0 11 lxor rotr e0 25 in
    let ch = (e0 land !f) lxor (lnot e0 land mask land !g) in
    let t1 = (!hh + s1 + ch + k256.(t) + w.(t)) land mask in
    let a0 = !a in
    let s0 = rotr a0 2 lxor rotr a0 13 lxor rotr a0 22 in
    let maj = (a0 land !b') lxor (a0 land !c) lxor (!b' land !c) in
    let t2 = (s0 + maj) land mask in
    hh := !g; g := !f; f := e0; e := (!d + t1) land mask; d := !c; c := !b'; b' := a0; a := (t1 + t2) land mask
  done;
  h.(0) <- (h.(0) + !a) land mask; h.(1) <- (h.(1) + !b') land mask; h.(2) <- (h.(2) + !c) land mask;
  h.(3) <- (h.(3) + !d) land mask; h.(4) <- (h.(4) + !e) land mask; h.(5) <- (h.(5) + !f) land mask;
  h.(6) <- (h.(6) + !g) land mask; h.(7) <- (h.(7) + !hh) land mask

let block1 h w b at =
  for t = 0 to 15 do w.(t) <- get32 b (at + (4 * t)) done;
  for t = 16 to 79 do w.(t) <- rotl (w.(t - 3) lxor w.(t - 8) lxor w.(t - 14) lxor w.(t - 16)) 1 done;
  let a = ref h.(0) and b' = ref h.(1) and c = ref h.(2) and d = ref h.(3) and e = ref h.(4) in
  for t = 0 to 79 do
    let f, k =
      if t < 20 then (!b' land !c) lor (lnot !b' land mask land !d), 0x5A827999
      else if t < 40 then !b' lxor !c lxor !d, 0x6ED9EBA1
      else if t < 60 then (!b' land !c) lor (!b' land !d) lor (!c land !d), 0x8F1BBCDC
      else !b' lxor !c lxor !d, 0xCA62C1D6
    in
    let tmp = (rotl !a 5 + f + !e + k + w.(t)) land mask in
    e := !d; d := !c; c := rotl !b' 30; b' := !a; a := tmp
  done;
  h.(0) <- (h.(0) + !a) land mask; h.(1) <- (h.(1) + !b') land mask; h.(2) <- (h.(2) + !c) land mask;
  h.(3) <- (h.(3) + !d) land mask; h.(4) <- (h.(4) + !e) land mask

type algo = { init : int array; words : int; block : int array -> int array -> Bytes.t -> int -> unit; wsize : int }

let sha256_algo =
  { init = [| 0x6a09e667; 0xbb67ae85; 0x3c6ef372; 0xa54ff53a; 0x510e527f; 0x9b05688c; 0x1f83d9ab; 0x5be0cd19 |];
    words = 8; block = block256; wsize = 64 }

let sha1_algo = { init = [| 0x67452301; 0xEFCDAB89; 0x98BADCFE; 0x10325476; 0xC3D2E1F0 |]; words = 5; block = block1; wsize = 80 }

(* The digest of [prefix_len] bytes already absorbed in [h] (whole blocks) followed by [s]. *)
let finish algo h w prefix_len s =
  let n = String.length s in
  let total = prefix_len + n in
  let padded = ((n + 8) / 64 + 1) * 64 in
  let b = Bytes.make padded '\000' in
  Bytes.blit_string s 0 b 0 n;
  Bytes.set b n '\x80';
  let bits = total * 8 in
  for k = 0 to 7 do Bytes.set b (padded - 1 - k) (Char.unsafe_chr ((bits lsr (8 * k)) land 0xFF)) done;
  let k = ref 0 in
  while !k < padded do algo.block h w b !k; k := !k + 64 done;
  let out = Bytes.create (4 * algo.words) in
  Array.iteri (fun i x -> put32 out (4 * i) x) h;
  Bytes.unsafe_to_string out

let digest algo s = finish algo (Array.copy algo.init) (Array.make algo.wsize 0) 0 s
let sha256 = digest sha256_algo
let sha1 = digest sha1_algo

(* HMAC with the inner and outer states computed once from the key: each later message costs two short hashes. *)
type mac = { algo : algo; inner : int array; outer : int array; w : int array }

let mac_key algo key =
  let key = if String.length key > 64 then digest algo key else key in
  let pad c = Bytes.init 64 (fun k -> Char.unsafe_chr ((if k < String.length key then Char.code key.[k] else 0) lxor c)) in
  let w = Array.make algo.wsize 0 in
  let state p = let h = Array.copy algo.init in algo.block h w (pad p) 0; h in
  { algo; inner = state 0x36; outer = state 0x5c; w }

let mac m s =
  let inner = finish m.algo (Array.copy m.inner) m.w 64 s in
  finish m.algo (Array.copy m.outer) m.w 64 inner

let hmac256 key s = mac (mac_key sha256_algo key) s

let xor a b = String.init (String.length a) (fun k -> Char.unsafe_chr (Char.code a.[k] lxor Char.code b.[k]))

(* PBKDF2-HMAC-SHA-256 for one block of 32 bytes, all SCRAM needs. *)
let pbkdf2_256 password salt iterations =
  let m = mac_key sha256_algo password in
  let u = ref (mac m (salt ^ "\000\000\000\001")) in
  let out = Bytes.of_string !u in
  for _ = 2 to iterations do
    u := mac m !u;
    for k = 0 to 31 do Bytes.set out k (Char.unsafe_chr (Char.code (Bytes.get out k) lxor Char.code !u.[k])) done
  done;
  Bytes.unsafe_to_string out

let hex s = String.concat "" (List.init (String.length s) (fun k -> Printf.sprintf "%02x" (Char.code s.[k])))

(* Base64 (RFC 4648), which SCRAM's messages carry. *)
let alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

let base64 s =
  let n = String.length s in
  let b = Buffer.create ((n + 2) / 3 * 4) in
  let byte k = if k < n then Char.code s.[k] else 0 in
  let k = ref 0 in
  while !k < n do
    let x = (byte !k lsl 16) lor (byte (!k + 1) lsl 8) lor byte (!k + 2) in
    for j = 0 to 3 do
      if !k + j <= n && (j < 2 || !k + j - 1 < n) then Buffer.add_char b alphabet.[(x lsr (18 - (6 * j))) land 63]
      else Buffer.add_char b '='
    done;
    k := !k + 3
  done;
  Buffer.contents b

let unbase64 s =
  let value c =
    match c with
    | 'A' .. 'Z' -> Char.code c - 65
    | 'a' .. 'z' -> Char.code c - 71
    | '0' .. '9' -> Char.code c + 4
    | '+' -> 62
    | '/' -> 63
    | _ -> -1
  in
  let b = Buffer.create (String.length s * 3 / 4) and acc = ref 0 and bits = ref 0 and ok = ref true in
  String.iter
    (fun c ->
       if c <> '=' then
         match value c with
         | -1 -> ok := false
         | v ->
           acc := (!acc lsl 6) lor v;
           bits := !bits + 6;
           if !bits >= 8 then begin
             bits := !bits - 8;
             Buffer.add_char b (Char.unsafe_chr ((!acc lsr !bits) land 0xFF))
           end)
    s;
  if !ok then Some (Buffer.contents b) else None
