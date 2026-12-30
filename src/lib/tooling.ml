open Types

let texts items = Arrays.list (Array.of_list (List.map (fun s -> Text s) items))
let record (_ : world) names fields = Trie.record (Trie.names names) fields
let records w names rows = Arrays.list (Array.of_list (List.map (record w names) rows))
let refused w line message = Value.err w (record w [| "Line"; "Message" |] [| Int line; Text message |])

let value = function
  | Toml.Text s -> Text s
  | Texts l -> texts l
  | Flag b -> Value.of_bool b

let toml ctx a =
  let w = ctx.w in
  match Toml.parse (Native.text_arg ctx "cesia.Toml" a.(0)) with
  | Error (line, reason) -> refused w line reason
  | Ok tables ->
    let entry (e : Toml.entry) = [| Text e.key; value e.value; Int e.line |] in
    let table (t : Toml.table) =
      [| texts t.path; Int t.start; records w [| "Key"; "Value"; "Line" |] (List.map entry t.entries) |]
    in
    Value.ok w (records w [| "Path"; "Line"; "Entries" |] (List.map table tables))

(* The documentation, and the readings of a source that tools ask for, Uses, Reads and SameTree: their code is in the plugin
   cesia_docs.cmxs (src/docs/), loaded by cesia doc or the first call of one of its natives, so that a program's start never
   pays for it. Each native finds its code once. *)
type docs = {
  natives : (string * (ctx -> t array -> t)) list;
  command : home:(string -> string option) -> world -> string list -> int;
  wrap : world -> int -> unit;
  (* cesia check: the checks of the files prepared, each (path, host, code), then the marks found as Cesia records. *)
  check : world -> (string * int * Ast.func) list -> (string -> Pos.t -> bool -> Messages.t -> unit) -> unit;
  marks : world -> text:(string -> string) -> (string * Pos.t * bool * Messages.t) list -> t;
  (* The code of an error, " [E0201]", and its hint, else the help of its page; a world gives did-you-mean its names. *)
  describe : world option -> file:string -> string -> string option -> string * string option;
}

let docs = ref None
let docs_loader = ref (fun () -> Error "no plugin in this program")
let docs_code () = match !docs with Some d -> Ok d | None -> Result.bind (!docs_loader ()) (fun () -> Option.to_result ~none:"it gave nothing" !docs)
let docs_or_fail ctx = match docs_code () with Ok d -> d | Error reason -> Runtime.fail ctx Type (Messages.docs_plugin reason)

let doc_native ?result name native min_args max_args =
  let code = ref None in
  let run ctx a =
    match !code with
    | Some f -> f ctx a
    | None ->
      let f = Option.value (List.assoc_opt name (docs_or_fail ctx).natives) ~default:(fun ctx _ -> Runtime.fail ctx Type (Messages.docs_plugin ("no " ^ name))) in
      code := Some f;
      f ctx a
  in
  name, Native.nat ?result native min_args max_args run

(* At load, a module with labels (Parser.noted) has the plugin wrap what they are on; without it, the load stops at one. *)
let labelled w m =
  match List.find_opt (fun (n, _) -> String.starts_with ~prefix:"#@" n) w.modules.(m).mnames with
  | Some (n, _) -> (match docs_code () with Ok d -> d.wrap w m | Error r -> Scanf.sscanf n "#@%[^@]@%_[^;];%_[^;];%_[^;];%d" (fun s l ->
      let { Messages.text; hint } = Messages.docs_plugin (r ^ ", and the label @" ^ String.map (function '~' -> '.' | c -> c) s ^ " needs it") in
      raise (Pos.Load_error { file = w.modules.(m).path; pos = Pos.make l 1; kind = "load"; text; hint })))
  | None -> ()

(* std/program, the loaded program, read-only: its code is in the documentation's plugin. *)
let program = List.map (fun (n, most) -> doc_native n ("program." ^ n) (min most 1) most) [ "Collected", 1; "Notes", 1; "Params", 1; "Packages", 0 ]

let natives ~libraries =
  let text name f = name, Native.nat ("cesia." ^ name) 1 1 (fun ctx a -> f ctx (Native.text_arg ctx ("cesia." ^ name) a.(0))) in
  [ "Version", Native.nat "cesia.Version" 0 0 (fun _ _ -> Text Version.number);
    "IsDev", Native.nat "cesia.IsDev" 0 0 (fun _ _ -> Value.of_bool Version.dev);
    "Binary", Native.nat "cesia.Binary" 0 0 (fun _ _ -> Text Sys.executable_name);
    text "Fingerprint" (fun _ src -> Text (Package.fingerprint src));
    "Compare",
    Native.nat "cesia.Compare" 2 2 (fun ctx a ->
        Int (Version.compare (Native.text_arg ctx "cesia.Compare" a.(0)) (Native.text_arg ctx "cesia.Compare" a.(1))));
    text "IsVersion" (fun _ v -> Value.of_bool (Version.valid v));
    "Libraries",
    Native.nat "cesia.Libraries" 0 0 (fun ctx _ ->
        records ctx.w [| "Name"; "Source" |] (List.map (fun (name, src) -> [| Text name; Text src |]) (libraries ())));
    "Toml", Native.nat ~result:true "cesia.Toml" 1 1 toml;
    doc_native "DocEntry" "cesia.DocEntry" 1 1;
    doc_native ~result:true "Definitions" "cesia.Definitions" 1 1;
    "Keywords", Native.nat "cesia.Keywords" 0 0 (fun _ _ -> texts Lexer.words);
    text "Asset" (fun _ name -> match Embedded.asset name with Some s -> Text s | None -> Missing);
    doc_native ~result:true "Uses" "cesia.Uses" 1 1;
    doc_native ~result:true "Reads" "cesia.Reads" 1 1;
    doc_native ~result:true "SameTree" "cesia.SameTree" 2 2;
    doc_native "Doc" "Doc" 1 1;
    doc_native "DocNames" "DocNames" 0 1 ]
  @ List.map (fun (n, most) -> doc_native n ("cesia." ^ n) (min most 1) most) [ "Code", 2; "Explain", 1; "Codes", 0; "Near", 2 ]
