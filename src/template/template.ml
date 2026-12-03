(* http.Template's plugin cesia_template.cmxs, loaded at the first call of filled (std/http's Template): the reader,
   which finds where each {{name}} of a source lands; the escapers, which write a value for that place; and the fill.
   The reader cuts a source into its pieces: a text before each slot and one after the last, each slot with the kind of
   the place its value lands in, the quotes it is inside (q, u, innermost first) and what that kind needs (the part of a
   URL, the template's text around the value in a URL or a name, a url() of CSS, the spaces beside a JSON value, a value
   refused after a \, an empty value without quotes). It reads the source once, as a browser reads a page (Go's
   html/template contexts: the text, a tag, an attribute's name and value by its kind, a URL and its part, a srcset, a
   meta refresh, JavaScript and its strings, template literals, regular expressions and comments, CSS and its strings
   and url(), the escapes of a script's text, a srcdoc's own document), the character references of HTML and the escapes
   of CSS decoded where a browser decodes them. A {{...}} whose name holds a byte of HTML's markup (angle brackets,
   quotes, backquote, &, =, braces) or a control character is no slot: it stays as text. The pieces of a source are
   kept from its second use on (ready). Positions are counted from 1, as the texts of Cesia count them; 0 is none.
   The reader is one record that each step changes in place and the place where the next step starts: a step makes
   nothing (no copy of the reader, no pair), a tag and its attributes are classified where they are, without a copy of
   their names, and a tag whose attributes are all plain text is read in a loop of its own. The escapers and the fill
   are here too, not in std/http: a program that uses std/http without Template loads none of them. *)
open Types

