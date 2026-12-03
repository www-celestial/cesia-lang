(* Where the statements of a text end, as each server's lexer sees them: one statement per call, as std/sql promises on
   every backend, so that no value glued into a text by hand can carry a second one. Quotes, quoted names, comments and
   PostgreSQL's dollar quotes hide a ; from the count. *)

let ident c = match c with 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '\x80' .. '\xff' -> true | _ -> false
let blank c = c = ' ' || c = '\t' || c = '\n' || c = '\r' || c = '\x0c'

(* [scan ~mysql text]: the position of the ; that ends the first statement, if text follows it that is more than blanks
   and comments (Error), or the text of the one statement, without a final ; (Ok). *)
let one ~mysql text =
  let n = String.length text in
  let stop = ref (-1) and more = ref false in
  let rec normal k =
    if k < n then
      match text.[k] with
      | ';' when !stop < 0 -> stop := k; normal (k + 1)
      | '\'' -> quoted '\'' (mysql || (k > 0 && (text.[k - 1] = 'E' || text.[k - 1] = 'e') && (k < 2 || not (ident text.[k - 2])))) (k + 1)
      | '"' -> quoted '"' mysql (k + 1)
      | '`' when mysql -> quoted '`' false (k + 1)
      | '-' when k + 1 < n && text.[k + 1] = '-' && ((not mysql) || k + 2 >= n || blank text.[k + 2]) -> line k
      | '#' when mysql -> line k
      | '/' when k + 1 < n && text.[k + 1] = '*' -> comment 1 (k + 2)
      | '$' when (not mysql) && k + 1 < n && not (text.[k + 1] >= '0' && text.[k + 1] <= '9') && (k = 0 || not (ident text.[k - 1])) ->
        let rec tag_end j = if j < n && ident text.[j] then tag_end (j + 1) else j in
        let e = tag_end (k + 1) in
        if e < n && text.[e] = '$' then begin
          seen k;
          let tag = String.sub text k (e - k + 1) in
          match Cesia.Native.find_from text tag (e + 1) with
          | -1 -> ()
          | close -> normal (close + String.length tag)
        end
        else (seen k; normal (k + 1))
      | c -> if not (blank c) then seen k; normal (k + 1)
  and seen _ = if !stop >= 0 then more := true
  and quoted q escapes k =
    seen k;
    if k < n then
      let c = text.[k] in
      if escapes && c = '\\' && k + 1 < n then quoted q escapes (k + 2)
      else if c = q then (if k + 1 < n && text.[k + 1] = q then quoted q escapes (k + 2) else normal (k + 1))
      else quoted q escapes (k + 1)
  and line k = match String.index_from_opt text k '\n' with Some e -> normal e | None -> ()
  and comment depth k =
    if k < n then
      if k + 1 < n && text.[k] = '*' && text.[k + 1] = '/' then (if depth = 1 || mysql then normal (k + 2) else comment (depth - 1) (k + 2))
      else if (not mysql) && k + 1 < n && text.[k] = '/' && text.[k + 1] = '*' then comment (depth + 1) (k + 2)
      else comment depth (k + 1)
  in
  normal 0;
  if !more then Error !stop else Ok (if !stop >= 0 then String.sub text 0 !stop else text)
