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
}

let docs = ref None
let docs_loader = ref (fun () -> Error "no plugin in this program")
let docs_code () = match !docs with Some d -> Ok d | None -> Result.bind (!docs_loader ()) (fun () -> Option.to_result ~none:"it gave nothing" !docs)

let doc_native ?result name native min_args max_args =
  let code = ref None in
  let run ctx a =
    match !code with
    | Some f -> f ctx a
    | None ->
      (match Result.bind (docs_code ()) (fun d -> Option.to_result ~none:("no " ^ name) (List.assoc_opt name d.natives)) with
       | Ok f ->
         code := Some f;
         f ctx a
       | Error reason -> Runtime.fail ctx Type (Messages.docs_plugin reason))
  in
  name, Native.nat ?result native min_args max_args run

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
    "Definitions", Native.nat ~result:true "cesia.Definitions" 1 1 Docs.definitions;
    "Keywords", Native.nat "cesia.Keywords" 0 0 (fun _ _ -> texts Lexer.words);
    text "Asset" (fun _ name -> match Embedded.asset name with Some s -> Text s | None -> Missing);
    doc_native ~result:true "Uses" "cesia.Uses" 1 1;
    doc_native ~result:true "Reads" "cesia.Reads" 1 1;
    doc_native ~result:true "SameTree" "cesia.SameTree" 2 2;
    doc_native "Doc" "Doc" 1 1;
    doc_native "DocNames" "DocNames" 0 1 ]