(* min and max of two ints compared as ints: Stdlib's are polymorphic, a call into the runtime each. *)
let min (a : int) b = if a < b then a else b
let max (a : int) b = if a > b then a else b

(* The state of the reader (Go's context): S of std/http's reader. *)
type place =
  | Html | Rcdata | Comment | Bogus | Lt | Lt_slash | Tag_name | In_tag | Attr_name | After_name | Before_value
  | Attr | Url | Meta_url | Srcset | Meta
  | Js | Js_dq | Js_sq | Js_tmpl | Js_re | Js_block | Js_line
  | Css | Css_dq | Css_sq | Css_url | Css_dq_url | Css_sq_url | Css_block | Css_line

(* The kind of the attribute whose value is read: a URL, JavaScript (on...), CSS (style), a srcset, a srcdoc (attr_kind),
   a script's type, a meta's content; A_none for plain text. *)
type akind = A_none | A_url | A_js | A_css | A_srcset | A_srcdoc | A_scripttype | A_metacontent

(* The part of a URL: at its start, open while its scheme is open (its text kept in head), its path, its query or
   fragment (after a ? or a #); U_none outside a URL. *)
type upart = U_none | U_start | U_open | U_path | U_query

(* The part of a srcset: between candidates, in a candidate's URL, in its descriptors. *)
type sub = S_none | S_between | S_url | S_desc

(* The escape of a script's text (HTML's script data states): <!-- (E_esc), <script> inside it (E_dbl). *)
type esc = E_none | E_esc | E_dbl

(* Where the reader is: st its state; elem the element whose text isn't HTML (script, style, textarea, title...) or
   meta, in small letters, else ""; akind the kind of the attribute; quote that of its value (a double or a single
   quote, a space for none, '\000' outside a value); fresh at the start of a value without quotes; url the part of a
   URL and head its text since its start while its scheme is open; sub the part of a srcset; re whether a / starts a
   regular expression in JavaScript (else a division); braces the depths of the braces of the ${...} of template
   literals, innermost first; esc the escape of a script's text; is_js whether a script element is JavaScript and
   stype its type as written, dyn a value in that type; doc the reader of the document inside a srcdoc; aname the
   attribute's name as read, in small letters, kept while that name may go on after a value (Attr_name), name_slot a
   value in it; cls inside the [...] of a regular expression; skip a \ at the end of a text, which escapes the next
   byte; anim whether the tag being read is an animation of SVG (animate, set, animatemotion, animatetransform), whose
   values, from, to and by are URLs; imp inside an @import of CSS (up to its ; or a brace); set the depth of the
   parentheses of an image-set() or image() of CSS (0 outside): there a string of CSS is a URL; general whether the
   attribute at the reader's place, in a tag, is known to be one that isn't plain (plain_tag said so): In_tag reads it
   with the general reader at once; vq the place of the value of that attribute when plain_tag found where it starts
   (its quote, or its first byte without quotes; 0 when it didn't), vkind the attribute's kind then. *)
type here = {
  mutable st : place; mutable elem : string; mutable akind : akind; mutable quote : char; mutable fresh : bool;
  mutable url : upart; mutable head : string; mutable sub : sub; mutable re : bool; mutable braces : int list;
  mutable esc : esc; mutable is_js : bool; mutable stype : string; mutable dyn : bool; mutable doc : here option;
  mutable aname : string; mutable name_slot : bool; mutable cls : bool; mutable skip : bool; mutable anim : bool;
  mutable imp : bool; mutable set : int; mutable general : bool; mutable vq : int; mutable vkind : akind }

(* A reader at the start of a document. *)
let start () =
  { st = Html; elem = ""; akind = A_none; quote = '\000'; fresh = false; url = U_none; head = ""; sub = S_none;
    re = true; braces = []; esc = E_none; is_js = true; stype = ""; dyn = false; doc = None; aname = "";
    name_slot = false; cls = false; skip = false; anim = false; imp = false; set = 0; general = false; vq = 0;
    vkind = A_none }

(* The reader back in a tag, as reset leaves it, but the tag's element and animation (elem, anim) kept, is_js given,
   st set (In_tag after a value, the text after a tag of plain attributes). A field that holds a pointer is written only
   when it isn't already empty: each such write goes through the runtime's write barrier (caml_modify). *)
let reset_tag c st is_js =
  c.st <- st; c.akind <- A_none; c.quote <- '\000'; c.fresh <- false; c.url <- U_none; c.sub <- S_none; c.re <- true;
  c.esc <- E_none; c.is_js <- is_js; c.dyn <- false; c.name_slot <- false; c.cls <- false; c.skip <- false;
  c.imp <- false; c.set <- 0; c.general <- false; c.vq <- 0;
  if String.length c.head <> 0 then c.head <- "";
  if String.length c.stype <> 0 then c.stype <- "";
  if String.length c.aname <> 0 then c.aname <- "";
  (match c.braces with [] -> () | _ -> c.braces <- []);
  match c.doc with None -> () | Some _ -> c.doc <- None

(* The reader back at the start of a document, in place. *)
let reset c =
  reset_tag c Html true;
  c.anim <- false;
  if String.length c.elem <> 0 then c.elem <- ""

(* A slot: the name of its value, the text it came from, its kind, the quotes it is inside (q, u, innermost first),
   and what its kind needs: part the part of a URL, pre and post the template's text around it in that URL or name,
   css a url() of CSS, pad_l and pad_r a space beside a JSON value, pending a \ of the template just before it (the
   value refused), empty an unquoted value's start. *)
type slot = {
  name : string; raw : string; kind : string; quotes : string list; part : string; pre : string; post : string;
  css : bool; pad_l : bool; pad_r : bool; pending : bool; empty : bool }

(* ---------- Bytes and texts, counted from 1 ---------- *)

let is_space c = c = ' ' || c = '\t' || c = '\n' || c = '\r' || c = '\012'   (* HTML's white space *)
let is_digit c = c >= '0' && c <= '9'
let is_alpha c = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
let is_ident c = is_digit c || is_alpha c || c = '$' || c = '_'   (* a byte of a JavaScript name *)
let digit d = if d <= '9' then Char.code d - 48 else if d <= 'F' then Char.code d - 55 else Char.code d - 87
let name_end c = is_space c || c = '/' || c = '>'   (* what ends a tag's name *)
let slice t first last = if last < first then "" else String.sub t (first - 1) (last - first + 1)

(* A class of bytes: a table of 256, 1 for a member, made when the plugin loads (a program that renders no template
   never loads it: about 30 tables, 8 KB). A loop over a table is what makes the reader fast: a test of each byte by a
   function given as a value is a call each byte, 5 times slower. Made at the first use instead, a table cost each search
   a chain of four loads and a test (12 % of a page's read). *)
let bytes_of members =
  let b = Bytes.make 256 '\000' in
  String.iter (fun c -> Bytes.unsafe_set b (Char.code c) '\001') members;
  Bytes.unsafe_to_string b

let[@inline] table (cls : string) = cls

let c_space = bytes_of " \t\n\r\012"   (* HTML's white space *)
let c_name_end = bytes_of " \t\n\r\012/>"   (* what ends a tag's name *)
let c_attr_end = bytes_of " \t\n\r\012/=>"   (* what ends an attribute's name *)
let c_space_slash = bytes_of " \t\n\r\012/"
let c_space_comma = bytes_of " \t\n\r\012,"
let c_value_end = bytes_of " \t\n\r\012>"   (* what ends a value without quotes *)
let c_quotes = bytes_of "\"'"
let c_digit = bytes_of "0123456789"
let c_hex = bytes_of "0123456789abcdefABCDEF"
let c_alnum = bytes_of "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"
let c_ident = bytes_of "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789$_"
let c_url_mark = bytes_of ":/?#"   (* what decides a URL's scheme *)
let c_query = bytes_of "?#"
let c_url_stop = bytes_of ":/?# \t\n\r\012,)\"'"   (* what ends the template's text after a URL's value *)
let c_js = bytes_of "\"`'/{}<-#"   (* what JavaScript's code holds that changes the place *)
let c_js_op = bytes_of ",<>=*%&|^?!~([:;{}"   (* after which a / starts a regular expression *)
let c_dq = bytes_of "\\\""   (* what matters in a string between double quotes *)
let c_sq = bytes_of "\\'"
let c_js_re = bytes_of "\\/[]"
let c_js_tmpl = bytes_of "`\\$"
let c_js_line = bytes_of "\n\r\xe2"
let c_css = bytes_of "(\"'/)@;{}"
let c_css_url = bytes_of "\\ \t\n\r\012)"
let c_css_line = bytes_of "\n\r\012"
let c_raw = bytes_of "<-"

(* The first place in [from, upto] whose byte is in the class (scan) or out of it (skip), or 0. *)
let scan cls t from upto =
  let tb = table cls and upto = min upto (String.length t) in
  let k = ref (max from 1) in
  while !k <= upto && String.unsafe_get tb (Char.code (String.unsafe_get t (!k - 1))) = '\000' do incr k done;
  if !k > upto then 0 else !k

let skip cls t from upto =
  let tb = table cls and upto = min upto (String.length t) in
  let k = ref (max from 1) in
  while !k <= upto && String.unsafe_get tb (Char.code (String.unsafe_get t (!k - 1))) <> '\000' do incr k done;
  if !k > upto then 0 else !k

(* Is the byte c in the class? *)
let[@inline] inside cls c = String.unsafe_get (table cls) (Char.code c) <> '\000'

external get64u : string -> int -> int64 = "%caml_string_get64u"

let lows = 0x7F7F7F7F7F7F7F7FL

(* The first place in [from, upto] of the byte b in t, or 0: the C library's memchr (search.c), called without the
   runtime (it makes nothing, nor raises), its numbers untagged. It reads nothing past upto. *)
external find_byte : string -> (int[@untagged]) -> (int[@untagged]) -> (int[@untagged]) -> (int[@untagged])
  = "cesia_find_byte_byte" "cesia_find_byte"
  [@@noalloc]

let find_char b t from upto =
  let upto = min upto (String.length t) in
  if from < 1 || from > upto then 0 else find_byte t (Char.code b) from upto

(* The first place in [from, upto] where b twice starts, or 0: {{ and }}. *)
let rec find_pair b t from upto =
  match find_char b t from upto with
  | 0 -> 0
  | z -> if z + 1 > upto then 0 else if String.unsafe_get t z = b then z else find_pair b t (z + 1) upto

(* Does pat[j..m-1] stand at t[z + j..] (counted from 0)? fold: ASCII letters in any case (pat in small letters). The
   caller makes sure that t holds those bytes. No closure is made: a search is a few loops. *)
let rec same fold t z pat j m =
  j = m
  || (let b = String.unsafe_get t (z + j) in
      (if fold then Char.lowercase_ascii b else b) = String.unsafe_get pat j && same fold t z pat (j + 1) m)

(* The first place in [from, upto] where pat starts and ends, or 0, pat a short text. *)
let rec seek fold pat t m k last =
  if k > last then 0 else if same fold t (k - 1) pat 0 m then k else seek fold pat t m (k + 1) last

let find_sub pat t from upto =
  seek false pat t (String.length pat) (max from 1) (min upto (String.length t) - String.length pat + 1)

let find_fold pat t from upto =
  seek true pat t (String.length pat) (max from 1) (min upto (String.length t) - String.length pat + 1)

(* Is s[a..b] pat, pat in small letters, the letters of s in any case? Nothing is copied. *)
let is_low s a b pat = b - a + 1 = String.length pat && same true s (a - 1) pat 0 (String.length pat)

(* t[first..last] in small letters, one copy. *)
let lower_slice t first last =
  if last < first then ""
  else begin
    let b = Bytes.create (last - first + 1) in
    for k = 0 to last - first do Bytes.unsafe_set b k (Char.lowercase_ascii (String.unsafe_get t (first - 1 + k))) done;
    Bytes.unsafe_to_string b
  end

let utf8 code =
  let b = Buffer.create 4 in
  Buffer.add_utf_8_uchar b (Uchar.of_int code);
  Buffer.contents b

(* A code point a reference names: U+FFFD for 0, a surrogate or past U+10FFFF. *)
let point code = utf8 (if code = 0 || code > 0x10FFFF || (code >= 0xD800 && code <= 0xDFFF) then 0xFFFD else code)

(* ---------- Character references of HTML and escapes of CSS, decoded in the template's own text ---------- *)

(* The named references that stand for a byte of ASCII: those that can change how a value's place is read. *)
let named = function
  | "Tab" -> Some "\t" | "NewLine" -> Some "\n" | "excl" -> Some "!" | "quot" | "QUOT" -> Some "\"" | "num" -> Some "#"
  | "dollar" -> Some "$" | "percnt" -> Some "%" | "amp" | "AMP" -> Some "&" | "apos" -> Some "'" | "lpar" -> Some "("
  | "rpar" -> Some ")" | "ast" | "midast" -> Some "*" | "plus" -> Some "+" | "comma" -> Some "," | "period" -> Some "."
  | "sol" -> Some "/" | "colon" -> Some ":" | "semi" -> Some ";" | "lt" | "LT" -> Some "<" | "equals" -> Some "="
  | "gt" | "GT" -> Some ">" | "quest" -> Some "?" | "commat" -> Some "@" | "lsqb" | "lbrack" -> Some "["
  | "bsol" -> Some "\\" | "rsqb" | "rbrack" -> Some "]" | "Hat" -> Some "^" | "lowbar" | "UnderBar" -> Some "_"
  | "grave" | "DiacriticalGrave" -> Some "`" | "lcub" | "lbrace" -> Some "{"
  | "verbar" | "vert" | "VerticalLine" -> Some "|"
  | "rcub" | "rbrace" -> Some "}" | "nbsp" | "NonBreakingSpace" -> Some "\xc2\xa0"
  | _ -> None

(* Those that a browser reads without their ;. *)
let legacy = function
  | "amp" | "AMP" -> Some "&" | "lt" | "LT" -> Some "<" | "gt" | "GT" -> Some ">" | "quot" | "QUOT" -> Some "\""
  | _ -> None

(* The character reference at at, in t of n bytes: its text and the place after it. *)
let reference t at n =
  if at + 1 <= n && t.[at] = '#' then begin
    let hex = at + 2 <= n && (t.[at + 1] = 'x' || t.[at + 1] = 'X') in
    let from = if hex then at + 3 else at + 2 in
    let stop = skip (if hex then c_hex else c_digit) t from n in
    let upto = if stop = 0 then n else stop - 1 in
    if upto < from then "&", at + 1
    else begin
      let code = ref 0 in
      for k = from to min upto (from + 7) do code := (!code * if hex then 16 else 10) + digit t.[k - 1] done;
      let next = if upto + 1 <= n && t.[upto] = ';' then upto + 2 else upto + 1 in
      (if upto > from + 7 then point 0 else point !code), next
    end
  end
  else begin
    let stop = skip c_alnum t (at + 1) n in
    let upto = if stop = 0 then n else stop - 1 in
    let name = slice t (at + 1) upto in
    match if upto + 1 <= n && t.[upto] = ';' then named name else None with
    | Some r -> r, upto + 2
    | None ->
      match legacy name with
      | Some r when not (upto + 1 <= n && t.[upto] = '=') -> r, upto + 1
      | _ -> "&", at + 1
  end

(* t with its character references decoded as a browser decodes an attribute's value: &#NN; and &#xHH; (their ;
   optional), the named ones of ASCII, and &amp;, &lt;, &gt;, &quot; without ; when no letter, digit nor = follows;
   any other & as it is. *)
let decode_html t =
  match find_char '&' t 1 (String.length t) with
  | 0 -> t
  | z ->
    let n = String.length t in
    let b = Buffer.create n in
    let rec go from at =
      if at = 0 then (if from <= n then Buffer.add_substring b t (from - 1) (n - from + 1))
      else begin
        Buffer.add_substring b t (from - 1) (at - from);
        let r, next = reference t at n in
        Buffer.add_string b r;
        go next (find_char '&' t next n)
      end
    in
    go 1 z;
    Buffer.contents b

(* t with CSS's escapes decoded: \ and one to six hexadecimal digits, then one space it ends with, the character of
   that number; \ and any other byte, that byte. *)
let decode_css t =
  match find_char '\\' t 1 (String.length t) with
  | 0 -> t
  | z ->
    let n = String.length t in
    let b = Buffer.create n in
    let rec go from at =
      if at = 0 then (if from <= n then Buffer.add_substring b t (from - 1) (n - from + 1))
      else begin
        Buffer.add_substring b t (from - 1) (at - from);
        if at = n then go (n + 1) 0
        else begin
          let stop = skip c_hex t (at + 1) n in
          let upto = min (if stop = 0 then n else stop - 1) (at + 6) in
          let from =
            if upto >= at + 1 then begin
              let code = ref 0 in
              for k = at + 1 to upto do code := (!code * 16) + digit t.[k - 1] done;
              Buffer.add_string b (point !code);
              if upto + 1 <= n && is_space t.[upto] then upto + 2 else upto + 1
            end
            else (Buffer.add_char b t.[at]; at + 2)
          in
          go from (find_char '\\' t from n)
        end
      end
    in
    go 1 z;
    Buffer.contents b

(* ---------- The kinds of attributes, as Go's attr.go ---------- *)

(* The attributes whose value is a URL, and those that change how a page is read or sent, which no value may name. *)
let is_url_attr = function
  | "action" | "archive" | "background" | "cite" | "classid" | "codebase" | "data" | "formaction" | "href" | "icon"
  | "longdesc" | "manifest" | "poster" | "profile" | "src" | "usemap" | "xmlns" -> true
  | _ -> false

let is_unsafe_attr = function
  | "accept-charset" | "async" | "challenge" | "charset" | "content" | "crossorigin" | "defer" | "enctype" | "form"
  | "formenctype" | "formmethod" | "formnovalidate" | "http-equiv" | "keytype" | "language" | "method" | "novalidate"
  | "pattern" | "rel" | "sandbox" | "type" | "value" -> true
  | _ -> false

(* The kind of an attribute by its name in lower case: "url", "js" (onclick and every on...), "css" (style), "srcset",
   "srcdoc", "unsafe", or "" for plain text. data- is read without its prefix, and a name with a prefix (xlink:href)
   by what follows it; a name that holds src, uri or url is a URL's, as Go reads them. *)
let rec has_url_word n k = (* holds src, uri or url from k *)
  k + 2 < String.length n
  && ((match n.[k], n.[k + 1], n.[k + 2] with 's', 'r', 'c' | 'u', 'r', ('i' | 'l') -> true | _ -> false)
      || has_url_word n (k + 1))

let bare_kind n =
  if is_url_attr n then "url"
  else match n with
    | "style" -> "css"
    | "srcset" | "imagesrcset" -> "srcset"
    | "srcdoc" -> "srcdoc"
    | _ ->
      if is_unsafe_attr n then "unsafe"
      else if String.starts_with ~prefix:"on" n then "js"
      else if has_url_word n 0 then "url"
      else ""

let attr_kind name =
  let len = String.length name in
  if String.starts_with ~prefix:"data-" name then bare_kind (slice name 6 len)
  else match String.index_opt name ':' with
    | Some z -> if z = 5 && String.starts_with ~prefix:"xmlns" name then "url" else bare_kind (slice name (z + 2) len)
    | None -> bare_kind name

(* The same kinds read where the name is, its letters in any case, nothing copied. *)

let[@inline] low s k = Char.lowercase_ascii (String.unsafe_get s (k - 1))   (* the byte at k, in small letters *)

(* Does s[a..b] hold src, uri or url (has_url_word), in any case? *)
let rec url_word_at s a b =
  a + 2 <= b
  && ((match low s a with
       | 's' -> low s (a + 1) = 'r' && low s (a + 2) = 'c'
       | 'u' -> low s (a + 1) = 'r' && (match low s (a + 2) with 'i' | 'l' -> true | _ -> false)
       | _ -> false)
      || url_word_at s (a + 1) b)

(* bare_kind of s[a..b], an unsafe attribute's kind as plain text's (A_none): no name of is_unsafe_attr starts with on
   nor holds src, uri or url, so that the rules after it give each A_none. *)
let bare_kind_at s a b =
  let url_name =
    match b - a + 1 with
    | 3 -> is_low s a b "src"
    | 4 ->
      (match low s a with
       | 'c' -> is_low s a b "cite" | 'd' -> is_low s a b "data" | 'h' -> is_low s a b "href" | 'i' -> is_low s a b "icon"
       | _ -> false)
    | 5 -> is_low s a b "xmlns"
    | 6 ->
      (match low s a with
       | 'a' -> is_low s a b "action" | 'p' -> is_low s a b "poster" | 'u' -> is_low s a b "usemap" | _ -> false)
    | 7 ->
      (match low s a with
       | 'a' -> is_low s a b "archive" | 'c' -> is_low s a b "classid" | 'p' -> is_low s a b "profile" | _ -> false)
    | 8 ->
      (match low s a with
       | 'c' -> is_low s a b "codebase" | 'l' -> is_low s a b "longdesc" | 'm' -> is_low s a b "manifest" | _ -> false)
    | 10 -> (match low s a with 'b' -> is_low s a b "background" | 'f' -> is_low s a b "formaction" | _ -> false)
    | _ -> false
  in
  if url_name then A_url
  else if is_low s a b "style" then A_css
  else if is_low s a b "srcset" || is_low s a b "imagesrcset" then A_srcset
  else if is_low s a b "srcdoc" then A_srcdoc
  else if b - a >= 1 && low s a = 'o' && low s (a + 1) = 'n' then A_js
  else if url_word_at s a b then A_url
  else A_none

(* The first : of s[a..b], or 0: a name is short, read byte by byte (find_char would search past b). *)
let rec colon s a b = if a > b then 0 else if String.unsafe_get s (a - 1) = ':' then a else colon s (a + 1) b

(* attr_kind of s[a..b]. *)
let attr_kind_at s a b =
  if b - a + 1 >= 5 && same true s (a - 1) "data-" 0 5 then bare_kind_at s (a + 5) b
  else match colon s a b with
    | 0 -> bare_kind_at s a b
    | z -> if z - a = 5 && same true s (a - 1) "xmlns" 0 5 then A_url else bare_kind_at s (z + 1) b

(* attr_kind_at s a (a + len - 1), a name of 1 to 8 bytes read as one word: its bytes in small letters (each of A..Z
   gets 0x20: the high bit of a byte whose low 7 bits are at least 0x41 and at most 0x5A, its own high bit clear), the
   first in the lowest byte. A colon or an r among its bytes is found a word at a time: x, the word xor that byte in
   each byte, has a zero byte where the word holds it, and lnot (((x land 0x7F..) + 0x7F..) lor x lor 0x7F..) has the
   high bit of exactly those bytes (Hacker's Delight, 6-1); src, uri and url are looked for only where there is an r.
   bare_kind_at's names are known by their length and their word, in its order: the URLs', style, srcset, srcdoc, then
   on..., then a word of a URL. A name with a colon, one that starts as data-, a longer one and a big-endian machine
   are read by attr_kind_at. Near the end of the text, where no word of 8 bytes is left to read, the word is made of
   its bytes (7 at most there). *)
let word_kind s a len =
  if len > 8 || Sys.big_endian then attr_kind_at s a (a + len - 1)
  else begin
    let raw =
      if a + 7 <= String.length s then begin
        let r = get64u s (a - 1) in
        if len = 8 then r else Int64.logand r (Int64.pred (Int64.shift_left 1L (8 * len)))
      end
      else begin
        let r = ref 0 in
        for k = len - 1 downto 0 do r := (!r lsl 8) lor Char.code (String.unsafe_get s (a - 1 + k)) done;
        Int64.of_int !r
      end
    in
    let h = Int64.logand raw lows in
    let upper =
      Int64.logand
        (Int64.logand (Int64.add h 0x3F3F3F3F3F3F3F3FL) (Int64.lognot (Int64.add h 0x2525252525252525L)))
        (Int64.logand (Int64.lognot raw) 0x8080808080808080L)
    in
    let w = Int64.logor raw (Int64.shift_right_logical upper 2) in
    let x = Int64.logxor w 0x3A3A3A3A3A3A3A3AL in   (* : *)
    let colon = Int64.lognot (Int64.logor (Int64.logor (Int64.add (Int64.logand x lows) lows) x) lows) in
    if not (Int64.equal colon 0L) || (len >= 5 && Int64.equal (Int64.logand w 0xFFFFFFFFFFL) 0x2d61746164L) then
      attr_kind_at s a (a + len - 1)   (* a prefix, or data- *)
    else begin
      let named =
        match len with
        | 3 -> if Int64.equal w 0x637273L then A_url else A_none   (* src *)
        | 4 ->
          if Int64.equal w 0x65746963L || Int64.equal w 0x61746164L || Int64.equal w 0x66657268L
             || Int64.equal w 0x6e6f6369L then A_url   (* cite data href icon *)
          else A_none
        | 5 ->
          if Int64.equal w 0x736e6c6d78L then A_url   (* xmlns *)
          else if Int64.equal w 0x656c797473L then A_css   (* style *)
          else A_none
        | 6 ->
          if Int64.equal w 0x6e6f69746361L || Int64.equal w 0x726574736f70L || Int64.equal w 0x70616d657375L then A_url
            (* action poster usemap *)
          else if Int64.equal w 0x746573637273L then A_srcset
          else if Int64.equal w 0x636f64637273L then A_srcdoc
          else A_none
        | 7 ->
          if Int64.equal w 0x65766968637261L || Int64.equal w 0x64697373616c63L || Int64.equal w 0x656c69666f7270L then
            A_url   (* archive classid profile *)
          else A_none
        | 8 ->
          if Int64.equal w 0x6573616265646f63L || Int64.equal w 0x63736564676e6f6cL
             || Int64.equal w 0x74736566696e616dL then A_url   (* codebase longdesc manifest *)
          else A_none
        | _ -> A_none
      in
      if named <> A_none then named
      else if Int64.equal (Int64.logand w 0xFFFFL) 0x6e6fL then A_js   (* on... *)
      else begin
        let x = Int64.logxor w 0x7272727272727272L in   (* r *)
        let r = Int64.lognot (Int64.logor (Int64.logor (Int64.add (Int64.logand x lows) lows) x) lows) in
        let url_word = ref false in
        if not (Int64.equal r 0L) then
          for k = 0 to len - 3 do
            let y = Int64.to_int (Int64.shift_right_logical w (8 * k)) land 0xFFFFFF in
            if y = 0x637273 || y = 0x697275 || y = 0x6c7275 then url_word := true   (* src uri url *)
          done;
        if !url_word then A_url else A_none
      end
    end
  end

(* The kind of the attribute s[a..b] of an element (elem, in small letters, "" for any but script and meta): a script's
   type and a meta's content have their own; the values of an animation of SVG (anim: animate, set, animatemotion,
   animatetransform; their values, from, to and by) are URLs, as one can set an href to javascript:. *)
let kind_at s a b elem anim =
  match elem with
  | "script" when is_low s a b "type" -> A_scripttype
  | "meta" when is_low s a b "content" -> A_metacontent
  | _ ->
    if anim && (is_low s a b "values" || is_low s a b "from" || is_low s a b "to" || is_low s a b "by") then A_url
    else word_kind s a (b - a + 1)

(* The element of the tag s[a..b] whose text isn't HTML (script, style, textarea, title, xmp, iframe, noembed,
   noframes, plaintext), or meta, in small letters; "" for any other. *)
let elem_at s a b =
  match b - a + 1 with
  | 3 -> if is_low s a b "xmp" then "xmp" else ""
  | 4 -> if is_low s a b "meta" then "meta" else ""
  | 5 -> if is_low s a b "style" then "style" else if is_low s a b "title" then "title" else ""
  | 6 -> if is_low s a b "script" then "script" else if is_low s a b "iframe" then "iframe" else ""
  | 7 -> if is_low s a b "noembed" then "noembed" else ""
  | 8 -> if is_low s a b "textarea" then "textarea" else if is_low s a b "noframes" then "noframes" else ""
  | 9 -> if is_low s a b "plaintext" then "plaintext" else ""
  | _ -> ""

(* Is the tag s[a..b] an animation of SVG? *)
let anim_at s a b =
  match b - a + 1 with
  | 3 -> is_low s a b "set"
  | 7 -> is_low s a b "animate"
  | 13 -> is_low s a b "animatemotion"
  | 16 -> is_low s a b "animatetransform"
  | _ -> false

(* The JavaScript types of a script element: any other is a template or data a script reads, whose text is HTML. *)
let is_js_type t =
  let first = match String.index_opt t ';' with Some z -> String.sub t 0 z | None -> t in
  match String.trim (String.lowercase_ascii first) with
  | "" | "application/ecmascript" | "application/javascript" | "application/json" | "application/ld+json"
  | "application/x-ecmascript" | "application/x-javascript" | "module" | "text/ecmascript" | "text/javascript"
  | "text/javascript1.0" | "text/javascript1.1" | "text/javascript1.2" | "text/javascript1.3" | "text/javascript1.4"
  | "text/javascript1.5" | "text/jscript" | "text/livescript" | "text/x-ecmascript" | "text/x-javascript" -> true
  | _ -> false

(* ---------- One step of the reader in a text that isn't HTML: from i to n of t, the place of the next step ---------- *)

(* The part of a URL after its text t[i..n]: while its scheme is open (start, open), its text kept in head until a :,
   /, ? or # decides it; then the path, or the query and fragment after a ? or a #. *)
let url_range c t i n =
  match c.url with
  | U_start | U_open ->
    let at = scan c_url_mark t i n in
    if at = 0 then c.head <- c.head ^ slice t i n
    else begin
      c.head <- "";
      c.url <- (if t.[at - 1] = '?' || t.[at - 1] = '#' || scan c_query t i n > 0 then U_query else U_path)
    end
  | U_path -> if scan c_query t i n > 0 then c.url <- U_query
  | U_none | U_query -> ()

(* The same, after the text seg. *)
let url_part c seg = url_range c seg 1 (String.length seg)

(* One step in a srcset: between candidates (spaces, commas), in a candidate's URL (its scheme open, then its path), in
   its descriptors (up to a comma). *)
let srcset_step c t i n =
  match c.sub with
  | S_between ->
    let at = skip c_space_comma t i n in
    if at = 0 then n + 1 else (c.sub <- S_url; c.url <- U_start; c.head <- ""; at)
  | S_url ->
    let at = scan c_space t i n in
    let upto = if at = 0 then n else at - 1 in
    url_range c t i upto;
    if upto < n then c.sub <- S_desc;
    upto + 1
  | S_none | S_desc ->
    let at = find_char ',' t i n in
    if at = 0 then n + 1 else (c.sub <- S_between; at + 1)

(* One step in the content of a meta element: a url= (in any case) starts the address that a refresh opens. *)
let meta_step c t i n =
  let rec go at =
    if at = 0 then n + 1
    else
      let j = skip c_space t (at + 3) n in
      if j > 0 && t.[j - 1] = '=' then (c.st <- Meta_url; c.url <- U_start; c.head <- ""; j + 1)
      else go (find_fold "url" t (at + 3) n)
  in
  go (find_fold "url" t i n)

let is_re_word = function
  | "break" | "case" | "continue" | "delete" | "do" | "else" | "finally" | "in" | "instanceof" | "return" | "throw"
  | "try" | "typeof" | "void" | "yield" -> true
  | _ -> false

(* What a / means after the code t[lo..hi] (Go's nextJSCtx): a regular expression after an operator, a bracket that
   opens or a word of Go's regexpPrecederKeywords, a division after a value; before when that code is only space. *)
let js_ctx t lo hi before =
  let js_space c = is_space c || c = '\011' in
  let rec back k = if k >= lo && js_space t.[k - 1] then back (k - 1) else k in
  let last = back hi in
  if last < lo then before
  else begin
    let b = t.[last - 1] in
    if b = '+' || b = '-' then begin
      let rec run k = if k > lo && t.[k - 2] = b then run (k - 1) else k in
      (last - run last + 1) land 1 = 1
    end
    else if b = '.' then not (last > lo && is_digit t.[last - 2])
    else if inside c_js_op b then true
    else begin
      let rec word k = if k >= lo && is_ident t.[k - 1] then word (k - 1) else k in
      let k = word last in
      if last - k <= 10 && is_re_word (String.sub t k (last - k)) then begin
        let rec trail j = if j >= lo && is_space t.[j - 1] then trail (j - 1) else j in
        let j = trail k in
        not (j >= lo && t.[j - 1] = '.')
      end
      else false
    end
  end

(* One step of JavaScript's code, as Go's tJS: up to a byte that starts a string, a template literal, a comment, a
   regular expression or a division, a brace of ${...}, or an HTML-like comment; what a / means after the code before
   it. *)
let js_step c t i n =
  let at = scan c_js t i n in
  if at = 0 then (c.re <- js_ctx t i n c.re; n + 1)
  else begin
    let before = c.re in
    c.re <- js_ctx t i (at - 1) before;
    match t.[at - 1] with
    | ('"' | '\'' | '`') as q ->
      c.st <- (if q = '"' then Js_dq else if q = '\'' then Js_sq else Js_tmpl);
      c.re <- true;
      c.skip <- false;
      at + 1
    | '/' ->
      let next = if at + 1 <= n then t.[at] else '\000' in
      if next = '/' then (c.st <- Js_line; at + 2)
      else if next = '*' then (c.st <- Js_block; at + 2)
      else if c.re then (c.st <- Js_re; c.cls <- false; c.skip <- false; at + 1)
      else (c.re <- true; at + 1)
    | '<' ->
      if at + 3 <= n && t.[at] = '!' && t.[at + 1] = '-' && t.[at + 2] = '-' then (c.st <- Js_line; at + 4)
      else (c.re <- true; at + 1)
    | '-' ->
      if at + 2 <= n && t.[at] = '-' && t.[at + 1] = '>' then (c.st <- Js_line; at + 3)
      else (c.re <- js_ctx t i at before; at + 1)
    | '#' ->
      if at + 1 <= n && t.[at] = '!' then (c.st <- Js_line; at + 2)
      else begin
        let stop = skip c_ident t (at + 1) n in
        c.re <- false;
        if stop = 0 then n + 1 else stop
      end
    | '{' ->
      c.braces <- (match c.braces with d :: up -> (d + 1) :: up | [] -> []);
      c.re <- true;
      at + 1
    | _ ->
      match c.braces with
      | 0 :: up -> c.braces <- up; c.st <- Js_tmpl; at + 1
      | d :: up -> c.braces <- (d - 1) :: up; c.re <- true; at + 1
      | [] -> c.re <- true; at + 1
  end

(* One step in a string of JavaScript ("..." or '...') or a regular expression (/.../): up to its end, a \ skipping the
   byte after it, a regular expression's [...] keeping its / inside. *)
let js_delimited c t i n =
  let special = match c.st with Js_dq -> c_dq | Js_sq -> c_sq | _ -> c_js_re in
  let rec go k =
    if k > n then n + 1
    else
      let at = scan special t k n in
      if at = 0 then n + 1
      else match t.[at - 1] with
        | '\\' -> if at = n then (c.skip <- true; n + 1) else go (at + 2)
        | '[' -> c.cls <- true; go (at + 1)
        | ']' -> c.cls <- false; go (at + 1)
        | '/' when c.cls -> go (at + 1)
        | _ -> c.st <- Js; c.re <- false; c.cls <- false; at + 1
  in
  if c.skip then (c.skip <- false; go (i + 1)) else go i

(* One step in a template literal (`...`): its end, a \ skipping a byte, or ${ that opens code. *)
let js_template c t i n =
  let from = if c.skip then (c.skip <- false; i + 1) else i in
  let rec go k =
    if k > n then n + 1
    else
      let at = scan c_js_tmpl t k n in
      if at = 0 then n + 1
      else match t.[at - 1] with
        | '\\' -> if at = n then (c.skip <- true; n + 1) else go (at + 2)
        | '$' ->
          if at + 1 <= n && t.[at] = '{' then (c.braces <- 0 :: c.braces; c.st <- Js; c.re <- true; at + 2)
          else go (at + 1)
        | _ -> c.st <- Js; c.re <- false; at + 1
  in
  go from

let is_css_name c = (c >= 'a' && c <= 'z') || is_digit c || c = '-' || c = '_' || c >= '\128'   (* in small letters *)

(* The name of the function of CSS whose ( comes after the text before: its last name, CSS's escapes decoded (u\72l(
   is a url( to a browser), in small letters, the spaces before the ( skipped as Go's endsWithCSSKeyword does; "" when
   before ends with no name. *)
let css_function before =
  let head = String.lowercase_ascii (decode_css (String.trim before)) in
  let n = String.length head in
  let rec back k = if k >= 1 && is_css_name head.[k - 1] then back (k - 1) else k in
  let k = back n in
  String.sub head k (n - k)

(* The function of CSS whose ( comes after t[lo..hi], as css_function names it: 1 for url and src, 2 for image-set,
   -webkit-image-set and image, 0 for any other. Read in place when that text holds no escape. *)
let css_fn t lo hi =
  if find_char '\\' t lo hi > 0 then
    match css_function (slice t lo hi) with
    | "url" | "src" -> 1
    | "image-set" | "-webkit-image-set" | "image" -> 2
    | _ -> 0
  else begin
    let last = ref hi in
    while !last >= lo && is_space (String.unsafe_get t (!last - 1)) do decr last done;
    let last = !last in
    let k = ref last in
    while !k >= lo && is_css_name (Char.lowercase_ascii (String.unsafe_get t (!k - 1))) do decr k done;
    let a = !k + 1 in
    if is_low t a last "url" || is_low t a last "src" then 1
    else if is_low t a last "image" || is_low t a last "image-set" || is_low t a last "-webkit-image-set" then 2
    else 0
  end

(* Does the name of an at-rule, t[a..b], its escapes decoded, start with import (in any case)? *)
let css_import t a b =
  if find_char '\\' t a b > 0 then
    String.starts_with ~prefix:"import" (String.lowercase_ascii (decode_css (slice t a b)))
  else a + 5 <= b && same true t (a - 1) "import" 0 6

(* One step of CSS outside a string, as Go's tCSS: a url( or src( starts a URL, a quote a string, /* or // a comment.
   A string is a URL in an @import and in an image-set() or image(): its scheme is checked there, as in a url();
   elsewhere (content, font-family...) it is text. *)
let css_step c t i n =
  let rec go k =
    if k > n then n + 1
    else
      let at = scan c_css t k n in
      if at = 0 then n + 1
      else match t.[at - 1] with
        | '(' ->
          let fn = css_fn t (max k (at - 64)) (at - 1) in
          if fn = 1 then begin
            let j = skip c_space t (at + 1) n in
            let q = if j > 0 then t.[j - 1] else '\000' in
            c.st <- (if q = '"' then Css_dq_url else if q = '\'' then Css_sq_url else Css_url);
            c.url <- U_start;
            c.head <- "";
            if q = '"' || q = '\'' then j + 1 else at + 1
          end
          else begin
            if c.set > 0 || fn = 2 then c.set <- c.set + 1;
            go (at + 1)
          end
        | ')' ->
          if c.set > 0 then c.set <- c.set - 1;
          go (at + 1)
        | '@' ->
          (* an at-rule: its name read as a browser does, escapes decoded (@\69mport is an @import) *)
          if css_import t (at + 1) (min (at + 48) n) then c.imp <- true;
          go (at + 1)
        | ';' | '{' | '}' -> c.imp <- false; c.set <- 0; go (at + 1)
        | '/' ->
          let next = if at + 1 <= n then t.[at] else '\000' in
          if next = '*' then (c.st <- Css_block; at + 2)
          else if next = '/' then (c.st <- Css_line; at + 2)
          else go (at + 1)
        | q ->
          c.st <- (if q = '"' then Css_dq else Css_sq);
          c.url <- (if c.imp || c.set > 0 then U_start else U_none);
          c.head <- "";
          at + 1
  in
  go i

(* One step in a string of CSS or a url(...): up to its end, a \ skipping a byte; in a URL, its parts read from its
   text, CSS's escapes decoded. *)
let css_string c t i n =
  let ends = match c.st with Css_dq | Css_dq_url -> c_dq | Css_sq | Css_sq_url -> c_sq | _ -> c_css_url in
  let is_url = (match c.st with Css_dq_url | Css_sq_url | Css_url -> true | _ -> false) || c.url <> U_none in
  let read last =
    if is_url then
      if find_char '\\' t i last > 0 then url_part c (decode_css (slice t i last)) else url_range c t i last
  in
  let from = if c.skip then (c.skip <- false; i + 1) else i in
  let rec go k =
    if k > n then (read n; n + 1)
    else
      let at = scan ends t k n in
      if at = 0 then (read n; n + 1)
      else if t.[at - 1] = '\\' then (if at = n then (c.skip <- true; read (n - 1); n + 1) else go (at + 2))
      else (read (at - 1); c.st <- Css; at + 1)
  in
  go from

(* ---------- The reader of HTML, as a browser reads it ---------- *)

let tag_ends s at n = at <= n && name_end s.[at - 1]   (* does a tag's name end at this byte? *)

(* The place at the start of an attribute's value, its quote given (a space for none). *)
let value_start c quote =
  let a = c.akind in
  c.quote <- quote;
  c.fresh <- quote = ' ';
  c.st <- (match a with A_url -> Url | A_js -> Js | A_css -> Css | A_srcset -> Srcset | A_metacontent -> Meta | _ -> Attr);
  c.url <- U_start;
  c.head <- "";
  c.sub <- S_between;
  c.re <- true;
  c.braces <- [];
  c.skip <- false;
  c.imp <- false;
  c.set <- 0;
  (match a with A_srcdoc -> c.doc <- Some (start ()) | A_scripttype -> c.stype <- "" | _ -> ())

(* Where the end tag of a script or style is, from i: its place (0 when the text holds none), the escape of the
   script's text there kept in c.esc (HTML's script data states: <!-- escapes, <script> inside it escapes twice, -->
   ends both). *)
let raw_end c s i n element =
  let script = match element with "script" -> true | _ -> false in
  let le = String.length element in
  let rec go x k =
    if k > n then (c.esc <- x; 0)
    else
      let at = scan c_raw s k n in
      if at = 0 then (c.esc <- x; 0)
      else if String.unsafe_get s (at - 1) = '-' then
        go (if script && x <> E_none && at + 2 <= n && s.[at] = '-' && s.[at + 1] = '>' then E_none else x) (at + 1)
      else if script && x = E_none && at + 3 <= n && s.[at] = '!' && s.[at + 1] = '-' && s.[at + 2] = '-' then
        go E_esc (at + 4)
      else if script && x = E_esc && at + 6 <= n && same true s at "script" 0 6 && tag_ends s (at + 7) n then
        go E_dbl (at + 7)
      else if at + 1 + le <= n && s.[at] = '/' && same true s (at + 1) element 0 le && tag_ends s (at + 2 + le) n then
        if x = E_dbl then go E_esc (at + 8) else (c.esc <- E_none; at)
      else go x (at + 1)
  in
  go c.esc i

(* The text of a textarea, a title (and xmp, iframe, noembed, noframes, plaintext) from i, up to its end tag. *)
let in_rcdata c s i n =
  let e = c.elem in
  match e with
  | "plaintext" -> n + 1
  | _ ->
    let le = String.length e in
    let rec go k =
      if k > n then n + 1
      else
        let at = find_char '<' s k n in
        if at = 0 || at >= n then n + 1
        else if String.unsafe_get s at <> '/' then go (at + 1)
        else if at + 1 + le <= n && same true s (at + 1) e 0 le && tag_ends s (at + 2 + le) n then (reset c; at)
        else go (at + 2)
    in
    go i

(* A tag whose attributes are all plain text leaves the reader where it was before it, in HTML's text: it is read by
   plain_tag without the steps of the general reader (In_tag, After_name, Before_value, a value), byte for byte as
   they read it, its names classified where they are. A tag of a script, a style, a title... or a meta is not read
   there, as what follows it isn't HTML's text, nor are a script's type and a meta's content plain. *)

let[@inline] sp c = match c with ' ' | '\t' | '\n' | '\r' | '\012' -> true | _ -> false   (* is_space, a test *)

(* The first place in [from, n] of a byte that ends a tag's name (c_name_end), or 0: a loop on its table, in place. *)
let[@inline] name_stop s from n =
  let tb = table c_name_end in
  let k = ref from in
  while !k <= n && String.unsafe_get tb (Char.code (String.unsafe_get s (!k - 1))) = '\000' do incr k done;
  if !k > n then 0 else !k

(* The bytes of an attribute's name, a table: 'A' for a byte that ends it (white space, /, = or >), any other in small
   letters (an A becomes an a: 'A' stands for no byte of a name). Made when the plugin loads, as the classes above. *)
let name_low =
  String.init 256 (fun k ->
      let b = Char.chr k in
      if sp b || b = '/' || b = '=' || b = '>' then 'A' else Char.lowercase_ascii b)

let[@inline] name_table () = name_low

(* A byte in small letters, as a code. *)
let[@inline] low_code c = if c >= 65 && c <= 90 then c + 32 else c

(* The attributes of a tag from i, anim whether it is an animation of SVG: the place after its > when they are all plain
   text and the tag ends in the text, else minus the place where the first that isn't, or doesn't end in the text,
   starts (or minus the place where the last plain one ends); the general reader goes on from there (one read of each
   attribute, however many). One loop, an attribute a round; a name's end found on its table, then its kind by
   word_kind. When the attribute it stops at has a value (=, then a quote or a byte), its place and the
   attribute's kind are kept in c (vq, vkind): open_value puts the reader there, with no second read of the name (a
   slot in a value: the text ends inside it). *)
let plain_tag c s i n anim =
  let n = min n (String.length s) in
  let gap = table c_space_slash in
  let pos = ref i and res = ref 0 in
  while !res = 0 do
    let i = !pos in
    let at = ref (max i 1) in
    while !at <= n && String.unsafe_get gap (Char.code (String.unsafe_get s (!at - 1))) <> '\000' do incr at done;
    let at = !at in
    if at > n then res := - i
    else if String.unsafe_get s (at - 1) = '>' then res := at + 1
    else begin
      (* the name: its first byte (an = there belongs to it), then up to a byte that ends it *)
      let low = name_table () in
      let stop = ref (at + 1) in
      while !stop <= n && String.unsafe_get low (Char.code (String.unsafe_get s (!stop - 1))) <> 'A' do incr stop done;
      let stop = !stop in
      if stop > n then res := - at
      else begin
        let kind = if anim then kind_at s at (stop - 1) "" true else word_kind s at (stop - at) in
        let plain = kind = A_none in
        let space = table c_space in
        let eq = ref stop in
        while !eq <= n && String.unsafe_get space (Char.code (String.unsafe_get s (!eq - 1))) <> '\000' do incr eq done;
        let eq = !eq in
        if eq > n then res := - at
        else if String.unsafe_get s (eq - 1) <> '=' then (if plain then pos := eq else res := - at)
        else begin
          let v = ref (eq + 1) in
          while !v <= n && String.unsafe_get space (Char.code (String.unsafe_get s (!v - 1))) <> '\000' do incr v done;
          let v = !v in
          if v > n then res := - at
          else match String.unsafe_get s (v - 1) with
            | '>' -> if plain then pos := v else res := - at
            | ('"' | '\'') as q when plain ->
              let z = find_char q s (v + 1) n in
              if z = 0 then (c.vq <- v; c.vkind <- A_none; res := - at) else pos := z + 1
            | _ when plain ->
              let ends = table c_value_end in
              let z = ref v in
              while !z <= n && String.unsafe_get ends (Char.code (String.unsafe_get s (!z - 1))) = '\000' do
                incr z
              done;
              if !z > n then (c.vq <- v; c.vkind <- A_none; res := - at) else pos := !z
            | _ -> c.vq <- v; c.vkind <- kind; res := - at
        end
      end
    end
  done;
  !res

(* The reader at the value whose place plain_tag found (c.vq), of an attribute of the kind c.vkind: as In_tag,
   After_name and Before_value would leave it there, the attribute's name and = read; the place of the value's first
   byte. *)
let open_value c s =
  let v = c.vq in
  c.vq <- 0;
  c.name_slot <- false;
  c.akind <- c.vkind;
  match String.unsafe_get s (v - 1) with
  | ('"' | '\'') as q -> value_start c q; v + 1
  | _ -> value_start c ' '; v

(* One step of HTML's text: up to a < that starts a tag, an end tag, a comment, or what HTML reads as a bogus comment
   (<!, <?, </ and no name). A tag of plain attributes is read in place, and the text goes on after it, the reader at
   the start of a document. *)
let html_text c s i n =
  let n = min n (String.length s) in
  (* res: the place of the next step, once known (a place is never 0); clean: the reader reset by a plain tag *)
  let clean = ref false and k = ref i and res = ref 0 in
  while !res = 0 do
    let at = if !k > n then 0 else find_char '<' s !k n in
    if at = 0 then res := n + 1
    else if at = n then (c.st <- Lt; res := n + 1)
    else begin
      let b = String.unsafe_get s at in
      if b = '!' then begin
        if at + 3 <= n && String.unsafe_get s (at + 1) = '-' && String.unsafe_get s (at + 2) = '-' then begin
          if at + 4 <= n && String.unsafe_get s (at + 3) = '>' then res := at + 5
          else if at + 5 <= n && String.unsafe_get s (at + 3) = '-' && String.unsafe_get s (at + 4) = '>' then
            res := at + 6
          else (c.st <- Comment; res := at + 4)
        end
        else (c.st <- Bogus; res := at + 2)
      end
      else if b = '?' then (c.st <- Bogus; res := at + 2)
      else if b = '/' then begin
        if at + 1 = n then (c.st <- Lt_slash; res := n + 1)
        else begin
          let b2 = String.unsafe_get s (at + 1) in
          if is_alpha b2 then begin
            let stop = name_stop s (at + 2) n in
            let after = if stop = 0 then 0 else plain_tag c s stop n false in
            if after > 0 then begin
              if not !clean then (reset c; clean := true);
              k := after
            end
            else begin
              if String.length c.elem <> 0 then c.elem <- "";
              c.anim <- false;
              res :=
                if stop = 0 then (c.st <- Tag_name; n + 1)
                else if c.vq > 0 then open_value c s
                else (c.st <- In_tag; c.general <- true; - after)
            end
          end
          else if b2 = '>' then k := at + 3
          else (c.st <- Bogus; res := at + 2)
        end
      end
      else if is_alpha b then begin
        let stop = name_stop s (at + 1) n in
        let last = if stop = 0 then n else stop - 1 in
        (* names of 1 or 2 bytes (p, a, tr, td...) are neither: no call *)
        let len = last - at in
        let elem = if len >= 3 then elem_at s (at + 1) last else ""
        and anim = len >= 3 && anim_at s (at + 1) last in
        let after = if stop = 0 then 0 else if String.length elem <> 0 then - stop else plain_tag c s stop n anim in
        if after > 0 then begin
          if not !clean then (reset c; clean := true);
          k := after
        end
        else begin
          if c.elem != elem then c.elem <- elem;
          c.anim <- anim;
          c.imp <- false;
          c.set <- 0;
          c.is_js <- true;
          res :=
            if stop = 0 then (c.st <- Tag_name; n + 1)
            else if c.vq > 0 then open_value c s
            else (c.st <- In_tag; c.general <- String.length elem = 0; - after)
        end
      end
      else k := at + 1
    end
  done;
  !res

(* The rest of a tag from i, its name read: its attributes all plain read in place, as the steps below read them, else
   the general reader from the first that isn't; a script's type and a meta's content have kinds of their own. *)
let in_tag c s i n =
  let e = c.elem in
  let fast =
    if c.general then (c.general <- false; - i)
    else match e with "script" | "meta" -> - i | _ -> plain_tag c s i n c.anim
  in
  if fast > 0 then begin
    reset_tag c (match e with "style" -> Css | "" -> Html | _ -> Rcdata) true;
    c.anim <- false;
    fast
  end
  else if c.vq > 0 then open_value c s
  else begin
    let at = skip c_space_slash s (- fast) n in
    if at = 0 then n + 1
    else if String.unsafe_get s (at - 1) = '>' then begin
      let is_js = c.is_js in
      reset c;
      (match e with
       | "script" -> if is_js then (c.st <- Js; c.elem <- e)
       | "style" -> c.st <- Css; c.elem <- e
       | "" | "meta" -> c.elem <- e
       | _ -> c.st <- Rcdata; c.elem <- e);
      at + 1
    end
    else begin
      let stop = scan c_attr_end s (at + 1) n in
      c.name_slot <- false;
      if stop = 0 then (c.aname <- lower_slice s at n; c.st <- Attr_name; n + 1)
      else (c.st <- After_name; c.akind <- kind_at s at (stop - 1) e c.anim; stop)
    end
  end

(* One step of HTML outside an attribute's value: its text, a tag, its attributes' names and =, a comment. *)
let markup c s i n =
  match c.st with
  | Html -> html_text c s i n
  | Lt | Lt_slash ->
    let b = s.[i - 1] in
    if c.st = Lt && b = '/' then (c.st <- Lt_slash; i + 1)
    else if is_alpha b then (c.st <- Tag_name; i)
    else if b = '!' || b = '?' || c.st = Lt_slash then (c.st <- Bogus; i + 1)
    else (c.st <- Html; i)
  | Tag_name ->
    let at = scan c_name_end s i n in
    if at = 0 then n + 1 else (c.st <- In_tag; c.elem <- ""; c.anim <- false; at)
  | Comment ->
    let a = find_sub "-->" s i n and b = find_sub "--!>" s i n in
    if a = 0 && b = 0 then n + 1 else (reset c; if b = 0 || (a > 0 && a < b) then a + 3 else b + 4)
  | Bogus ->
    let at = find_char '>' s i n in
    if at = 0 then n + 1 else (reset c; at + 1)
  | In_tag -> in_tag c s i n
  | Attr_name ->
    let stop = scan c_attr_end s i n in
    let aname = c.aname ^ lower_slice s i (if stop = 0 then n else stop - 1) in
    c.aname <- aname;
    if stop = 0 then n + 1
    else begin
      c.st <- After_name;
      c.akind <- (if c.name_slot then A_none else kind_at aname 1 (String.length aname) c.elem c.anim);
      stop
    end
  | After_name ->
    let at = skip c_space s i n in
    if at = 0 then n + 1
    else if s.[at - 1] = '=' then (c.st <- Before_value; at + 1)
    else (c.st <- In_tag; at)
  | _ ->
    let at = skip c_space s i n in
    if at = 0 then n + 1
    else match s.[at - 1] with
      | '>' -> c.st <- In_tag; at
      | ('"' | '\'') as q -> value_start c q; at + 1
      | _ -> value_start c ' '; at

(* One step of the reader inside a text that is not HTML (an attribute's value, decoded, or the text of a script or a
   style), from i to n. *)
let rec inner c t i n =
  match c.st with
  | Attr ->
    (match c.akind with
     | A_scripttype -> c.stype <- c.stype ^ slice t i n
     | A_srcdoc ->
       let d = match c.doc with Some d -> d | None -> let d = start () in c.doc <- Some d; d in
       advance d (slice t i n)
     | _ -> ());
    n + 1
  | Url -> url_range c t i n; n + 1
  | Srcset -> srcset_step c t i n
  | Meta -> meta_step c t i n
  | Meta_url ->
    let semi = find_char ';' t i n in
    if semi = 0 then (url_range c t i n; n + 1) else (url_range c t i (semi - 1); c.st <- Meta; semi + 1)
  | Js -> js_step c t i n
  | Js_dq | Js_sq | Js_re -> js_delimited c t i n
  | Js_tmpl -> js_template c t i n
  | Js_block | Css_block ->
    let at = find_sub "*/" t i n in
    if at = 0 then n + 1 else (c.st <- (if c.st = Js_block then Js else Css); at + 2)
  | Js_line ->
    (* a line of JavaScript ends at \n, \r, U+2028 or U+2029 *)
    let at = scan c_js_line t i n in
    if at = 0 then n + 1
    else if t.[at - 1] = '\xe2' && not (at + 2 <= n && t.[at] = '\x80' && (t.[at + 1] = '\xa8' || t.[at + 1] = '\xa9'))
    then at + 1
    else (c.st <- Js; at)
  | Css_line ->
    let at = scan c_css_line t i n in
    if at = 0 then n + 1 else (c.st <- Css; at)
  | Css -> css_step c t i n
  | _ -> css_string c t i n

(* One step of the reader from i to n of s. *)
and step c s i n =
  if c.quote <> '\000' then in_value c s i n
  else match c.st with
    | Html -> html_text c s i n
    | Js | Js_dq | Js_sq | Js_tmpl | Js_re | Js_block | Js_line
      when (match c.elem with "script" -> true | _ -> false) -> in_element c s i n "script"
    | Css | Css_dq | Css_sq | Css_dq_url | Css_sq_url | Css_url | Css_block | Css_line
      when (match c.elem with "style" -> true | _ -> false) -> in_element c s i n "style"
    | Rcdata -> in_rcdata c s i n
    | _ -> markup c s i n

(* The reader moved past the text s. *)
and advance c s =
  let n = String.length s in
  let i = ref 1 in
  while !i <= n do i := step c s !i n done

(* The text of an attribute's value from i: up to its quote, or for one without quotes up to a space or >, its character
   references decoded and read by the kind of the attribute; then the tag again. *)
and in_value c s i n =
  let unquoted = c.quote = ' ' in
  let stop = if unquoted then scan c_value_end s i n else find_char c.quote s i n in
  let upto = if stop = 0 then n else stop - 1 in
  if upto >= i then begin
    c.fresh <- false;
    if find_char '&' s i upto = 0 then begin
      (* no character reference: the value is read where it is, as its copy would be *)
      let j = ref i in
      while !j <= upto do j := inner c s !j upto done
    end
    else begin
      let v = decode_html (slice s i upto) in
      let m = String.length v in
      let j = ref 1 in
      while !j <= m do j := inner c v !j m done
    end
  end;
  if stop = 0 then n + 1
  else begin
    reset_tag c In_tag (match c.akind with A_scripttype -> c.dyn || is_js_type c.stype | _ -> c.is_js);
    if unquoted then stop else stop + 1
  end

(* The text of a script or a style from i: read as JavaScript or CSS up to its end tag (</script> outside the escapes
   of <!-- and <script> that HTML keeps in a script; </style> in a style), then HTML again. *)
and in_element c s i n element =
  let at = raw_end c s i n element in
  let upto = if at = 0 then n else at - 1 in
  let j = ref i in
  while !j <= upto do j := inner c s !j upto done;
  if at = 0 then n + 1 else (reset c; at)

(* ---------- Where each value lands ---------- *)

(* Does the text before a value end with <, </ or the start of </element, which the value could finish? *)
let end_begun before element =
  let lb = String.length before and le = String.length element in
  match String.rindex_opt before '<' with
  | Some z when lb - z <= le + 2 ->
    let m = lb - z in
    (m < 2 || before.[z + 1] = '/') && (m <= 2 || same true before (z + 2) element 0 (m - 2))
  | _ -> false

let is_ident_sign c = is_ident c || c = '+' || c = '-'

let part_name = function U_none -> "" | U_start -> "start" | U_open -> "open" | U_path -> "path" | U_query -> "query"

(* The slot of a value named name, from the text raw, at the place c (the template's text before it, before;
   after_slot when a slot came before that text); the reader moved to the place after it. *)
let rec placed c before after_slot name raw =
  if c.st = Attr && c.quote <> '\000' && c.akind = A_srcdoc then begin
    (* in the document of a srcdoc: its place in that document, then the quotes of the attribute *)
    let d = match c.doc with Some d -> d | None -> let d = start () in c.doc <- Some d; d in
    let s = placed d (decode_html before) after_slot name raw in
    let quotes = s.quotes @ [ (if c.quote = ' ' then "u" else "q") ] in
    let empty = c.quote = ' ' && c.fresh && List.length quotes = 1 in
    c.fresh <- false;
    { s with quotes; empty }
  end
  else begin
    (* <a title={{x}}: the value starts a value without quotes *)
    if c.st = Before_value then value_start c ' ';
    let st = c.st and opened = match c.url with U_start | U_open -> true | _ -> false in
    let kind = ref "text" and part = ref "" and pre = ref "" and css = ref false and pad_l = ref false in
    (match st with
     | Html | Rcdata | Comment | Bogus -> if st = Rcdata && end_begun before c.elem then kind := "refused"
     | Lt | Lt_slash | Tag_name -> kind := "tag"; c.st <- Tag_name
     | In_tag | After_name | Attr_name ->
       let named = st = Attr_name in
       kind := (if named && c.name_slot then "refused" else "name");
       if named then pre := c.aname else c.aname <- "";
       c.st <- Attr_name;
       c.name_slot <- true
     | Attr -> kind := "plain"; if c.akind = A_scripttype then c.dyn <- true
     | Url | Meta_url | Css_url | Css_dq_url | Css_sq_url ->
       kind := "url";
       part := part_name c.url;
       css := st <> Url && st <> Meta_url;
       if opened then (pre := c.head; c.url <- U_open; c.head <- "")
     | Srcset ->
       let in_url = c.sub = S_url && opened in
       kind := "srcset";
       part := (match c.sub with S_between -> "start" | S_desc -> "descriptor" | _ -> part_name c.url);
       if in_url then pre := c.head;
       if c.sub = S_between || in_url then (c.sub <- S_url; c.url <- U_open; c.head <- "")
     | Meta -> kind := "meta"
     | Js ->
       let tail = if c.quote = '\000' then before else decode_html before in
       let lt = String.length tail in
       kind := "js";
       pad_l := (before = "" && after_slot) || (lt > 0 && is_ident_sign tail.[lt - 1]);
       c.re <- false
     | Js_dq | Js_sq -> kind := "jsstr"
     | Js_tmpl -> kind := "jstmpl"
     | Js_re -> kind := "jsre"
     | Js_block | Js_line -> kind := "jscmt"
     | Css -> kind := "css"
     | Css_dq | Css_sq ->
       kind := "cssstr";
       part := part_name c.url;
       css := true;
       if opened then (pre := c.head; c.url <- U_open; c.head <- "")
     | Css_block | Css_line -> kind := "csscmt"
     | Before_value -> kind := "refused");
    if st <> Html && c.quote = '\000' && (match c.elem with "script" | "style" -> true | _ -> false)
       && end_begun before c.elem then kind := "refused";
    let quotes = match c.quote with '\000' -> [] | ' ' -> [ "u" ] | _ -> [ "q" ] in
    let empty = c.quote = ' ' && c.fresh in
    if c.quote = ' ' then c.fresh <- false;
    (* a \ of the template just before: it escapes the value's first byte, which an empty value would leave to the
       template's next one; the value is refused, its first byte a letter *)
    let pending = c.skip in
    c.skip <- false;
    { name; raw; kind = !kind; quotes; part = !part; pre = !pre; post = ""; css = !css; pad_l = !pad_l; pad_r = false;
      pending; empty }
  end

(* A slot with what the template's text after it tells: the rest of its URL or name up to what decides it, the byte
   beside its JSON, whether its empty unquoted value ends there. after is that text, up to the next slot, or to the end
   (final). *)
let patched s after final =
  let len = String.length after in
  let empty =
    s.empty && (len = 0 || is_space after.[0] || after.[0] = '>' || (len >= 2 && after.[0] = '/' && after.[1] = '>'))
  in
  let pad_r =
    match s.kind with
    | "js" ->
      let head = if s.quotes <> [] then decode_html (slice after 1 (min 12 len)) else after in
      (len = 0 && not final) || (head <> "" && (is_ident head.[0] || head.[0] = '.'))
    | _ -> s.pad_r
  in
  let post =
    if len <> 0 && (match s.kind with "url" | "name" | "srcset" | "cssstr" -> true | _ -> false) then begin
      (* the value's own text: after[1..last], its references (or CSS's escapes) to decode, read in place when it
         holds none *)
      let last, mark =
        match s.quotes with
        | "u" :: _ -> let stop = scan c_value_end after 1 len in (if stop = 0 then len else stop - 1), '&'
        | _ :: _ -> let stop = scan c_quotes after 1 len in (if stop = 0 then len else stop - 1), '&'
        | [] -> len, if s.css then '\\' else '\000'
      in
      let name = match s.kind with "name" -> true | _ -> false in
      let cut own m = let at = scan (if name then c_attr_end else c_url_stop) own 1 m in
        if at = 0 then (if m = String.length own then own else slice own 1 m)
        else if name then slice own 1 (at - 1) else slice own 1 at
      in
      if mark = '\000' || find_char mark after 1 last = 0 then cut after last
      else begin
        let own = if mark = '&' then decode_html (slice after 1 last) else decode_css after in
        cut own (String.length own)
      end
    end
    else s.post
  in
  if empty = s.empty && pad_r = s.pad_r && post == s.post then s else { s with empty; pad_r; post }

(* What no name of a slot holds: a byte that, written as it is when the values lack the name, could change the place of
   what follows: a control character, an angle bracket, a quote, a backquote, an ampersand, an equals sign, a brace. *)
let c_bad =
  bytes_of
    "<>\"'`&={}\000\001\002\003\004\005\006\007\008\009\010\011\012\013\014\015\
     \016\017\018\019\020\021\022\023\024\025\026\027\028\029\030\031"

(* Does s[a..b] hold such a byte? *)
let has_bad s a b = a <= b && scan c_bad s a b > 0

(* The pieces of a source: its texts and its slots, a text before each slot and one after the last, each slot with the
   kind of the place it lands in, found by reading the texts as a browser does. A {{...}} whose name holds a byte of
   HTML's markup (angle brackets, quotes, backquote, ampersand, equals sign, braces) or a control character is no
   slot: it stays as text. *)
let pieces source =
  let n = String.length source in
  let c = start () in
  (* from: where the text being read starts; opening: the first {{ from there that may open a slot, found by the step
     before (the {{ after a slot is the one after its own {{) *)
  let rec go from opening texts slots =
    if opening = 0 then begin
      let last = slice source from n in
      let slots = match slots with s :: before -> patched s last true :: before | [] -> [] in
      List.rev (last :: texts), List.rev slots
    end
    else begin
      let close = find_pair '}' source (opening + 2) n and next = find_pair '{' source (opening + 2) n in
      if close = 0 || (next > 0 && next < close) then go from next texts slots
      else begin
        (* the name, without the white space around it as String.trim takes it away *)
        let a = ref (opening + 2) and b = ref (close - 1) in
        while !a <= !b && is_space (String.unsafe_get source (!a - 1)) do incr a done;
        while !b >= !a && is_space (String.unsafe_get source (!b - 1)) do decr b done;
        if has_bad source !a !b then go from next texts slots
        else begin
          let chunk = slice source from (opening - 1) in
          let slots, after_slot =
            match slots with s :: before -> patched s chunk false :: before, true | [] -> [], false
          in
          advance c chunk;
          let s = placed c chunk after_slot (slice source !a !b) (slice source opening (close + 1)) in
          go (close + 2) next (chunk :: texts) (s :: slots)
        end
      end
    end
  in
  go 1 (find_pair '{' source 1 n) [] []

(* ---------- The escapers: a value written for the place of its slot ---------- *)

(* What a refused value becomes: a URL that leads nowhere and loads nothing (as Closure's about:invalid#zClosurez), and
   elsewhere a word that names its cause, as Go's ZgotmplZ: searched for, it leads to the book's page. *)
let refused = "zCesiaz"
let refused_url = "about:invalid#zCesiaz"
let hex_low = "0123456789abcdef"
let hex_up = "0123456789ABCDEF"

(* The bytes out of a class: the class of the bytes that a URL doesn't keep, from those it keeps. *)
let bytes_not members =
  let b = Bytes.make 256 '\001' in
  String.iter (fun c -> Bytes.unsafe_set b (Char.code c) '\000') members;
  Bytes.unsafe_to_string b

let unreserved = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
let controls = String.init 33 Char.chr   (* the bytes a browser skips at the start of a URL: C0 controls, space *)
let c_html = bytes_of "&<>\"'"
(* what a value without quotes escapes: HTML's, the bytes that end it and those browsers read as quotes *)
let c_unquoted = bytes_of "&<>\"' \t\n\012\r=`\000"
let c_controls = bytes_of controls
let c_tab_line = bytes_of "\t\n\r"
(* RFC 3986's unreserved bytes; its reserved ones but ', ( and ) too (as Go's urlNormalizer, which keeps a %XX already
   written); those of a srcset's URL: no comma nor space, which end it *)
let c_escaped_query = bytes_not unreserved
let c_escaped_url = bytes_not (unreserved ^ "!#$&*+,/:;=?@[]%")
let c_escaped_srcset = bytes_not (unreserved ^ "!#$&*+/:;=?@[]%")
let c_descriptor = bytes_of "0123456789.wxh "
let c_descriptors = bytes_of "0123456789.wxh \t\n\r\012"
let c_attr_name = bytes_of "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_"
(* in a JavaScript string: \ and the quotes, the bytes of HTML, the control characters and the first byte of U+2028 and
   U+2029; in a template literal, $, { and } too *)
let js_special = "\\\"'`<>&" ^ String.init 32 Char.chr ^ "\xe2"
let c_js_str = bytes_of js_special
let c_js_tmpl_str = bytes_of (js_special ^ "${}")
let c_regexp = bytes_of "$()*+-./?[]^{|}"   (* the bytes of a regular expression that mean more than themselves *)
let c_css_refused = bytes_of "\000\"'()/;@[\\]`{}<>&"   (* what no plain CSS value holds *)
let c_css_str = bytes_of "\\\"'\n\r\012<>&\000"
let c_css_comment = bytes_of "\\\"'\n\r\012<>&\000/*"
let c_slash = bytes_of "/"

(* t with each byte of the class cls written by rep into the buffer, t itself when it holds none (no copy). *)
let replaced cls rep t =
  let n = String.length t in
  match scan cls t 1 n with
  | 0 -> t
  | first ->
    let b = Buffer.create (n + (n lsr 1) + 8) in
    let rec go from at =
      if at = 0 then Buffer.add_substring b t (from - 1) (n - from + 1)
      else begin
        Buffer.add_substring b t (from - 1) (at - from);
        let step = rep b t at in
        go (at + step) (if at + step > n then 0 else scan cls t (at + step) n)
      end
    in
    go 1 first;
    Buffer.contents b

(* The writers of one byte at t[at], each giving the number of bytes it wrote for (1, or 3 for U+2028 and U+2029). *)
let html_byte b t at =
  Buffer.add_string b
    (match String.unsafe_get t (at - 1) with
     | '&' -> "&amp;" | '<' -> "&lt;" | '>' -> "&gt;" | '"' -> "&quot;" | _ -> "&#39;");
  1

let unquoted_byte b t at =
  Buffer.add_string b
    (match String.unsafe_get t (at - 1) with
     | '&' -> "&amp;" | '<' -> "&lt;" | '>' -> "&gt;" | '"' -> "&quot;" | '\'' -> "&#39;" | ' ' -> "&#32;"
     | '\t' -> "&#9;" | '\n' -> "&#10;" | '\012' -> "&#12;" | '\r' -> "&#13;" | '=' -> "&#61;" | '`' -> "&#96;"
     | _ -> "&#xfffd;");
  1

let percent_byte b t at =
  let c = Char.code (String.unsafe_get t (at - 1)) in
  Buffer.add_char b '%';
  Buffer.add_char b hex_up.[c lsr 4];
  Buffer.add_char b hex_up.[c land 15];
  1

(* U+2028 or U+2029 at t[at] (E2 80 A8, E2 80 A9): line ends of older JavaScript, even inside a string. *)
let line_sep t at =
  at + 2 <= String.length t && String.unsafe_get t at = '\x80'
  && (String.unsafe_get t (at + 1) = '\xa8' || String.unsafe_get t (at + 1) = '\xa9')

let js_byte b t at =
  match String.unsafe_get t (at - 1) with
  | '\xe2' ->
    if line_sep t at then (Buffer.add_string b (if t.[at + 1] = '\xa8' then "\\u2028" else "\\u2029"); 3)
    else (Buffer.add_char b '\xe2'; 1)
  | '\\' -> Buffer.add_string b "\\\\"; 1
  | '\n' -> Buffer.add_string b "\\n"; 1
  | '\r' -> Buffer.add_string b "\\r"; 1
  | '\t' -> Buffer.add_string b "\\t"; 1
  | c ->
    Buffer.add_string b "\\u00";
    Buffer.add_char b hex_low.[Char.code c lsr 4];
    Buffer.add_char b hex_low.[Char.code c land 15];
    1

let css_byte b t at =
  match String.unsafe_get t (at - 1) with
  | '\\' -> Buffer.add_string b "\\\\"; 1
  | c ->
    Buffer.add_char b '\\';
    Buffer.add_char b hex_low.[Char.code c lsr 4];
    Buffer.add_char b hex_low.[Char.code c land 15];
    Buffer.add_char b ' ';
    1

let regexp_byte b t at = Buffer.add_char b '\\'; Buffer.add_char b (String.unsafe_get t (at - 1)); 1
let slash_byte b _ _ = Buffer.add_string b "\\/"; 1

(* t with &, <, >, the double quote and ' as HTML writes them. *)
let escape_html t = replaced c_html html_byte t

(* An attribute's value without quotes: HTML's escapes and those of the bytes that end it or that browsers read as
   quotes (spaces, =, `), as Go's htmlNospaceEscaper; an empty value at the start of one, before its end, as "", so that
   it doesn't take the next attribute as its value. *)
let unquoted t empty = if t = "" then (if empty then "\"\"" else "") else replaced c_unquoted unquoted_byte t

(* Does a URL have no scheme, or one of http, https, mailto and tel? As a browser reads it: the spaces and control
   characters at its start skipped, the tabs and line ends inside it dropped; a scheme is what comes before a : that
   comes before any /, ? or #. Anything else before such a :, even what no browser reads as a scheme, is refused: a
   value is never let through on a doubt. *)
let scheme_ok url =
  let u =
    if scan c_tab_line url 1 (String.length url) = 0 then url
    else begin
      let b = Buffer.create (String.length url) in
      String.iter (function '\t' | '\n' | '\r' -> () | c -> Buffer.add_char b c) url;
      Buffer.contents b
    end
  in
  let n = String.length u in
  let at = scan c_url_mark u 1 n in
  if at = 0 || String.unsafe_get u (at - 1) <> ':' then true
  else begin
    let start = skip c_controls u 1 n in
    start > 0 && start < at
    && (is_low u start (at - 1) "http" || is_low u start (at - 1) "https" || is_low u start (at - 1) "mailto"
        || is_low u start (at - 1) "tel")
  end

(* The value with the template's text around it in its URL or name. *)
let around s v = if s.pre = "" && s.post = "" then v else String.concat "" [ s.pre; v; s.post ]

(* Does a value, at its place in a URL, write no scheme there? At its start (part "start"), its scheme must be allowed
   (scheme_ok); after another value ("open"), it may write no scheme at all: no : before a /, ? or #. *)
let scheme_here v s =
  match s.part with
  | "start" -> scheme_ok (around s v)
  | "open" ->
    let whole = around s v in
    let at = scan c_url_mark whole 1 (String.length whole) in
    at = 0 || String.unsafe_get whole (at - 1) <> ':'
  | _ -> true

let percent cls v = replaced cls percent_byte v

(* A value in a URL: its scheme checked where it can still make one, escaped by its part: in the query or the fragment
   each byte but letters, digits and -._~ as %XX; in a url() of CSS, which takes no quote, space nor parenthesis, each
   byte that a URL doesn't keep; elsewhere as it is, the attribute escaping it. *)
let url_of v s =
  if not (scheme_here v s) then refused_url
  else if s.part = "query" then percent c_escaped_query v
  else if s.css then percent c_escaped_url v
  else v

(* A value inside a CSS string ('...' or "..."), or a comment of CSS: \, the quotes, the line ends, <, > and & (and / and
   * in a comment) as CSS hexadecimal escapes, each ended by a space. *)
let css_text v comment = replaced (if comment then c_css_comment else c_css_str) css_byte v

(* A value in a string of CSS: the string's escapes; in a string that is a URL (of an @import, an image-set() or an
   image()), at its start a scheme not allowed is refused, and in its query or fragment each byte but letters, digits and
   -._~ is written %XX. *)
let css_quoted v s =
  if not (scheme_here v s) then refused_url
  else if s.part = "query" then percent c_escaped_query v
  else css_text v false

(* A value in a srcset: at the start of a candidate's URL, one or more candidates, each URL checked as an href's and
   each width or density kept only when it is one; inside a URL, as it is but its commas and spaces as %XX, which would
   start another candidate; in a descriptor, only digits, a dot and its letter. *)
let srcset_of v s =
  match s.part with
  | "descriptor" -> if skip c_descriptor v 1 (String.length v) = 0 then v else refused
  | "path" | "query" | "open" ->
    let whole = around s v in
    let at = scan c_url_mark whole 1 (String.length whole) in
    if s.part = "open" && at > 0 && String.unsafe_get whole (at - 1) = ':' then refused_url
    else percent c_escaped_srcset v
  | _ ->
    let candidate first part =
      let n = String.length part in
      match skip c_space part 1 n with
      | 0 -> part
      | start ->
        let stop = scan c_space part start n in
        let url = if stop = 0 then slice part start n else slice part start (stop - 1) in
        let rest = if stop = 0 then "" else slice part stop n in
        let ok = scheme_ok (if first then s.pre ^ url else url) && skip c_descriptors rest 1 (String.length rest) = 0 in
        String.concat "" [ slice part 1 (start - 1); (if ok then percent c_escaped_srcset url else refused_url);
                           (if ok then rest else "") ]
    in
    String.concat "," (List.mapi (fun k part -> candidate (k = 0) part) (String.split_on_char ',' v))

(* A value in the content of a meta element, outside its url=: kept, unless it holds a url= whose address a refresh
   would open and whose scheme is not allowed. *)
let meta_of v =
  let n = String.length v in
  let rec go at =
    if at = 0 then v
    else begin
      let j = skip c_space v (at + 3) n in
      let bad =
        j > 0 && String.unsafe_get v (j - 1) = '='
        && begin
          let tail = slice v (j + 1) n in
          let semi = find_char ';' tail 1 (String.length tail) in
          let url = String.trim (if semi = 0 then tail else slice tail 1 (semi - 1)) in
          let url = if String.starts_with ~prefix:"'" url then slice url 2 (String.length url) else url in
          let url = if String.starts_with ~prefix:"\"" url then slice url 2 (String.length url) else url in
          not (scheme_ok url)
        end
      in
      if bad then refused else go (find_fold "url" v (at + 3) n)
    end
  in
  go (find_fold "url" v 1 n)

(* A value that is an attribute's name, or a part of one: letters, digits, - and _, and the whole name (with the
   template's text around it) a name of plain text, as Go's htmlNameFilter: never an on*, a style, a URL's or one that
   changes how a page is read or sent (type, method, http-equiv...). *)
let name_of v s =
  if v = "" || skip c_attr_name v 1 (String.length v) > 0 || attr_kind (String.lowercase_ascii (around s v)) <> "" then
    refused
  else v

(* A value in a tag's name: digits, as h{{level}}. *)
let tag_of v = if v <> "" && skip c_digit v 1 (String.length v) = 0 then v else refused

(* A value in a script, where a value is expected: its JSON (a text a string, a list an array, a map an object, a
   struct its public fields, missing null), as json.Text writes it, with <, >, & and the line ends U+2028 and U+2029 as
   \uXXXX inside its strings, so that nothing in it ends the script or opens a comment of HTML; a space on a side where
   the template's own letter or digit, or a sign, would make one word or one operator with it (pad_l, pad_r). A
   template never stops on a value: each run of bytes of a text that aren't UTF-8 (a maximal subpart, Unicode 3.9, as
   browsers decode them) is a \ufffd, as Go's encoding/json writes them, and a value that JSON can't hold (a NaN, an infinity, a function, more than 1,000 levels deep) is null,
   as Go's html/template writes it. One pass, where json.Text then the escapes of a script took two. *)
exception Unwritable

let json_text b s =
  Buffer.add_char b '"';
  let n = String.length s in
  let rec go from k =
    if k >= n then Buffer.add_substring b s from (n - from)
    else begin
      let c = String.unsafe_get s k in
      if c >= ' ' && c < '\128' && c <> '"' && c <> '\\' && c <> '<' && c <> '>' && c <> '&' then go from (k + 1)
      else if c >= '\128' then begin
        let d = String.get_utf_8_uchar s k in
        let w = Uchar.utf_decode_length d in
        if not (Uchar.utf_decode_is_valid d) then begin
          Buffer.add_substring b s from (k - from);
          Buffer.add_string b "\\ufffd";
          go (k + w) (k + w)
        end
        else
          match Uchar.to_int (Uchar.utf_decode_uchar d) with
          | (0x2028 | 0x2029) as u ->
            Buffer.add_substring b s from (k - from);
            Buffer.add_string b (if u = 0x2028 then "\\u2028" else "\\u2029");
            go (k + w) (k + w)
          | _ -> go from (k + w)
      end
      else begin
        Buffer.add_substring b s from (k - from);
        (match c with
         | '"' -> Buffer.add_string b "\\\""
         | '\\' -> Buffer.add_string b "\\\\"
         | '\n' -> Buffer.add_string b "\\n"
         | '\t' -> Buffer.add_string b "\\t"
         | '\r' -> Buffer.add_string b "\\r"
         | c ->
           Buffer.add_string b "\\u00";
           Buffer.add_char b hex_low.[Char.code c lsr 4];
           Buffer.add_char b hex_low.[Char.code c land 15]);
        go (k + 1) (k + 1)
      end
    end
  in
  go 0 0;
  Buffer.add_char b '"'

let json_of ctx v =
  let b = Buffer.create 64 in
  let next = ref Value.reserve_every in
  let group opening closing n add =
    Buffer.add_char b opening;
    for k = 0 to n - 1 do
      if k > 0 then Buffer.add_char b ',';
      add k
    done;
    Buffer.add_char b closing
  in
  let rec go depth x =
    if depth > 1000 then raise Unwritable;
    if Buffer.length b >= !next then next := Value.grown ctx b !next;
    match x with
    | Missing -> Buffer.add_string b "null"
    | True -> Buffer.add_string b "true"
    | False -> Buffer.add_string b "false"
    | Int i -> Buffer.add_string b (string_of_int i)
    | Float f ->
      if Float.is_nan f || Float.abs f = infinity then raise Unwritable;
      Buffer.add_subbytes b Value.scratch 0 (Ryu.write Value.scratch 0 f)
    | Text s -> Runtime.pay_bytes ctx (String.length s); json_text b s
    | Array a when Array.length a.dims > 0 ->
      (* lists in lists, the first index outermost, as json.Text *)
      Runtime.pay ctx (a.rows * a.cols);
      if depth + Array.length a.dims > 1000 then raise Unwritable;
      let rec nest depth d at stride =
        let below = stride * a.dims.(d) in
        if d = Array.length a.dims - 1 then group '[' ']' a.dims.(d) (fun i -> go (depth + 1) (Value.elt a (at + (i * stride))))
        else group '[' ']' a.dims.(d) (fun i -> nest (depth + 1) (d + 1) (at + (i * stride)) below)
      in
      nest depth 0 0 1
    | Array a ->
      Runtime.pay ctx (a.rows * a.cols);
      group '[' ']' (a.rows * a.cols) (fun k -> go (depth + 1) (Value.elt a k))
    | Struct { shape = { sname = Some _; _ } as shape; fields = s; _ } ->
      (* its public fields only, as json.Text *)
      let fields = Trie.vals_array s in
      Runtime.charge ctx (Array.length fields + 1);
      let public = Array.of_list (List.filter (fun k -> Lexer.is_public shape.names.(k)) (List.init (Array.length fields) Fun.id)) in
      group '{' '}' (Array.length public) (fun k -> member depth shape.names.(public.(k)) fields.(public.(k)))
    | Dict _ ->
      let o = Value.items x in
      Runtime.charge ctx ((Array.length o / 2) + 1);
      group '{' '}' (Array.length o / 2) (fun k -> member depth (Value.text_of ctx o.(2 * k)) o.((2 * k) + 1))
    | _ -> raise Unwritable
  and member depth k v =
    json_text b k;
    Buffer.add_char b ':';
    go (depth + 1) v
  in
  match go 0 v with
  | () -> Buffer.contents b
  | exception Unwritable -> ""

let js_value ctx v s =
  let t = json_of ctx v in
  let n = String.length t in
  if n = 0 then " null "
  else begin
    let l = s.pad_l && is_ident_sign (String.unsafe_get t 0) and r = s.pad_r && is_ident (String.unsafe_get t (n - 1)) in
    if l || r then String.concat "" [ (if l then " " else ""); t; (if r then " " else "") ] else t
  end

(* A value as the inside of a JavaScript string ('...' or "..."), or of a template literal (`...`): nothing in it ends
   the string, starts an ${...}, nor ends the script. *)
let js_text v literal = replaced (if literal then c_js_tmpl_str else c_js_str) js_byte v

(* A value inside a regular expression of JavaScript (/.../): its own special bytes escaped too, so that it matches
   itself; an empty one as (?:), which keeps // from starting a comment. *)
let js_regexp v = if v = "" then "(?:)" else replaced c_regexp regexp_byte (js_text v false)

(* A value in a comment of JavaScript: nothing ends it. *)
let js_comment v = replaced c_slash slash_byte (js_text v false)

(* A value in CSS outside a string: kept when it is a plain value (a color, a size, a name, a list of them), else
   zCesiaz: no quote, parenthesis, ;, {, }, @, \, /, <, >, & nor --, and no expression nor -moz-binding, as Go's
   cssValueFilter does, & besides (decoded in the style of an SVG). *)
let css_value v =
  let n = String.length v in
  if scan c_css_refused v 1 n > 0 || find_sub "--" v 1 n > 0 || find_fold "expression" v 1 n > 0
     || find_fold "mozbinding" v 1 n > 0 || find_fold "moz-binding" v 1 n > 0
  then refused
  else v

(* The text t of a value (v itself, when it isn't a text, for JSON) escaped by the kind of its slot. *)
let by_kind ctx s v t =
  match s.kind with
  | "text" -> escape_html t
  | "plain" -> t
  | "url" -> url_of t s
  | "js" -> js_value ctx v s
  | "jsstr" -> js_text t false
  | "jstmpl" -> js_text t true
  | "jsre" -> js_regexp t
  | "jscmt" -> js_comment t
  | "css" -> css_value t
  | "cssstr" -> css_quoted t s
  | "csscmt" -> css_text t true
  | "srcset" -> srcset_of t s
  | "meta" -> meta_of t
  | "name" -> name_of t s
  | "tag" -> tag_of t
  | _ -> refused

(* Then for each attribute it is inside, the innermost first: inside quotes, HTML's escapes; without, unquoted's. *)
let rec quoted s out = function
  | [] -> out
  | "q" :: rest -> quoted s (escape_html out) rest
  | _ :: rest -> quoted s (unquoted out s.empty) rest

(* ---------- The native of std/http ---------- *)

(* A source's pieces, ready to fill: its texts, a text before each slot and one after the last; its slots; each slot's
   name as a key of a map, and its hash. It pays for the bytes it reads and for what it builds. *)
type ready = { texts : string array; slots : slot array; names : t array; hashes : int array }

let ready_of ctx source =
  Runtime.pay_bytes ctx (String.length source);
  let texts, slots = pieces source in
  let slots = Array.of_list slots in
  let n = Array.length slots in
  Runtime.build ctx ((String.length source / 8) + (4 * n) + 8);
  let names = Array.map (fun s -> Text s.name) slots in
  { texts = Array.of_list texts; slots; names; hashes = Array.map Trie.hash names }

(* The pieces of the sources read, kept for the next calls from a source's second read on: a source read once, as one
   made anew at each call, is not kept, so that it costs no more than its read (the doorkeeper of TinyLFU, Einziger,
   Friedman and Manes, ACM ToS 2017: seen holds the hash of the sources read once, one a place, a newer one taking the
   place of an older). They are kept while they hold at most 4 MiB and 512 sources, then forgotten all at once and kept
   again as they come; a source of more than 1 MiB is read at each call. Its hash is taken once a call: a key holds it.
   The last two sources found are tried first by their address, which a program that renders the same text again
   gives: no hash then. A search and an insert are one native's: the interpreter runs on one domain, and no fiber
   comes in between. *)
type key = { text : string; hash : int }

module Kept = Hashtbl.Make (struct
    type t = key
    let equal a b = a.hash = b.hash && String.equal a.text b.text
    let hash k = k.hash
  end)

let kept = lazy (Kept.create 64)
let kept_bytes = ref 0
let seen = lazy (Array.make 1024 (-1))
(* the last two sources found, at the start a text that no program holds *)
let none = String.make 1 '\000'
let no_pieces = { texts = [| "" |]; slots = [||]; names = [||]; hashes = [||] }
let last = ref none and last_pieces = ref no_pieces and before = ref none and before_pieces = ref no_pieces

(* The pieces of a source, read once and kept from its second read. *)
let ready ctx source =
  if source == !last then !last_pieces
  else if source == !before then begin
    let t = !before_pieces in
    before := !last; before_pieces := !last_pieces; last := source; last_pieces := t;
    t
  end
  else begin
    let size = String.length source in
    if size > 1048576 then ready_of ctx source
    else begin
      let tbl = Lazy.force kept and k = { text = source; hash = Hashtbl.hash source } in
      let t =
        match Kept.find_opt tbl k with
        | Some t -> t
        | None ->
          let t = ready_of ctx source in
          let seen = Lazy.force seen and at = k.hash land 1023 in
          if seen.(at) <> k.hash then seen.(at) <- k.hash
          else begin
            if !kept_bytes + size > 4194304 || Kept.length tbl >= 512 then (Kept.reset tbl; kept_bytes := 0);
            Kept.replace tbl k t;
            kept_bytes := !kept_bytes + size
          end;
          t
      in
      before := !last; before_pieces := !last_pieces; last := source; last_pieces := t;
      t
    end
  end

(* filled(source, values, Unsafe), std/http's Template: the page of a source, each slot that the map values names
   replaced by its value escaped for its place (by_kind, then quoted), each other slot kept as it is, {{name}}; the
   source's pieces kept by ready. A text is escaped as it is, a value of Unsafe (a struct unsafe of the package of the
   function Unsafe given, which no JSON nor map can make) written as it is, any other value as its text (value.Text),
   or its JSON in a script; a value just after a \ of the template is refused. A source without slots is the page
   itself, the values not read. *)
let filled ctx (a : t array) =
  let r = ready ctx (Native.text_arg ctx "Template" a.(0)) in
  let n = Array.length r.slots in
  if n = 0 then Text r.texts.(0)
  else begin
    let values = a.(1) in
    let host = match a.(2) with Fun { proto; _ } -> ctx.w.modules.(proto.pm).host | _ -> -2 in
    Runtime.build ctx ((2 * n) + 1);
    let puts = Array.make n "" and size = ref 0 in
    for i = 0 to n - 1 do
      (* a map's value by the name's hash, found once with the pieces; Dict.get says what isn't a map *)
      let v =
        match values with
        | Dict _ -> Trie.find values r.hashes.(i) r.names.(i)
        | _ -> (match Dict.get ctx "Template" r.names.(i) values with Some v -> v | None -> Undef)
      in
      let s = r.slots.(i) in
      let t =
        match v with
        | Undef -> s.raw
        | _ when s.pending -> refused
        | Struct { shape = { sname = Some "unsafe"; sm; _ }; fields; _ } when sm = host ->
          Value.text_of ctx (Trie.vget fields 0)
        | _ ->
          let t = match v with Text t -> t | _ when s.kind = "js" -> "" | _ -> Value.text_of ctx v in
          Runtime.pay_bytes ctx (String.length t);
          let out = quoted s (by_kind ctx s v t) s.quotes in
          if out != t then Runtime.reserve ctx ((String.length out / 8) + 1);
          out
      in
      puts.(i) <- t;
      size := !size + String.length t + String.length r.texts.(i)
    done;
    let size = !size + String.length r.texts.(n) in
    Runtime.reserve ctx ((size / 8) + 1);
    let b = Bytes.create size and at = ref 0 in
    let add t = Bytes.unsafe_blit_string t 0 b !at (String.length t); at := !at + String.length t in
    for i = 0 to n - 1 do add r.texts.(i); add puts.(i) done;
    add r.texts.(n);
    Text (Bytes.unsafe_to_string b)
  end
