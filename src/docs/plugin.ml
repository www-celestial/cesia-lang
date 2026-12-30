(* The plugin's entry: loaded at cesia doc, at the first call of Doc, DocNames, DocEntry, Uses, Reads, SameTree or of std/program, at the load
   of a module with annotations, by cesia check and cesia lsp, or when an error is shown, it gives the binary their code. *)
open Types

(* The code of an error as format_error shows it, " [E0201]", and its hint: its own, else a name near the one it names,
   else the help of its page. An error is shown whatever happens here. *)
let describe w ~file text hint =
  try
    if text = "" then "", hint
    else
      match Codes.find ~file text with
      | None -> "", hint
      | Some p ->
        let near () = try Option.bind w (fun w -> Suggest.hint w ~file p.code text) with _ -> None in
        " [" ^ p.code ^ "]", (match hint with Some _ -> hint | None -> (match near () with Some h -> Some h | None -> p.help))
  with _ -> "", hint

let text_or_missing = function Some s -> Text s | None -> Missing

(* cesia.Code(message, file): the code of a message, or missing; a file named cesia.toml takes the codes of its own. *)
let code ctx (a : t array) =
  let file = if Array.length a > 1 && a.(1) != Undef then Native.text_arg ctx "cesia.Code" a.(1) else "" in
  text_or_missing (Option.map (fun (p : Codes.page) -> p.code) (Codes.find ~file (Native.text_arg ctx "cesia.Code" a.(0))))

(* cesia.Explain(code): the page of a code, or of a check by its name, as docs/errors/ holds it; missing for none. *)
let explain ctx (a : t array) =
  let asked = String.trim (Native.text_arg ctx "cesia.Explain" a.(0)) in
  let asked = if String.length asked > 1 && String.for_all (fun c -> c >= '0' && c <= '9') (String.sub asked 1 (String.length asked - 1)) then String.uppercase_ascii asked else asked in
  text_or_missing (Option.bind (Codes.page asked) (fun p -> Embedded.page p.code))

let page_keys = Trie.names [| "Code"; "Title"; "Level"; "Name"; "Found"; "Help"; "Messages" |]

(* cesia.Codes(): every code, {Code, Title, Level, Name, Found, Help, Messages}, in the order of their codes. *)
let codes _ _ =
  let row (p : Codes.page) =
    Trie.record page_keys
      [| Text p.code; Text p.title; Text p.level; Text p.name; Text p.found; text_or_missing p.help;
         Tooling.texts (List.map (String.concat Codes.hole) p.templates) |]
  in
  Arrays.list (Array.of_list (List.map row (List.sort (fun (a : Codes.page) b -> compare a.code b.code) (Lazy.force Codes.pages))))

(* cesia.Near(name, names): the name of names nearest to name, if one is near enough to be meant, else missing. *)
let near ctx (a : t array) =
  let name = Native.text_arg ctx "cesia.Near" a.(0) in
  let names = match a.(1) with
    | Array x -> List.init (x.rows * x.cols) (fun k -> Native.text_arg ctx "cesia.Near" (Value.elt x k))
    | v -> Runtime.fail ctx Type (Messages.need_array "cesia.Near" (Value.describe v))
  in
  text_or_missing (Codes.near name names)

let () =
  Tooling.docs :=
    Some
      { natives =
          [ "Doc", Browse.doc; "DocNames", Browse.doc_names; "DocEntry", Browse.doc_entry; "Uses", Sources.uses; "Reads", Sources.reads;
            "SameTree", Sources.same_tree; "Collected", Program.collected;
            "Notes", Program.notes; "Params", Program.params; "Packages", Program.packages; "Definitions", Definitions.definitions;
            "Code", code; "Explain", explain; "Codes", codes; "Near", near ];
        command = Browse.command;
        wrap = Program.wrap;
        check = Lint.check;
        marks = Marks.marks;
        describe }
