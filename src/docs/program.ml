(* std/program: the program that runs, read-only, as annotations need it. Each label @S(args) is a hidden function that
   the parser writes, #@S@def;kind;part;line, () -> S(args) (Parser.noted): this module finds them in the modules, makes
   them at the first question, and calls S's Collect on each. Java reads its annotations by reflection and Spring finds
   them by scanning the class path at start (spring-framework, ClassPathScanningCandidateComponentProvider); here the
   modules are the program's own uses, so nothing is scanned, and nothing runs before a program asks. *)
open Types

type label = { m : int; cell : t; def : string; kind : string; part : string; line : int }

(* The cells of a module, loaded first when its package waits (Loader.prepare_files). *)
let cells w m =
  Option.iter (fun (l : later) -> l.force ()) (Hashtbl.find_opt w.waiting m);
  w.modules.(m).cells

(* The name of an annotation as its labels' hidden names end: S of #@S@ or #@x~S@. *)
let named text = match String.rindex_opt text '~' with Some i -> String.sub text (i + 1) (String.length text - i - 1) | None -> text

(* The labels of a module whose annotation is named [only] (any when ""), by line. *)
let labels ?(only = "") w m =
  let found =
    List.filter_map
      (fun (n, k) ->
         match String.split_on_char '@' n with
         | [ "#"; s; key ] when only = "" || String.equal (named s) only ->
           (match String.split_on_char ';' key with
            | [ def; kind; part; line ] -> Some (k, def, kind, part, int_of_string line)
            | _ -> None)
         | _ -> None)
      w.modules.(m).mnames
  in
  if found = [] then []
  else
    let cells = cells w m in
    List.sort (fun a b -> compare a.line b.line)
      (List.map (fun (k, def, kind, part, line) -> { m; cell = cells.(k); def; kind; part; line }) found)

(* The cell of the annotation that a label names: its call's head, as the resolver bound it. *)
let head (l : label) =
  match l.cell with
  | Fun { proto; _ } ->
    let body = Lazy.force proto.func.body in
    (match body.(Array.length body - 1).e with
     | Return { rvalue = Some { e = Call { callee = { e = Var { b = Cell { m; k; _ }; _ }; _ }; _ }; _ }; _ } -> Some (m, k)
     | _ -> None)
  | _ -> None

let same a b = match a, b with Fun { proto = p; _ }, Fun { proto = q; _ } -> p == q | _ -> a == b

(* The name of cell [k] of module [m]. *)
let name_of w m k = List.find_map (fun (n, j) -> if j = k then Some n else None) w.modules.(m).mnames

(* A static method of the struct whose constructor is the cell [k] of module [m], as S:Collect: its function, if any. *)
let static w m k meth =
  match name_of w m k with
  | Some s when List.exists (fun (n, _) -> String.equal n (s ^ ":" ^ meth)) w.modules.(m).mnames ->
    Option.map (fun j -> (cells w m).(j)) (List.assoc_opt (s ^ ":" ^ meth) w.modules.(m).mnames)
  | _ -> None

(* The path of a module's package as a use names it: src/invoices for src/invoices/invoices.ce, a file alone without .ce. *)
let package w m =
  let md = w.modules.(w.modules.(m).host) in
  let files = Array.length (Array.of_list (List.filter (fun k -> w.modules.(k).path <> "") (Array.to_list md.package))) in
  let dir = Filename.dirname md.path in
  if files > 1 || Filename.basename dir = Filename.remove_extension (Filename.basename md.path) then dir
  else Filename.remove_extension md.path

let entry_keys = Trie.names [| "Name"; "Kind"; "Part"; "Of"; "Value"; "Annotation"; "Package"; "File"; "Line" |]

(* The definition a label is on: the function or the value; the function or the struct for a parameter or a field. *)
let defined w (l : label) =
  let md = w.modules.(l.m) in
  match List.assoc_opt l.def md.mnames with Some k -> md.cells.(k) | None -> Missing

(* What a label says, as program.Collected gives it without a Collect: what it is on, and the label itself. *)
let entry w (l : label) s value =
  Trie.record entry_keys
    [| Text l.def; Text l.kind; (if l.part = "" then Missing else Text l.part); defined w l; value; s;
       Text (package w l.m); Text w.modules.(l.m).path; Int l.line |]

(* What an annotation's code says when it can't run, here since nothing but this plugin runs it. *)
let collect_stopped s long =
  Messages.plain (s ^ if long then ".Collect ran too long: it has 10,000,000 steps." else ".Collect runs offline: no file, network, process or environment.")
let wrap_target s kind =
  Messages.plain (Printf.sprintf "%s has a Wrap, which replaces the function under its label: @%s goes above a defn, not on a %s." s s kind)

(* Runs [f] in a frame of its own, with no permission and at most 10,000,000 steps: what an annotation runs (its
   Collect, its Wrap) is the same on every machine and can't hang a start, as the macros of the 2026-11-07 design. *)
let offline ctx s f =
  let w = ctx.w in
  let steps = w.steps_left and was = !Runtime.offline in
  let start = min steps 10_000_000 in
  w.steps_left <- start;
  Runtime.offline := true;
  let restore () =
    Runtime.offline := was;
    w.steps_left <- (if steps = max_int then max_int else steps - (start - w.steps_left))
  in
  match f (Runtime.create_ctx ~stack:64 w) with
  | v -> restore (); v
  | exception Value.Limit { what = "steps"; _ } -> restore (); Runtime.fail ctx Type (collect_stopped s true)
  | exception Value.Kerr { kind = Permission; _ } -> restore (); Runtime.fail ctx Permission (collect_stopped s false)
  | exception e -> restore (); raise e

(* Calls a function in a frame of its own, with as many of [args] as it has parameters. *)
let call c f args =
  let n = match f with Fun { proto; _ } -> min (Array.length args) (Array.length proto.func.params) | _ -> Array.length args in
  Compile.call_value c ~base:2 f (Array.sub args 0 n)

(* The annotation of a function value, or the error that says what it is. *)
let annotation ctx = function
  | Fun { proto; _ } when Resolve.struct_fields proto.func <> None -> proto.func.fname
  | v -> Runtime.fail ctx Type (Messages.expected "an annotation" (Value.describe v))

(* Each label of the program, in the order of load, then of lines, with the cell of its annotation; [only] as [labels]. *)
let every ?only w f =
  let m = ref 0 in
  while !m < Array.length w.modules do
    List.iter (fun l -> Option.iter (fun (hm, hk) -> f l hm hk) (head l)) (labels ?only w !m);
    incr m
  done

(* What program.Collected made for each annotation, until a reload or a file more (a test run loads its files one by one). *)
let kept : (t * (int * int) * t) list ref = ref []

(* program.Collected(S): S's Collect on each label of S, in the order of load, then of lines; made once. *)
let collected ctx (a : t array) =
  let w = ctx.w and s = a.(0) in
  let now = (w.reloads, Array.length w.modules) in
  match List.find_opt (fun (s', r, _) -> same s s' && r = now) !kept with
  | Some (_, _, l) -> l
  | None ->
    let only = annotation ctx s and out = ref [] in
    every ~only w (fun l hm hk ->
        if (not (Hashtbl.mem w.waiting hm)) && same w.modules.(hm).cells.(hk) s then begin
          let value = Compile.call_back ctx l.cell [||] in
          let e = entry w l s value in
          out :=
            (match static w hm hk "Collect" with
             | Some f -> offline ctx only (fun c -> call c f [| value; defined w l; e |])
             | None -> e)
            :: !out
        end);
    let l = Arrays.list (Array.of_list (List.rev !out)) in
    kept := (s, now, l) :: List.filter (fun (s', _, _) -> not (same s s')) !kept;
    l

(* program.Notes(d): the labels on a function or a struct, its parameters or its fields included, in their order. *)
let notes ctx (a : t array) =
  let w = ctx.w and out = ref [] in
  every w (fun l hm hk -> if same (defined w l) a.(0) then out := entry w l (cells w hm).(hk) (Compile.call_back ctx l.cell [||]) :: !out);
  Arrays.list (Array.of_list (List.rev !out))

let param_keys = Trie.names [| "Name"; "Type"; "Default" |]

(* program.Params(f): the parameters of a function, or the fields of a struct, each {Name, Type, Default}; [] for a native. *)
let params _ (a : t array) =
  let one (p : Ast.param) =
    let ty = Option.map (fun (t : Ast.ptype) -> Text (Option.fold ~none:"" ~some:(fun a -> a ^ ".") t.tpkg ^ t.tname)) p.ptype in
    Trie.record param_keys [| Text p.pname; Option.value ty ~default:Missing; Value.of_bool (p.default <> None) |]
  in
  match a.(0) with
  | Fun { proto; _ } -> Arrays.list (Array.map one proto.func.params)
  | _ -> Arrays.list [||]

let package_keys = Trie.names [| "Path"; "Files" |]

(* program.Packages(): the packages loaded, in the order of load, each {Path, Files}. *)
let packages ctx _ =
  let w = ctx.w in
  let firsts = List.filter (fun m -> w.modules.(m).host = m && w.modules.(m).path <> "") (List.init (Array.length w.modules) Fun.id) in
  let files m = List.filter_map (fun k -> let p = w.modules.(k).path in if p = "" then None else Some (Text p)) (Array.to_list w.modules.(m).package) in
  Arrays.list (Array.of_list (List.map (fun m -> Trie.record package_keys [| Text (package w m); Arrays.list (Array.of_list (files m)) |]) firsts))

(* At load, before the module runs: each function a label of an annotation that has a Wrap is on becomes what that Wrap
   gives, the label nearest to the definition first, as Python applies decorators (PEP 318). A Wrap replaces a function:
   its label on anything else stops the load there, as a wrapper left out (a check of rights, of input) would change what
   the program does without a word. *)
let wrap w m =
  let ctx = Runtime.create_ctx ~stack:64 w in
  List.iter
    (fun l ->
       match head l with
       | Some (hm, hk) ->
         let s = Option.value (name_of w hm hk) ~default:"" in
         (match static w hm hk "Wrap", List.assoc_opt l.def w.modules.(m).mnames with
          | Some f, Some k when l.kind = "defn" ->
            let md = w.modules.(m) in
            let value = call ctx l.cell [||] in
            md.cells.(k) <- offline ctx s (fun c -> call c f [| value; md.cells.(k) |]);
            md.stable.(k) <- false
          | Some _, _ ->
            let { Messages.text; hint } = wrap_target s l.kind in
            raise (Pos.Load_error { file = w.modules.(m).path; pos = Pos.make l.line 1; kind = "load"; text; hint })
          | None, _ -> ())
       | None -> ())
    (List.rev (labels w m))
