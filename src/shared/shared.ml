(* The memory that the workers of a server share (cesia run --workers): a file in the supervisor's private folder, which
   the first worker that needs it makes, sparse, and each maps, read as words of 63 bits and as bytes. In it, by their
   names, the tables that the program shares (fiber.Table(most, shared = name)): their rate limits, which every worker
   counts there under the table's lock, and the keys forgotten and the times the table was emptied, which each worker
   applies to the values it keeps itself; the rings (fiber.Ring(size, shared = name)); the metrics of every worker. A
   worker writes in a column of its own, the slot its supervisor gave it, which has one writer; what all of them write,
   a lock or a count, changes by the processor's atomic operations (src/sys/stubs.c). A lock holds the number of the
   process that holds it, and a worker that waits for a lock whose process died takes it over, as nginx's master frees
   the locks of its shared memory (ngx_shmtx_force_unlock). Each region starts a line of the cache (64 bytes), and the
   words that every request reads, but that only a Forget or an Empty writes, have a line of their own: a lock taken in
   one worker doesn't take from the others the line they read (false sharing). *)
open Bigarray

type words = (int, int_elt, c_layout) Array1.t
type bytes = (char, int8_unsigned_elt, c_layout) Array1.t

external cas : words -> int -> int -> int -> bool = "cesia_shared_cas" [@@noalloc]
external add : words -> int -> int -> int = "cesia_shared_add" [@@noalloc]

(* 256 MB of addresses: the file is sparse, and a page takes memory at its first write. *)
let size_words = 1 lsl 25
let magic = 0x5348415245440003
let entries = 64  (* the names of the directory *)
let ring = 256  (* the keys a column remembers it forgot, past which a late reader empties its table *)
let entry_words = 10  (* a forgotten key: its number, its length, its 64 bytes *)
let slot_words = 12  (* a key of the limits: its hash + 1, its length (-1: a digest), its bytes, its time due, its write *)
let key_bytes = 64

(* The header, in words: the magic number (1 while the first worker writes the header), the lock of the directory, the
   next free word, the columns, the seed of the hashes; then the directory, 4 words a name: its hash, its first word, its
   words, whether its first word is a lock. *)
let h_lock = 1 and h_next = 2 and h_columns = 3 and h_seed = 4 and directory = 8

type floats = (float, float64_elt, c_layout) Array1.t
type longs = (int64, int64_elt, c_layout) Array1.t

type t = {
  w : words; b : bytes; f : floats; l : longs; columns : int; column : int; pid : int; seed : int;
  out : Bytes.t;  (* a value of a ring, written here before its entry *)
  keys : Bytes.t; mutable keys_of : Types.t array; mutable keys_n : int; mutable keys_len : int;  (* the keys of the last map pushed *)
}

let map fd = Unix.map_file fd Int C_layout true [| size_words |] |> array1_of_genarray
let bytes_of fd = Unix.map_file fd Char C_layout true [| size_words * 8 |] |> array1_of_genarray
let floats_of fd = Unix.map_file fd Float64 C_layout true [| size_words |] |> array1_of_genarray
let longs_of fd = Unix.map_file fd Int64 C_layout true [| size_words |] |> array1_of_genarray

let alive pid = match Unix.kill pid 0 with () -> true | exception Unix.Unix_error (Unix.ESRCH, _, _) -> false | exception _ -> true

(* The lock of word i: taken by its number, spun for, then slept for; one whose process died is taken over. *)
let lock t i =
  let rec go n =
    if not (cas t.w i 0 t.pid) then begin
      if n land 255 = 255 then begin
        let owner = Array1.get t.w i in
        if owner <> 0 && owner <> t.pid && not (alive owner) then ignore (cas t.w i owner 0) else Unix.sleepf 0.00005
      end
      else Domain.cpu_relax ();
      go (n + 1)
    end
  in
  go 0

let unlock t i = ignore (cas t.w i t.pid 0)

(* The first word of the region of a name, made of [words] zeros (rounded up to a line of the cache) by the first worker
   that asks, and whether it was; [locked] when its first word is a lock. *)
let region ?(locked = true) t name words =
  let words = (words + 7) land lnot 7 in
  let h = max 1 ((Hashtbl.seeded_hash t.seed name lsl 31) lor Hashtbl.seeded_hash (t.seed + 1) name) in
  lock t h_lock;
  let rec find e =
    if e >= entries then None
    else
      let at = directory + (4 * e) in
      if t.w.{at} = h then Some (t.w.{at + 1}, false)
      else if t.w.{at} = 0 then begin
        let first = t.w.{h_next} in
        if first + words > size_words then None
        else begin
          t.w.{h_next} <- first + words;
          t.w.{at + 1} <- first;
          t.w.{at + 2} <- words;
          t.w.{at + 3} <- (if locked then 1 else 0);
          t.w.{at} <- h;
          Some (first, true)
        end
      end
      else find (e + 1)
  in
  let got = find 0 in
  unlock t h_lock;
  got

(* A table's region: its lock, its keys, its slots, its writes, its most keys, which an Admit writes and reads under the
   lock; on the next line, the times it was emptied and its generation (each forget or empty adds one), which every read
   of the table reads; the heads of the columns' rings, the rings, the slots. *)
let t_lock = 0 and t_count = 1 and t_slots = 2 and t_seq = 5 and t_most = 6 and t_emptied = 8 and t_gen = 9 and t_heads = 16

type table = {
  s : t;
  at : int;
  rings : int;
  slots : int;
  capacity : int;
  seen : int array;  (* the forgotten keys of each column already applied here *)
  mutable seen_gen : int;
  mutable seen_emptied : int;
}

let load t i = add t.w i 0

(* The bytes of a key into words from [at]: its length, then its bytes, or -1 and its digest when it is longer. *)
let put_key s at key =
  let key, len = if String.length key <= key_bytes then key, String.length key else Digest.BLAKE128.string key, -1 in
  s.w.{at} <- len;
  String.iteri (fun i c -> Array1.unsafe_set s.b ((8 * (at + 1)) + i) c) key

let same_key s at key =
  let key, len = if String.length key <= key_bytes then key, String.length key else Digest.BLAKE128.string key, -1 in
  s.w.{at} = len
  && (let base = 8 * (at + 1) in
      let rec eq i = i = String.length key || (Array1.unsafe_get s.b (base + i) = key.[i] && eq (i + 1)) in
      eq 0)

let key_at s at =
  let len = s.w.{at} in
  if len < 0 || len > key_bytes then None else Some (String.init len (fun i -> Array1.unsafe_get s.b ((8 * (at + 1)) + i)))

let table s name most =
  let capacity = most + (most / 3) + 1 in
  let rings = t_heads + s.columns in
  let slots = rings + (s.columns * ring * entry_words) in
  match region s ("table " ^ name) (slots + (capacity * slot_words)) with
  | None -> None
  | Some (at, fresh) ->
    if fresh then begin
      s.w.{at + t_most} <- most;
      s.w.{at + t_slots} <- capacity
    end;
    let capacity = s.w.{at + t_slots} in
    let tb = { s; at; rings = at + rings; slots = at + slots; capacity; seen = Array.init s.columns (fun k -> load s (at + t_heads + k));
               seen_gen = load s (at + t_gen); seen_emptied = load s (at + t_emptied) } in
    Some tb

(* Where a key is, its slot's first word, or where it would go, [-1 - first word]. *)
let find tb h key =
  let s = tb.s in
  let rec probe i =
    let at = tb.slots + ((i mod tb.capacity) * slot_words) in
    let held = s.w.{at} in
    if held = 0 then -1 - at else if held = h + 1 && same_key s (at + 1) key then at else probe (i + 1)
  in
  probe h

(* Past most keys, those whose time passed go; past it still, those due soonest, the oldest written first, down to three
   quarters: the slots are made again from those kept. *)
let make_room tb now =
  let s = tb.s in
  let most = s.w.{tb.at + t_most} and bytes = 8 * slot_words in
  let live = ref [] in
  for i = 0 to tb.capacity - 1 do
    let at = tb.slots + (i * slot_words) in
    if s.w.{at} <> 0 && s.w.{at + 10} > now then
      live := (s.w.{at + 10}, s.w.{at + 11}, s.w.{at} - 1, Bytes.init bytes (fun k -> Array1.unsafe_get s.b ((8 * at) + k))) :: !live
  done;
  let kept =
    if List.length !live < most then !live
    else
      List.filteri (fun i _ -> i < (3 * most / 4) - 1)
        (List.sort (fun (d, w, _, _) (d', w', _, _) -> match compare d' d with 0 -> compare w' w | o -> o) !live)
  in
  Array1.fill (Array1.sub s.w tb.slots (tb.capacity * slot_words)) 0;
  List.iter
    (fun (_, _, h, saved) ->
       let rec probe i = let at = tb.slots + ((i mod tb.capacity) * slot_words) in if s.w.{at} = 0 then at else probe (i + 1) in
       let at = probe h in
       Bytes.iteri (fun k c -> Array1.unsafe_set s.b ((8 * at) + k) c) saved)
    kept;
  s.w.{tb.at + t_count} <- List.length kept

let micro x = Float.to_int (x *. 1e6)

(* GCRA over every worker's requests, under the table's lock: the index of the key that refused, -1 if none, and how
   late in seconds; all of them counted, or none. *)
let admit tb keys gaps tolerances now =
  let s = tb.s and n = Array.length keys and now_us = micro now in
  let hashes = Array.map (fun k -> Hashtbl.seeded_hash s.seed k) keys in
  lock s (tb.at + t_lock);
  let found = Array.init n (fun k -> find tb hashes.(k) keys.(k)) in
  let refused = ref (-1) and late = ref 0. and times = Array.make n 0 in
  for k = 0 to n - 1 do
    let due = if found.(k) >= 0 then s.w.{found.(k) + 10} else 0 in
    let t = if due > now_us then due else now_us in
    let over = Float.of_int (t - now_us) /. 1e6 -. tolerances.(k) in
    if !refused < 0 && over > 0. then (refused := k; late := over);
    times.(k) <- t + micro gaps.(k)
  done;
  if !refused < 0 then begin
    let seq = s.w.{tb.at + t_seq} + 1 and moved = ref false in
    s.w.{tb.at + t_seq} <- seq;
    for k = 0 to n - 1 do
      (* a key that was there is where the first search found it, unless room was made, which moves the keys; one that
         wasn't is searched again, as a key before it may have taken its slot *)
      let at = if found.(k) >= 0 && not !moved then found.(k) else find tb hashes.(k) keys.(k) in
      let at =
        if at >= 0 then at
        else begin
          let at =
            if s.w.{tb.at + t_count} + 1 > s.w.{tb.at + t_most} then (make_room tb now_us; moved := true; find tb hashes.(k) keys.(k))
            else at in
          if at >= 0 then at
          else begin
            let at = -1 - at in
            put_key s (at + 1) keys.(k);
            s.w.{at} <- hashes.(k) + 1;
            s.w.{tb.at + t_count} <- s.w.{tb.at + t_count} + 1;
            at
          end
        end
      in
      s.w.{at + 10} <- times.(k);
      s.w.{at + 11} <- seq
    done
  end;
  unlock s (tb.at + t_lock);
  !refused, !late

(* Every worker empties its table at its next read. *)
let empty tb =
  ignore (add tb.s.w (tb.at + t_emptied) 1);
  tb.seen_emptied <- tb.seen_emptied + 1;
  ignore (add tb.s.w (tb.at + t_gen) 1)

(* A key forgotten everywhere: written in this worker's column for the others, or, too long to write or without a
   column, the whole table emptied. *)
let forget tb key =
  let s = tb.s in
  if s.column < 0 || String.length key > key_bytes then empty tb
  else begin
    let head = tb.at + t_heads + s.column in
    let n = s.w.{head} in
    let e = tb.rings + (((s.column * ring) + (n mod ring)) * entry_words) in
    ignore (cas s.w e s.w.{e} 0);
    put_key s (e + 1) key;
    ignore (cas s.w e 0 (n + 1));
    ignore (add s.w head 1);
    tb.seen.(s.column) <- n + 1;
    ignore (add s.w (tb.at + t_gen) 1)
  end

(* What another worker forgot or emptied since the last time, applied here: [remove] a key, [reset] the whole table. A
   column that wrote past what its ring remembers empties the table, which is always right for values read again. The
   generation is read as a plain word, which costs a read of a line that stays in this core's cache, then, once it
   changed, read again by an atomic operation, a full barrier, before the heads and the rings. *)
let sync tb remove reset =
  let s = tb.s in
  if s.w.{tb.at + t_gen} <> tb.seen_gen then begin
    let g = load s (tb.at + t_gen) in
    tb.seen_gen <- g;
    let emptied = load s (tb.at + t_emptied) in
    let whole = ref (emptied <> tb.seen_emptied) in
    tb.seen_emptied <- emptied;
    for k = 0 to s.columns - 1 do
      let head = load s (tb.at + t_heads + k) in
      if head < tb.seen.(k) || head - tb.seen.(k) > ring then whole := true
      else if not !whole then
        for n = tb.seen.(k) to head - 1 do
          let e = tb.rings + (((k * ring) + (n mod ring)) * entry_words) in
          let key = if load s e = n + 1 then key_at s (e + 1) else None in
          match key with
          | Some key when load s e = n + 1 -> remove key
          | _ -> whole := true
        done;
      tb.seen.(k) <- head
    done;
    if !whole then reset ()
  end

let link s name most : Cesia.Types.link option =
  Option.map
    (fun tb ->
       { Cesia.Types.admit = admit tb; forget = forget tb; empty = (fun () -> empty tb); emptied = (fun () -> load s (tb.at + t_emptied));
         sync = sync tb })
    (table s name most)

(* A ring's region: the number of the last value pushed by any worker; then, for each column, a ring of [size] entries
   of 128 words: the value's number (0 while it is written), its length in bytes, the value in the form below. A worker
   writes in its column only; a reader takes the entries of every column past a number, in the order of their numbers,
   and keeps an entry only if its number is the same after its bytes were copied (a seqlock). *)
let ring_entry = 128
let ring_bytes = 8 * (ring_entry - 2)

(* A value in a shared ring: a byte, its tag, then: missing 0, true 1, false 2; an integer 3 or a float 4, 8 bytes; a
   text 5, its length in 2 bytes and its bytes; a list 6 or a map 7, its count in 2 bytes and its values, a map's keys,
   texts, then its values. It holds what JSON holds, and comes back as json.Parse would read json.Text of it: a
   struct as the map of its public fields, a key as its text, an array of several dimensions as lists of lists; but a
   float keeps its bits, NaN too, and a text its bytes. No JSON text is made: a line of a log goes in 0.24 us, not 2.4.
   Past the bytes of an entry, [Exit]. *)
let tag b p n k = if p + n > ring_bytes then raise Exit else Bytes.unsafe_set b p (Char.unsafe_chr k)

let group b p k n = if n > 0xFFFF then raise Exit else (tag b p 3 k; Bytes.set_uint16_le b (p + 1) n; p + 3)

let put_text b p s = let n = String.length s in tag b p (3 + n) 5; Bytes.set_uint16_le b (p + 1) n; Bytes.blit_string s 0 b (p + 3) n; p + 3 + n

let rec put ctx b p (v : Types.t) =
  match v with
  | Missing -> tag b p 1 0; p + 1
  | True -> tag b p 1 1; p + 1
  | False -> tag b p 1 2; p + 1
  | Int i -> tag b p 9 3; Bytes.set_int64_le b (p + 1) (Int64.of_int i); p + 9
  | Float x -> tag b p 9 4; Bytes.set_int64_le b (p + 1) (Int64.bits_of_float x); p + 9
  | Text t -> put_text b p t
  | Array a when Array.length a.dims > 0 ->
    (* the first index outermost, as json.Text writes it *)
    let rec nest p d at stride =
      let rec items p i =
        if i = a.dims.(d) then p
        else items (if d = Array.length a.dims - 1 then put ctx b p (Value.elt a (at + (i * stride))) else nest p (d + 1) (at + (i * stride)) (stride * a.dims.(d))) (i + 1) in
      items (group b p 6 a.dims.(d)) 0 in
    nest p 0 0 1
  | Array a -> let rec items p k = if k = a.rows * a.cols then p else items (put ctx b p (Value.elt a k)) (k + 1) in items (group b p 6 (a.rows * a.cols)) 0
  | Struct { shape = { sname = Some _; names; _ }; fields; _ } ->
    let n = ref 0 and q = ref (group b p 7 0) in
    for k = 0 to Trie.nvals fields - 1 do if Lexer.is_public names.(k) then (incr n; q := put_text b !q names.(k)) done;
    for k = 0 to Trie.nvals fields - 1 do if Lexer.is_public names.(k) then q := put ctx b !q (Trie.vget fields k) done;
    Bytes.set_uint16_le b (p + 1) !n;
    !q
  | Dict { keys = { deep = Flat; ks; _ }; vals; _ } ->
    (* a map of one block, read in place *)
    let q = ref (group b p 7 (Trie.nvals vals)) in
    for k = 0 to Trie.nvals vals - 1 do q := put_text b !q (Value.text_of ctx ks.(k)) done;
    for k = 0 to Trie.nvals vals - 1 do q := put ctx b !q (Trie.vget vals k) done;
    !q
  | Dict _ ->
    let o = Value.items v in
    let q = ref (group b p 7 (Array.length o / 2)) in
    for k = 0 to (Array.length o / 2) - 1 do q := put_text b !q (Value.text_of ctx o.(2 * k)) done;
    for k = 0 to (Array.length o / 2) - 1 do q := put ctx b !q o.((2 * k) + 1) done;
    !q
  | v -> Runtime.fail ctx Type (Messages.plain (Printf.sprintf "A ring that the workers share holds data, not %s." (Value.describe v)))

(* The value that [put] wrote from [!p], its lists packed as json.Parse packs them and its maps of the same keys sharing
   them ([last]); bytes cut short raise Invalid_argument. *)
let rec get (ctx : Types.ctx) b p last : Types.t =
  let text () = let n = Bytes.get_uint16_le b !p in p := !p + 2 + n; Bytes.sub_string b (!p - n) n in
  let word () = p := !p + 8; Bytes.get_int64_le b (!p - 8) in
  let k = Bytes.get_uint8 b !p in
  incr p;
  match k with
  | 0 -> Missing
  | 1 -> True
  | 2 -> False
  | 3 -> Int (Int64.to_int (word ()))
  | 4 -> Float (Int64.float_of_bits (word ()))
  | 5 -> Text (text ())
  | 6 | 7 ->
    let n = Bytes.get_uint16_le b !p in
    p := !p + 2;
    if k = 6 then begin
      let l = Arrays.builder () and site = ctx.site in
      for _ = 1 to n do
        match Bytes.get_uint8 b !p with
        | 3 -> incr p; Arrays.add_int ctx site l (Int64.to_int (word ()))
        | 4 -> incr p; Arrays.add_float ctx site l (Int64.float_of_bits (word ()))
        | _ -> Arrays.add ctx site l (get ctx b p last)
      done;
      Runtime.pay ctx n;
      if n = 0 then Arrays.list [||] else Arrays.built l
    end
    else if n = 0 then Dict.empty ()
    else begin
      let items = Array.make (2 * n) Types.Missing in
      for i = 0 to n - 1 do
        if Bytes.get_uint8 b !p <> 5 then invalid_arg "a key";
        incr p;
        items.(2 * i) <- Text (text ())
      done;
      for i = 0 to n - 1 do items.((2 * i) + 1) <- get ctx b p last done;
      let m = Trie.of_items ~like:!last items in
      if Trie.keys_of_map m != Trie.no_keys then last := Trie.keys_of_map m;
      m
    end
  | _ -> invalid_arg "a tag"

(* A value into [s.out]: a map of one block made at the same place of the code as the last one pushed, its keys the
   same block, gets the bytes of its keys copied as they were written then (a request's log line: 9 keys). *)
let put_top ctx s (v : Types.t) =
  match v with
  | Dict { keys = { deep = Flat; ks; _ }; vals; _ } when ks == s.keys_of && Trie.nvals vals = s.keys_n ->
    let q = ref (group s.out 0 7 s.keys_n + s.keys_len) in
    Bytes.blit s.keys 0 s.out 3 s.keys_len;
    for k = 0 to s.keys_n - 1 do q := put ctx s.out !q (Trie.vget vals k) done;
    !q
  | Dict { keys = { deep = Flat; ks; _ }; vals; _ } ->
    let len = put ctx s.out 0 v and n = Trie.nvals vals in
    let k = ref 3 in
    for _ = 1 to n do k := !k + 3 + Bytes.get_uint16_le s.out (!k + 1) done;
    Bytes.blit s.out 3 s.keys 0 (!k - 3);
    s.keys_of <- ks; s.keys_n <- n; s.keys_len <- !k - 3;
    len
  | v -> put ctx s.out 0 v

let too_long = lazy (Trie.of_items [| Text "Message"; Text "a value too long for a ring that the workers share" |])

let ring_link s name size : Types.ring option =
  match region ~locked:false s ("ring " ^ name) (8 + (s.columns * size * ring_entry)) with
  | None -> None
  | Some (at, _) ->
    let mine = ref 0 in
    let entry col k = at + 8 + (((col * size) + (k mod size)) * ring_entry) in
    let push ctx v =
      let len = try put_top ctx s v with Exit -> put ctx s.out 0 (Lazy.force too_long) in
      let seq = add s.w at 1 + 1 in
      if s.column >= 0 then begin
        let e = entry s.column !mine in
        ignore (cas s.w e s.w.{e} 0);
        s.w.{e + 1} <- len;
        for k = 0 to (len - 1) / 8 do Array1.unsafe_set s.l (e + 2 + k) (Bytes.get_int64_le s.out (8 * k)) done;
        ignore (cas s.w e 0 seq);
        incr mine
      end;
      seq
    in
    let since ctx after =
      let after = max after 0 and last = load s at and got = ref [] in
      for col = 0 to s.columns - 1 do
        for k = 0 to size - 1 do
          let e = entry col k in
          if s.w.{e} > after then begin
            (* its number read again by an atomic operation, a barrier before its bytes *)
            let n = load s e and len = s.w.{e + 1} in
            if n > after && len > 0 && len <= ring_bytes then begin
              let b = Bytes.create (8 * (((len - 1) / 8) + 1)) in
              for i = 0 to (len - 1) / 8 do Bytes.set_int64_le b (8 * i) (Array1.unsafe_get s.l (e + 2 + i)) done;
              if load s e = n then got := (n, len, b) :: !got
            end
          end
        done
      done;
      let sorted = List.sort (fun (n, _, _) (n', _, _) -> compare n n') !got and last_keys = ref Trie.no_keys in
      let value (_, len, b) = let p = ref 0 in match get ctx b p last_keys with v when !p = len -> Some v | _ | (exception Invalid_argument _) -> None in
      let extra = List.length sorted - size in
      last, Array.of_list (List.filter_map value (if extra > 0 then List.filteri (fun i _ -> i >= extra) sorted else sorted))
    in
    Some { Types.push; since }

(* The metrics of every worker (std/metrics): a directory of the series, each its kind (1 a counter, 2 a histogram) and
   its text, its name and its labels as Prometheus writes them, made once by the first worker that counts it; and their
   numbers, a column of floats for each worker, which only it writes, summed when a worker is scraped. *)
let m_most = 4096
let m_cells = 13
let m_text_words = 1 lsl 15

type metrics = { ms : t; mat : int; texts : int; cells : int }

let metrics s =
  let dir = 8 + (4 * m_most) in
  match region s "metrics" (dir + m_text_words + (s.columns * m_most * m_cells)) with
  | None -> None
  | Some (at, _) -> Some { ms = s; mat = at; texts = at + dir; cells = at + dir + m_text_words }

let m_count = 1 and m_used = 2

(* The first cell of a series, made if it is new: -1 when the directory is full. *)
let series m kind text =
  let s = m.ms in
  let entry e = m.mat + 8 + (4 * e) in
  let text_of e = let at = entry e in String.init s.w.{at + 2} (fun i -> Array1.unsafe_get s.b ((8 * m.texts) + s.w.{at + 1} + i)) in
  let rec find e n = if e >= n then None else if s.w.{entry e} = kind && text_of e = text then Some (e * m_cells) else find (e + 1) n in
  match find 0 (load s (m.mat + m_count)) with
  | Some cell -> cell
  | None ->
    lock s m.mat;
    let n = s.w.{m.mat + m_count} in
    let cell =
      match find 0 n with
      | Some cell -> cell
      | None ->
        let used = s.w.{m.mat + m_used} in
        if n >= m_most || used + String.length text > 8 * m_text_words then -1
        else begin
          String.iteri (fun i c -> Array1.unsafe_set s.b ((8 * m.texts) + used + i) c) text;
          let at = entry n in
          s.w.{at} <- kind;
          s.w.{at + 1} <- used;
          s.w.{at + 2} <- String.length text;
          s.w.{m.mat + m_used} <- used + String.length text;
          ignore (add s.w (m.mat + m_count) 1);
          n * m_cells
        end
    in
    unlock s m.mat;
    cell

(* Adds to a cell of this worker's column. *)
let bump m cell x =
  if cell >= 0 && m.ms.column >= 0 then begin
    let at = m.cells + (m.ms.column * m_most * m_cells) + cell in
    m.ms.f.{at} <- m.ms.f.{at} +. x
  end

(* Every family, in the order its first series was made, its name and kind, with each of its series (its labels, its
   cells summed over the workers) in the order they were made. *)
let scrape m =
  let s = m.ms in
  let all = List.init (load s (m.mat + m_count)) (fun e ->
      let at = m.mat + 8 + (4 * e) in
      let text = String.init s.w.{at + 2} (fun i -> Array1.unsafe_get s.b ((8 * m.texts) + s.w.{at + 1} + i)) in
      let sum k =
        let total = ref 0. in
        for col = 0 to s.columns - 1 do total := !total +. s.f.{m.cells + (col * m_most * m_cells) + (e * m_cells) + k} done;
        !total in
      let i = Option.value (String.index_opt text '\000') ~default:0 in
      let series : Cesia_sys.Observe.series =
        if s.w.{at} = 1 then Count (ref (sum 0), -1)
        else Spread { counts = Array.init 11 (fun k -> Float.to_int (sum k)); sum = sum 11; n = Float.to_int (sum 12); cell = -1 } in
      String.sub text 0 i, (String.sub text (i + 1) (String.length text - i - 1), series)) in
  let names = List.rev (List.fold_left (fun acc (n, _) -> if List.mem n acc then acc else n :: acc) [] all) in
  List.map (fun name ->
      let mine = List.filter_map (fun (n, x) -> if n = name then Some x else None) all in
      name, (match mine with (_, Cesia_sys.Observe.Spread _) :: _ -> "histogram" | _ -> "counter"), mine) names

(* A worker's, at its first shared table, ring or metric: the file mapped, made by the first worker that comes, whose
   header it writes while the others wait for it, at most a second; [column], the slot that its supervisor gave this
   worker, of [columns]. *)
let attach path ~column ~columns : Cesia_sys.Sys_modules.shared option =
  match Unix.openfile path [ Unix.O_RDWR; Unix.O_CREAT; Unix.O_CLOEXEC ] 0o600 with
  | exception Unix.Unix_error _ -> None
  | fd ->
    let mapped =
      match
        if (Unix.fstat fd).Unix.st_size < size_words * 8 then Unix.ftruncate fd (size_words * 8);
        map fd, bytes_of fd, floats_of fd, longs_of fd
      with
      | m -> Some m
      | exception Unix.Unix_error _ -> None
    in
    Unix.close fd;
    Option.bind mapped (fun (w, b, f, l) ->
        if cas w 0 0 1 then begin
          w.{h_columns} <- columns;
          w.{h_seed} <- Random.State.bits (Random.State.make_self_init ());
          w.{h_next} <- directory + (4 * entries);
          ignore (cas w 0 1 magic)
        end;
        let rec ready n = add w 0 0 = magic || (n > 0 && (Unix.sleepf 0.001; ready (n - 1))) in
        if not (ready 1000) || column < 0 || column >= w.{h_columns} then None
        else begin
          let t = { w; b; f; l; columns = w.{h_columns}; column; pid = Unix.getpid (); seed = w.{h_seed}; out = Bytes.create ring_bytes;
                    keys = Bytes.create ring_bytes; keys_of = [||]; keys_n = -1; keys_len = 0 } in
          let cells m = { Cesia_sys.Observe.series = series m; bump = bump m; scrape = (fun () -> scrape m) } in
          Some { Cesia_sys.Sys_modules.table = link t; ring = ring_link t; cells = Option.map cells (metrics t) }
        end)
