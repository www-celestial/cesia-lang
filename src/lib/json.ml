open Types

exception Bad of string

let max_depth = 1000

(* The high bit of each byte of a word that is zero, and of no other: the test of Hacker's Delight, 6-1, exact, as in
   Native, here again so that it stays inline in every profile. *)
let lows = 0x7F7F7F7F7F7F7F7FL
let[@inline] zero_bytes t = Int64.lognot (Int64.logor (Int64.logor (Int64.add (Int64.logand t lows) lows) t) lows)

(* Does a word of eight bytes hold one that a text can't keep as it is: a quote, a backslash, or a control character,
   whose three high bits are zero? Texts are read and written eight bytes at a time (SWAR). *)
let[@inline] stops w =
  not (Int64.equal 0L (Int64.logor (zero_bytes (Int64.logand w 0xE0E0E0E0E0E0E0E0L))
                         (Int64.logor (zero_bytes (Int64.logxor w 0x2222222222222222L)) (zero_bytes (Int64.logxor w 0x5C5C5C5C5C5C5C5CL)))))

(* Or one that isn't ASCII, whose high bit is set: its character is checked to be UTF-8, in the same pass. *)
let[@inline] stops_high w = Int64.logand w 0x8080808080808080L <> 0L || stops w

(* The bytes of the character of UTF-8 at [k], or 0 for bytes that aren't one: JSON is UTF-8 (RFC 8259, 8.1), and a text
   of other bytes, as FF FE or the overlong C0 AF, is refused rather than kept, read or written. *)
let[@inline] utf8_at s k = let d = String.get_utf_8_uchar s k in if Uchar.utf_decode_is_valid d then Uchar.utf_decode_length d else 0

(* The powers of ten that a double holds exactly, 10^0 to 10^22: the fast path of the numbers. Written out, a constant
   that the start copies, where Array.init made them by float_of_string at every start, JSON or not. *)
let exact_tens =
  [| 1e0; 1e1; 1e2; 1e3; 1e4; 1e5; 1e6; 1e7; 1e8; 1e9; 1e10; 1e11; 1e12; 1e13; 1e14; 1e15; 1e16; 1e17; 1e18; 1e19; 1e20;
     1e21; 1e22 |]

let parse_text ctx s =
  let n = String.length s and i = ref 0 in
  (* A value as deep as the limit of values could not be shown, or even compared. *)
  let max_depth = min max_depth (ctx.w.limits.nesting / 2) in
  let peek () = if !i < n then s.[!i] else '\000' in
  let bad text = raise (Bad (Messages.json_at text (!i + 1))) in
  let spaces () =
    while !i < n && (match s.[!i] with ' ' | '\n' | '\r' | '\t' -> true | _ -> false) do
      incr i
    done
  in
  let word w v =
    let m = String.length w in
    if !i + m <= n && String.equal (String.sub s !i m) w then begin
      i := !i + m;
      v
    end else bad Messages.json_unexpected
  in
  let hex4 () =
    if !i + 4 > n then bad Messages.json_short_escape;
    match int_of_string_opt ("0x" ^ String.sub s !i 4) with
    | Some c when String.for_all (function '0' .. '9' | 'a' .. 'f' | 'A' .. 'F' -> true | _ -> false) (String.sub s !i 4) ->
      i := !i + 4;
      c
    | _ -> bad Messages.json_hex_escape
  in
  let unicode b =
    let c = hex4 () in
    let code =
      if c >= 0xD800 && c <= 0xDBFF then begin
        if not (!i + 2 <= n && s.[!i] = '\\' && s.[!i + 1] = 'u') then bad Messages.json_surrogate;
        i := !i + 2;
        let low = hex4 () in
        if low < 0xDC00 || low > 0xDFFF then bad Messages.json_surrogate;
        0x10000 + ((c - 0xD800) lsl 10) + (low - 0xDC00)
      end
      else if c >= 0xDC00 && c <= 0xDFFF then bad Messages.json_surrogate
      else c
    in
    Buffer.add_utf_8_uchar b (Uchar.of_int code)
  in
  (* The end of a run of bytes that a text keeps as they are, from j: its closing quote, an escape, a control character
     or the end of the document. A byte past ASCII outside a text is no token: only a text needs the test of UTF-8. *)
  let rec plain j =
    if j + 8 <= n && not (stops_high (String.get_int64_le s j)) then plain (j + 8)
    else if j >= n then j
    else
      match s.[j] with
      | '"' | '\\' -> j
      | c when c < ' ' -> j
      | c when c < '\128' -> plain (j + 1)
      | _ ->
        (match utf8_at s j with
         | 0 -> i := j; bad Messages.json_utf8
         | w -> plain (j + w))
  in
  let text () =
    incr i;
    let j = plain !i in
    if j < n && s.[j] = '"' then begin
      (* No escape, as in most texts: one copy of the run. *)
      let t = String.sub s !i (j - !i) in
      i := j + 1;
      t
    end else begin
      let b = Buffer.create (max 16 (2 * (j - !i))) in
      Buffer.add_substring b s !i (j - !i);
      i := j;
      let rec go () =
        if !i >= n then bad Messages.json_open_text;
        match s.[!i] with
        | '"' -> incr i
        | '\\' ->
          incr i;
          let c = peek () in
          incr i;
          (match c with
           | '"' | '\\' | '/' -> Buffer.add_char b c
           | 'n' -> Buffer.add_char b '\n'
           | 't' -> Buffer.add_char b '\t'
           | 'r' -> Buffer.add_char b '\r'
           | 'b' -> Buffer.add_char b '\b'
           | 'f' -> Buffer.add_char b '\012'
           | 'u' -> unicode b
           | _ -> bad Messages.json_bad_escape);
          go ()
        | c when c < ' ' -> bad Messages.json_control
        | _ ->
          let j = plain !i in
          Buffer.add_substring b s !i (j - !i);
          i := j;
          go ()
      in
      go ();
      Buffer.contents b
    end
  in
  let digits () =
    let start = !i in
    while peek () >= '0' && peek () <= '9' do
      incr i
    done;
    if !i = start then bad Messages.json_digits
  in
  (* A number, read into [an_int] or [a_float], without a copy of its text when it is short: an integer of at most 18
     digits is summed digit by digit, and a decimal of at most 15 significant digits with a power of ten at most 22 away
     is their product or quotient, one rounding of two exact doubles, the double nearest to the decimal, as Clinger
     (1990) showed; any other goes through float_of_string, as all did before. Whether it is an integer. *)
  let an_int = ref 0 and a_float = ref 0.0 and big = ref None in
  let number_in () =
    let start = !i in
    let neg = peek () = '-' in
    if neg then incr i;
    let first = !i in
    if peek () = '0' then incr i else digits ();
    let last = !i in
    let whole = ref true and frac = ref !i and frac_end = ref !i and ten = ref 0 and ten_ok = ref true in
    if peek () = '.' then begin
      whole := false;
      incr i;
      frac := !i;
      digits ();
      frac_end := !i
    end;
    if peek () = 'e' || peek () = 'E' then begin
      whole := false;
      incr i;
      let minus = peek () = '-' in
      if peek () = '+' || peek () = '-' then incr i;
      let from = !i in
      digits ();
      if !i - from > 5 then ten_ok := false
      else
        for k = from to !i - 1 do
          ten := (!ten * 10) + Char.code s.[k] - 48
        done;
      if minus then ten := - !ten
    end;
    let slow () =
      let t = String.sub s start (!i - start) in
      match if !whole then int_of_string_opt t else None with
      | Some v -> an_int := v; true
      (* An integer past 63 bits keeps its digits, as the text of them: an ID or a hash a float rounded. *)
      | None when !whole -> big := Some t; false
      | None ->
        let x = float_of_string t in
        if Float.abs x = infinity then bad Messages.json_large;
        a_float := x;
        false
    in
    if !whole then begin
      if last - first > 18 then slow ()
      else begin
        let v = ref 0 in
        for k = first to last - 1 do
          v := (!v * 10) + Char.code s.[k] - 48
        done;
        an_int := (if neg then - !v else !v);
        true
      end
    end
    else begin
      let m = ref 0 and kept = ref 0 in
      let take k =
        let d = Char.code s.[k] - 48 in
        if !m > 0 || d > 0 then begin
          incr kept;
          m := (!m * 10) + d
        end
      in
      for k = first to last - 1 do take k done;
      for k = !frac to !frac_end - 1 do take k done;
      let e = !ten - (!frac_end - !frac) in
      if !kept > 15 || not !ten_ok || e > 22 || e < -22 then slow ()
      else begin
        let x = if e >= 0 then float_of_int !m *. exact_tens.(e) else float_of_int !m /. exact_tens.(- e) in
        a_float := (if neg then -. x else x);
        false
      end
    end
  in
  let number () =
    if number_in () then Int !an_int else match !big with Some t -> big := None; Text t | None -> Float !a_float
  in
  (* Rows of one document often have the same keys: they share them, as the maps of one literal do. *)
  let last = ref Trie.no_keys in
  let rec value depth =
    if depth > max_depth then bad Messages.json_deep;
    spaces ();
    match peek () with
    | '{' -> obj depth
    | '[' -> arr depth
    | '"' -> Text (text ())
    | 't' -> word "true" True
    | 'f' -> word "false" False
    | 'n' -> word "null" Missing
    | '-' | '0' .. '9' -> number ()
    | _ -> bad Messages.json_no_value
  and arr depth =
    incr i;
    spaces ();
    if peek () = ']' then begin
      incr i;
      Arrays.list [||]
    end else begin
      (* The values go into the store of the list as they come: a list of numbers, as the places of a scene, is read
         without a box for each. *)
      let b = Arrays.builder () and site = ctx.site and count = ref 0 in
      let rec go () =
        spaces ();
        (match peek () with
         | '-' | '0' .. '9' ->
           if depth + 1 > max_depth then bad Messages.json_deep;
           if number_in () then Arrays.add_int ctx site b !an_int
           else (match !big with Some t -> big := None; Arrays.add ctx site b (Text t) | None -> Arrays.add_float ctx site b !a_float)
         | _ -> Arrays.add ctx site b (value (depth + 1)));
        incr count;
        spaces ();
        match peek () with
        | ',' -> incr i; go ()
        | ']' -> incr i
        | _ -> bad Messages.json_no_comma_array
      in
      go ();
      Runtime.pay ctx !count;
      Arrays.built b
    end
  and obj depth =
    incr i;
    spaces ();
    if peek () = '}' then begin
      incr i;
      Dict.empty ()
    end else begin
      let rec go items =
        spaces ();
        if peek () <> '"' then bad Messages.json_key;
        let key = text () in
        spaces ();
        if peek () <> ':' then bad Messages.json_colon;
        incr i;
        let items = value (depth + 1) :: Text key :: items in
        spaces ();
        match peek () with
        | ',' -> incr i; go items
        | '}' -> incr i; items
        | _ -> bad Messages.json_no_comma_object
      in
      let m = Trie.of_items ~like:!last (Array.of_list (List.rev (go []))) in
      (match Trie.keys_of_map m with k when k != Trie.no_keys -> last := k | _ -> ());
      m
    end
  in
  let v = value 0 in
  spaces ();
  if !i < n then bad Messages.json_after;
  v

let read ctx s = try parse_text ctx s with Bad text -> Runtime.fail ctx User (Messages.plain text)

let parse ctx (a : t array) =
  let s = Native.text_arg ctx "Parse" a.(0) in
  Runtime.pay_bytes ctx (String.length s);
  match parse_text ctx s with
  | v -> Value.ok ctx.w v
  | exception Bad text -> Value.failure ctx.w "json" text

(* The bytes between two that need an escape go as one run. Whether the text is UTF-8, each character past ASCII
   checked as it goes by. *)
let add_text b s =
  Buffer.add_char b '"';
  let n = String.length s in
  let rec go from k =
    if k + 8 <= n && not (stops_high (String.get_int64_le s k)) then go from (k + 8)
    else if k >= n then begin
      Buffer.add_substring b s from (n - from);
      true
    end
    else
      match s.[k] with
      | ('"' | '\\') as c ->
        Buffer.add_substring b s from (k - from);
        Buffer.add_char b '\\';
        Buffer.add_char b c;
        go (k + 1) (k + 1)
      | c when c < ' ' ->
        Buffer.add_substring b s from (k - from);
        Buffer.add_string b (match c with '\n' -> "\\n" | '\t' -> "\\t" | '\r' -> "\\r" | c -> Printf.sprintf "\\u%04x" (Char.code c));
        go (k + 1) (k + 1)
      | c when c < '\128' -> go from (k + 1)
      | _ -> (match utf8_at s k with 0 -> false | w -> go from (k + w))
  in
  let utf8 = go 0 0 in
  Buffer.add_char b '"';
  utf8

let write ctx ~pretty v =
  let b = Buffer.create 64 in
  let line depth = if pretty then begin
      Buffer.add_char b '\n';
      Buffer.add_string b (String.make (2 * depth) ' ')
    end
  in
  (* n items between an opening and a closing character, add k writing the k-th: a loop, no list made. *)
  let group opening closing depth n add =
    Buffer.add_char b opening;
    if n > 0 then begin
      for k = 0 to n - 1 do
        if k > 0 then Buffer.add_char b ',';
        line (depth + 1);
        add k
      done;
      line depth
    end;
    Buffer.add_char b closing
  in
  let bad x = Runtime.fail ctx Type (Messages.json_value (Value.describe x)) in
  (* A text that isn't UTF-8 would make JSON that isn't: refused, as a NaN is. *)
  let text s = if not (add_text b s) then Runtime.fail ctx Type Messages.json_not_utf8 in
  let next = ref Value.reserve_every in
  let rec go depth x =
    if depth > max_depth then Runtime.fail ctx Type (Messages.json_nested max_depth);
    if Buffer.length b >= !next then next := Value.grown ctx b !next;
    match x with
    | Missing -> Buffer.add_string b "null"
    | True -> Buffer.add_string b "true"
    | False -> Buffer.add_string b "false"
    | Int i -> Buffer.add_string b (string_of_int i)
    | Float f ->
      if Float.is_nan f || Float.abs f = infinity then bad x;
      Buffer.add_subbytes b Value.scratch 0 (Ryu.write Value.scratch 0 f)
    | Text s -> text s
    | Array a when Array.length a.dims > 0 ->
      (* Lists in lists, the first index outermost, so that x[i][j][k] of the JSON is a[i, j, k]. *)
      Runtime.pay ctx (a.rows * a.cols);
      let rec nest depth d at stride =
        let below = stride * a.dims.(d) in
        if d = Array.length a.dims - 1 then group '[' ']' depth a.dims.(d) (fun i -> go (depth + 1) (Value.elt a (at + (i * stride))))
        else group '[' ']' depth a.dims.(d) (fun i -> nest (depth + 1) (d + 1) (at + (i * stride)) below)
      in
      if depth + Array.length a.dims > max_depth then Runtime.fail ctx Type (Messages.json_nested max_depth);
      nest depth 0 0 1
    | Array a ->
      Runtime.pay ctx (a.rows * a.cols);
      group '[' ']' depth (a.rows * a.cols) (fun k -> go (depth + 1) (Value.elt a k))
    | Struct { shape = { sname = Some _; _ } as shape; fields = s; _ } ->
      let fields = Trie.vals_array s in
      (* Public fields only: a small one, a password hash, never leaks into a response. *)
      Runtime.charge ctx (Array.length fields + 1);
      let public = Array.of_list (List.filter (fun k -> Lexer.is_public shape.names.(k)) (List.init (Array.length fields) Fun.id)) in
      group '{' '}' depth (Array.length public) (fun k -> member depth shape.names.(public.(k)) fields.(public.(k)))
    | Dict _ ->
      let o = Value.items x in
      Runtime.charge ctx ((Array.length o / 2) + 1);
      group '{' '}' depth (Array.length o / 2) (fun k -> member depth (Value.text_of ctx o.(2 * k)) o.((2 * k) + 1))
    | _ -> bad x
  and member depth k v =
    text k;
    Buffer.add_char b ':';
    if pretty then Buffer.add_char b ' ';
    go (depth + 1) v
  in
  go 0 v;
  Text (Buffer.contents b)

let text ctx v = match write ctx ~pretty:false v with Text s -> s | _ -> ""

let natives =
  [ "Parse", Native.nat ~result:true "Parse" 1 1 parse;
    "Text", Native.nat "Text" 1 1 (fun ctx a -> write ctx ~pretty:false a.(0));
    "Pretty", Native.nat "Pretty" 1 1 (fun ctx a -> write ctx ~pretty:true a.(0)) ]
