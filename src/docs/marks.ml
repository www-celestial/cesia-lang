(* The marks of cesia.Check as Cesia records: each with its code, its hint (its own, else a name near the one it names,
   else the help of its page), the level cesia.toml gives a check, and its fixes. *)
open Types

let mark_keys = Trie.names [| "File"; "Line"; "Column"; "End"; "Severity"; "Message"; "Hint"; "Source"; "Code"; "Fixes" |]
let fix_keys = Trie.names [| "Title"; "Safe"; "Edits" |]
let edit_keys = Trie.names [| "Line"; "Column"; "EndLine"; "EndColumn"; "Text" |]

(* The columns of the word at a position, which a mark underlines, the second one excluded: a name with its dots, a number,
   a text; a dot takes the names around it, as sys.Read; else one character. *)
let span src line col =
  match Codes.line_text src line with
  | None -> col, col + 1
  | Some l ->
    let n = String.length l in
    let rec byte i c = if c >= col || i >= n then i else byte (skip (i + 1)) (c + 1)
    and skip i = if i < n && Char.code l.[i] land 0xC0 = 0x80 then skip (i + 1) else i in
    let i = byte 0 1 in
    let name c = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c = '_' || c >= '\128' in
    let rec over j = if j < n && (name l.[j] || (l.[j] = '.' && j + 1 < n && name l.[j + 1])) then over (j + 1) else j in
    let rec quoted j = if j >= n then n else if l.[j] = '\\' then quoted (j + 2) else if l.[j] = '"' then j + 1 else quoted (j + 1) in
    let rec back j = if j > 0 && (name l.[j - 1] || (l.[j - 1] = '.' && j > 1 && name l.[j - 2])) then back (j - 1) else j in
    let start = if i < n && i > 0 && l.[i] = '.' && name l.[i - 1] then back i else i in
    let stop =
      if i >= n then i + 1
      else match l.[i] with
        | '"' -> quoted (i + 1)
        | '.' when i + 1 < n && name l.[i + 1] -> over (i + 1)
        | c when name c -> over i
        | _ -> i + 1
    in
    let first = col - Native.points_between l start i in
    first, col + Native.points_between l i (min stop n) + (if stop > n then 1 else 0)

