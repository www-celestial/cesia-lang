(* The codes of the errors of Cesia and of the checks of cesia check. Each page of docs/errors/, embedded in the binary
   (src/gen/gen_embed.ml), is one code: its title, then a text block of the messages it covers, one a line with … for what
   the message fills in, then a list of Found:, Help:, and for a check Level: and Name:. TypeScript keeps its messages
   and their codes in one table, diagnosticMessages.json; here the table is the pages, which the site shows and cesia
   explain prints, so a code, its messages and its page never part. A code never changes its meaning once released. *)

type page = {
  code : string;
  title : string;
  templates : string list list;  (* each message the code covers, cut at its holes *)
  help : string option;  (* the hint of a message that has none of its own *)
  level : string;  (* error, warning or off: of a check, the level unless cesia.toml says another *)
  name : string;  (* of a check, a name cesia.toml may use in place of its code *)
  found : string;  (* load, run, check, or several of them *)
}

let hole = "\xe2\x80\xa6"

(* Line [n] of a source, without its line end or a BOM, as Loader reads it for a message. *)
let line_text src n =
  let src = if String.starts_with ~prefix:"\xef\xbb\xbf" src then String.sub src 3 (String.length src - 3) else src in
  match if n < 1 then None else List.nth_opt (String.split_on_char '\n' src) (n - 1) with
  | Some l when String.ends_with ~suffix:"\r" l -> Some (String.sub l 0 (String.length l - 1))
  | l -> l

(* [s] cut at each [sep]. *)
let cut sep s =
  let n = String.length sep in
  let rec go from i acc =
    if i + n > String.length s then List.rev (String.sub s from (String.length s - from) :: acc)
    else if String.sub s i n = sep then go (i + n) (i + n) (String.sub s from (i - from) :: acc)
    else go from (i + 1) acc
  in
  go 0 0 []

let after prefix l = if String.starts_with ~prefix l then Some (String.sub l (String.length prefix) (String.length l - String.length prefix)) else None

let parse code src =
  let lines = List.map (fun l -> if String.ends_with ~suffix:"\r" l then String.sub l 0 (String.length l - 1) else l) (String.split_on_char '\n' src) in
  let rec head = function [] -> [] | l :: _ when String.starts_with ~prefix:"## " l -> [] | l :: rest -> l :: head rest in
  let top = head lines in
  let field k = List.find_map (after ("- " ^ k ^ ": ")) top in
  let title = match lines with l :: _ -> (match String.index_opt l ':' with Some i -> String.trim (String.sub l (i + 1) (String.length l - i - 1)) | None -> l) | [] -> "" in
  (* The messages are the lines of the first block of the head, a text block. *)
  let rec block inside = function
    | [] -> []
    | l :: rest when String.starts_with ~prefix:"```" l -> if inside then [] else block true rest
    | l :: rest -> if inside then cut hole l :: block true rest else block false rest
  in
  { code; title; templates = block false top; help = field "Help";
    level = Option.value (field "Level") ~default:(if code.[0] = 'W' then "warning" else "error");
    name = Option.value (field "Name") ~default:""; found = Option.value (field "Found") ~default:"" }

let pages = lazy (List.filter_map (fun c -> Option.map (parse c) (Embedded.page c)) Embedded.page_names)

let page code = List.find_opt (fun p -> p.code = code || (p.name <> "" && p.name = code)) (Lazy.force pages)

(* Does a message fit a template: its pieces in order, the first at its start, the last at its end, each hole one
   character or more. Gives the characters the pieces hold, the weight of the fit, so that the most precise one wins:
   Can't call …: it is not a function. over Can't … … … …. *)
let fits text parts =
  let n = String.length text in
  let rec find piece from = if from + String.length piece > n then None else if String.sub text from (String.length piece) = piece then Some from else find piece (from + 1) in
  match parts with
  | [] -> None
  | [ whole ] -> if whole = text then Some n else None
  | first :: rest ->
    let last = List.nth rest (List.length rest - 1) and middle = List.filteri (fun i _ -> i < List.length rest - 1) rest in
    let stop = n - String.length last in
    if not (String.starts_with ~prefix:first text && String.ends_with ~suffix:last text) then None
    else
      let rec go at weight = function
        | [] -> if at < stop then Some weight else None
        | piece :: more ->
          (match find piece (at + 1) with
           | Some k when k + String.length piece < stop -> go (k + String.length piece) (weight + String.length piece) more
           | _ -> None)
      in
      go (String.length first) (String.length first + String.length last) middle

(* The page of a message: those of cesia.toml (E12, W03) only fit a mark of a cesia.toml, and a mark of a cesia.toml takes
   another page only when none of those fits it, as a source folder that doesn't exist. *)
let find ?(file = "") text =
  let toml = Filename.basename file = "cesia.toml" in
  let best among =
    let best = ref (None, -1) in
    List.iter
      (fun p ->
         if among p then
           List.iter (fun parts -> match fits text parts with Some k when k > snd !best -> best := (Some p, k) | _ -> ()) p.templates)
      (Lazy.force pages);
    fst !best
  in
  let of_toml p = String.starts_with ~prefix:"E12" p.code || String.starts_with ~prefix:"W03" p.code in
  match best (fun p -> of_toml p = toml) with
  | None when toml -> best (fun p -> not (of_toml p))
  | found -> found

(* The name of [names] nearest to [name], if one is near enough to be meant: as CPython weighs it (Messages.near). *)
let near = Messages.near

let did_you_mean = Printf.sprintf "Did you mean %s?"

(* A fix: edits of the file, each from a line and column to another, columns of characters from 1, the end excluded. A
   safe one is what the message itself asks, as an import to add: cesia check --fix applies those; an editor offers all. *)
type edit = { line : int; col : int; end_line : int; end_col : int; insert : string }
type fix = { title : string; safe : bool; edits : edit list }

(* The fixes that the checks found, by file, line, column and message, until the marks take them. *)
let found_fixes : (string * int * int * string, fix) Hashtbl.t = Hashtbl.create 16

let plain text = { Messages.text; hint = None }
let hinted text hint = { Messages.text; hint = Some hint }