(* The levels that the [check] table of a project's cesia.toml gives, by code, and what is wrong in it, each a line and
   a message: a code or a name no page has, a level that isn't error, warning or off, an error of the language. *)
let levels_of =
  let seen = Hashtbl.create 4 in
  fun root ->
    match Hashtbl.find_opt seen root with
    | Some x -> x
    | None ->
      let file = Filename.concat root "cesia.toml" in
      let x =
        match Toml.parse (In_channel.with_open_bin file In_channel.input_all) with
        | exception Sys_error _ -> [], []
        | Error _ -> [], []
        | Ok tables ->
          let entries = List.concat_map (fun (t : Toml.table) -> if t.path = [ "check" ] then t.entries else []) tables in
          let known = List.concat_map (fun (p : Codes.page) -> if p.name = "" then [ p.code ] else [ p.code; p.name ]) (Lazy.force Codes.pages) in
          List.fold_left
            (fun (levels, wrong) (e : Toml.entry) ->
               let level = match e.value with Toml.Text s -> s | _ -> "" in
               match Codes.page e.key with
               | None ->
                 let near = Option.map (fun n -> " " ^ Codes.did_you_mean n) (Codes.near e.key known) in
                 levels, (e.line, Printf.sprintf "[check] has no code or name \"%s\".%s" e.key (Option.value near ~default:"")) :: wrong
               | Some p when not (List.mem level [ "error"; "warning"; "off" ]) ->
                 levels, (e.line, Printf.sprintf "[check]: the level of %s is error, warning or off, not \"%s\"." e.key level) :: wrong
               | Some p when not (String.starts_with ~prefix:"check" p.found || String.ends_with ~suffix:"check" p.found) ->
                 levels, (e.line, Printf.sprintf "[check]: %s is an error of the language: its level can't change." e.key) :: wrong
               | Some p -> (p.code, level) :: levels, wrong)
            ([], []) entries
      in
      Hashtbl.replace seen root x;
      x

(* A check left off on a line by a comment there or on the line above: (* allow W0102 *), or its name. *)
let allowed src line (p : Codes.page) =
  let says l =
    match Codes.cut "(* allow " l with
    | _ :: rest -> List.exists (fun r -> let words = String.split_on_char ' ' (List.hd (Codes.cut "*)" r)) in List.mem p.code words || (p.name <> "" && List.mem p.name words)) rest
    | [] -> false
  in
  List.exists (fun k -> match Codes.line_text src k with Some l -> says l | None -> false) [ line; line - 1 ]

let edit (e : Codes.edit) = Trie.record edit_keys [| Int e.line; Int e.col; Int e.end_line; Int e.end_col; Text e.insert |]
let fix_value (f : Codes.fix) = Trie.record fix_keys [| Text f.title; Value.of_bool f.safe; Arrays.list (Array.of_list (List.map edit f.edits)) |]

(* The line where a use goes: after the last use of the top of the file, else the first line. *)
let use_line src =
  let lines = String.split_on_char '\n' src in
  let rec go k last = function
    | l :: rest when String.starts_with ~prefix:"use " l -> go (k + 1) k rest
    | l :: rest when String.trim l = "" || String.starts_with ~prefix:"(*" (String.trim l) || String.starts_with ~prefix:" " l -> go (k + 1) last rest
    | _ -> last
  in
  go 1 0 lines + 1

let insert_use src upath = { Codes.line = use_line src; col = 1; end_line = use_line src; end_col = 1; insert = "use " ^ upath ^ "\n" }

let scan = Suggest.scan

(* The fixes of a mark that its message tells: the use to write, the name meant, the space to take out, the ! to add. *)
let fixes_of src ~line ~col ~stop code text hint =
  let at insert = { Codes.line; col; end_line = line; end_col = stop; insert } in
  let named = match hint with Some h -> scan h "Did you mean %s@?" Fun.id | None -> None in
  let package = match hint with Some h -> scan h "%s is a package of std/: write use std/%s@ first." (fun _ p -> p) | None -> None in
  let in_std = match hint with Some h -> scan h "Did you mean %s@.%s@? Write use std/%s@ first." (fun p n _ -> p, n) | None -> None in
  match code with
  | "E0202" ->
    (match scan text "%s is in std/%s@: write use std/%s and %s." (fun name p _ _ -> name, p) with
     | Some (name, p) -> [ { Codes.title = Printf.sprintf "Write use std/%s and %s.%s" p p name; safe = true; edits = [ insert_use src ("std/" ^ p); at (p ^ "." ^ name) ] } ]
     | None -> [])
  | "E0201" when package <> None ->
    let p = Option.get package in
    [ { Codes.title = "Write use std/" ^ p; safe = true; edits = [ insert_use src ("std/" ^ p) ] } ]
  | "E0201" when in_std <> None ->
    let p, n = Option.get in_std in
    [ { Codes.title = Printf.sprintf "Write use std/%s and %s.%s" p p n; safe = false; edits = [ insert_use src ("std/" ^ p); at (p ^ "." ^ n) ] } ]
  | "E0117" ->
    (match Codes.line_text src line with
     | Some l ->
       let b = ref 0 and c = ref 1 in
       while !c < col && !b < String.length l do
         incr b;
         while !b < String.length l && Char.code l.[!b] land 0xC0 = 0x80 do incr b done;
         incr c
       done;
       let k = ref !b in
       while !k > 0 && (l.[!k - 1] = ' ' || l.[!k - 1] = '\t') do decr k done;
       let spaces = !b - !k in
       if spaces > 0 then [ { Codes.title = "Take out the space"; safe = true; edits = [ { Codes.line; col = col - spaces; end_line = line; end_col = col; insert = "" } ] } ]
       else []
     | None -> [])
  | "W0203" ->
    (match scan text "%s@ can give an Err, which %s@ doesn't say: write %s@!." (fun _ t _ -> t) with
     | Some t -> [ { Codes.title = "Write " ^ t ^ "!"; safe = true; edits = [ { Codes.line; col = col + Native.code_points t; end_line = line; end_col = col + Native.code_points t; insert = "!" } ] } ]
     | None -> [])
  | "W0202" -> [ { Codes.title = "Drop it on purpose: _ ="; safe = false; edits = [ { Codes.line; col; end_line = line; end_col = col; insert = "_ = " } ] } ]
  | _ ->
    (match named with
     | Some n when not (String.contains n ' ') -> [ { Codes.title = "Write " ^ n; safe = false; edits = [ at n ] } ]
     | _ -> [])

(* The path of a project's cesia.toml as the marks show it: from the current folder when it is inside. *)
let shown_toml root = if root = Sys.getcwd () then "cesia.toml" else Filename.concat root "cesia.toml"

(* Deno and the principle of least privilege: an allow of cesia.toml that gives a whole kind of permission. *)
let wide_permissions root =
  let file = Filename.concat root "cesia.toml" in
  match Toml.parse (In_channel.with_open_bin file In_channel.input_all) with
  | exception Sys_error _ -> []
  | Error _ -> []
  | Ok tables ->
    let what = [ "all", "every permission", "read=data, net=:8080, exec=git";
                 "read", "every file of the machine", "read=data";
                 "write", "every file of the machine", "write=data";
                 "net", "every host and port", "net=:8080 or net=example.com";
                 "exec", "every program", "exec=git";
                 "env", "every variable of the environment", "env=HOME";
                 "ffi", "every C library", "ffi=sqlite3" ] in
    List.concat_map
      (fun (t : Toml.table) ->
         List.concat_map
           (fun (e : Toml.entry) ->
              match e.key, e.value with
              | "allow", Toml.Texts items ->
                List.filter_map
                  (fun item ->
                     Option.map (fun (_, gives, narrow) ->
                         e.line, Codes.hinted (Printf.sprintf "The permission \"%s\" gives %s." item gives) (Printf.sprintf "Name what the program needs: %s." narrow))
                       (List.find_opt (fun (k, _, _) -> k = item) what))
                  items
              | _ -> [])
           t.entries)
      tables

let marks w ~text (sorted : (string * Pos.t * bool * Messages.t) list) =
  let roots = Hashtbl.create 4 in
  let record (file, pos, warning, (m : Messages.t)) =
    let line = Pos.line pos in
    let src = text file in
    let col, stop = span src line (Pos.col pos) in
    let page = Codes.find ~file m.text in
    let code = match page with Some p -> p.code | None -> "" in
    let hint = match m.hint with Some _ -> m.hint | None -> (match Suggest.hint w ~file code m.text with Some h -> Some h | None -> Option.bind page (fun p -> p.help)) in
    let root = Package.root_of file in
    Hashtbl.replace roots root ();
    let severity =
      match page with
      | Some p when String.starts_with ~prefix:"check" p.found || String.ends_with ~suffix:"check" p.found ->
        if allowed src line p then "off"
        else (match List.assoc_opt p.code (fst (levels_of root)) with Some l -> l | None -> if p.code.[0] = 'W' then p.level else if warning then "warning" else "error")
      | _ -> if warning then "warning" else "error"
    in
    let found = match Hashtbl.find_opt Codes.found_fixes (file, line, Pos.col pos, m.text) with Some f -> [ f ] | None -> [] in
    let fixes = found @ (try fixes_of src ~line ~col ~stop code m.text hint with Invalid_argument _ | Not_found -> []) in
    if severity = "off" then None
    else
      Some (Trie.record mark_keys
              [| Text file; Int line; Int col; Int stop; Text severity; Text m.text; (match hint with Some h -> Text h | None -> Missing);
                 Text (Option.value (Codes.line_text src line) ~default:""); Text code; Arrays.list (Array.of_list (List.map fix_value fixes)) |])
  in
  let found = List.filter_map record sorted in
  Hashtbl.reset Codes.found_fixes;
  (* cesia check at the root of a project checks its cesia.toml too: its [check] and the permissions it gives, whether
     its code has marks or not. *)
  Hashtbl.replace roots (Sys.getcwd ()) ();
  let toml =
    Hashtbl.fold
      (fun root () acc ->
         if root <> Sys.getcwd () || not (Sys.file_exists (Filename.concat root "cesia.toml")) then acc
         else
           let file = shown_toml root in
           let src = try In_channel.with_open_bin (Filename.concat root "cesia.toml") In_channel.input_all with Sys_error _ -> "" in
           let wrong = List.map (fun (line, text) -> line, false, Codes.plain text) (snd (levels_of root)) in
           let wide = List.map (fun (line, m) -> line, true, m) (wide_permissions root) in
           acc @ List.filter_map (fun (line, warning, (m : Messages.t)) ->
               let page = Codes.find ~file m.text in
               let code = match page with Some p -> p.code | None -> "" in
               let severity = match page with
                 | Some p when p.code.[0] = 'W' -> (match List.assoc_opt p.code (fst (levels_of root)) with Some l -> l | None -> p.level)
                 | _ -> if warning then "warning" else "error"
               in
               if severity = "off" then None
               else
                 let l = Option.value (Codes.line_text src line) ~default:"" in
                 Some (Trie.record mark_keys
                         [| Text file; Int line; Int 1; Int (1 + Native.code_points l); Text severity; Text m.text;
                            (match m.hint with Some h -> Text h | None -> Option.fold ~none:Missing ~some:(fun h -> Text h) (Option.bind page (fun p -> p.help)));
                            Text l; Text code; Arrays.list [||] |]))
             (List.sort compare (wrong @ wide)))
      roots []
  in
  Arrays.list (Array.of_list (found @ toml))
