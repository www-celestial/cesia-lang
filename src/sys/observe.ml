(* What a running server tells of itself: std/log, a JSON object per line, and std/metrics, counters and histograms that
   a scrape reads in the text format of Prometheus. Both in OCaml: a line or a count costs a microsecond, not a call
   through Cesia for each part. *)
open Cesia
open Types

(* The time in UTC, to the millisecond, as ISO 8601 writes it. The part up to the second is written once a second: a
   server writes many lines in each. *)
let second = ref (-1) and upto = ref ""

let stamp now =
  let whole = int_of_float now in
  if whole <> !second then begin
    let t = Unix.gmtime (Float.of_int whole) in
    second := whole;
    upto := Printf.sprintf "%04d-%02d-%02dT%02d:%02d:%02d." (t.tm_year + 1900) (t.tm_mon + 1) t.tm_mday t.tm_hour t.tm_min t.tm_sec
  end;
  let ms = int_of_float ((now -. Float.of_int whole) *. 1000.) in
  Printf.sprintf "%s%03dZ" !upto (min ms 999)

(* std/otel's hooks, each for the world that set it: a function given each line of std/log, and one given each call of a
   native engine (Cepheus) made by a fiber whose context is a span. *)
let log_hook = ref None and engine_hook = ref None

(* The ids of the fiber's context as a line writes them: those of a span of std/otel, or of a traceparent. *)
let ids ctx =
  let pick name = match Dict.get ctx "log" (Text name) ctx.local with Some (Text t) -> t | _ -> "" in
  match ctx.local with
  | Dict _ -> Printf.sprintf ",\"trace_id\":\"%s\",\"span_id\":\"%s\"" (pick "TraceId") (pick "SpanId")
  | Text t when String.length t = 55 -> Printf.sprintf ",\"trace_id\":\"%s\",\"span_id\":\"%s\"" (String.sub t 3 32) (String.sub t 36 16)
  | _ -> ""

(* One line on the standard output, which keeps its order with io.Print: {"time", "level", "message"}, then the ids of
   the fiber's trace, then the fields of a struct or a dictionary. *)
let line level ctx (a : t array) =
  let w = ctx.w in
  let message = Native.text_arg ctx level a.(0) in
  let fields = match if Array.length a > 1 then a.(1) else Undef with
    | Undef | Missing -> ""
    | (Dict _ | Struct _) as v ->
      let s = Json.text ctx v in
      if String.length s <= 2 then "" else "," ^ String.sub s 1 (String.length s - 2)
    | v -> Runtime.fail ctx Type (Messages.log_fields (Value.describe v))
  in
  Printf.bprintf w.out "{\"time\":\"%s\",\"level\":\"%s\",\"message\":%s%s%s}\n" (stamp (Unix.gettimeofday ())) level
    (Json.text ctx (Text message)) (ids ctx) fields;
  if Buffer.length w.out > 65536 then Runtime.flush_out w;
  (match !log_hook with Some (hw, hook) when hw == w -> ignore (Compile.call_back ctx hook [| Text level; Text message; (if Array.length a > 1 then a.(1) else Missing) |]) | _ -> ());
  Missing

let log_natives =
  List.map
    (fun (name, level) -> name, Native.nat ~params:[| "message"; "fields" |] name 1 2 (line level))
    [ "Info", "info"; "Warn", "warn"; "Error", "error" ]

(* The buckets of a histogram, in seconds: those of Prometheus's own clients, from 5 ms to 10 s. *)
let buckets = [| 0.005; 0.01; 0.025; 0.05; 0.1; 0.25; 0.5; 1.; 2.5; 5.; 10. |]

(* A series, and its first cell in the memory that the workers of a server share (-1 outside them). *)
type series =
  | Count of float ref * int
  | Spread of { counts : int array; mutable sum : float; mutable n : int; cell : int }

type cells = { series : int -> string -> int; bump : int -> float -> unit; scrape : unit -> (string * string * int * float array) list }

type family = { kind : string; series : (string, series) Hashtbl.t; mutable order : string list; mutable most : int }

let valid first rest s =
  s <> "" && first s.[0] && String.for_all rest s

let letter c = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c = '_'
let digit c = c >= '0' && c <= '9'

(* The labels of a series as Prometheus writes them, {method="GET",status="200"}, from a struct or a dictionary. *)
let labels ctx (v : t) =
  let pairs = match v with
    | Undef | Missing -> []
    | Dict _ ->
      let o = Value.items v in
      List.init (Array.length o / 2) (fun k -> Value.text_of ctx o.(2 * k), o.((2 * k) + 1))
    | Struct { shape; fields; _ } -> List.init (Trie.nvals fields) (fun k -> shape.names.(k), Trie.vget fields k)
    | v -> Runtime.fail ctx Type (Messages.metric_labels (Value.describe v))
  in
  let escape s =
    if not (String.exists (fun c -> c = '\\' || c = '"' || c = '\n') s) then s
    else String.concat "" (List.map (function '\\' -> "\\\\" | '"' -> "\\\"" | '\n' -> "\\n" | c -> String.make 1 c) (List.of_seq (String.to_seq s)))
  in
  let one (k, x) =
    if not (valid letter (fun c -> letter c || digit c) k) then Runtime.fail ctx Type (Messages.metric_name k);
    String.concat "" [ k; "=\""; escape (Value.text_of ctx x); "\"" ]
  in
  String.concat "," (List.map one pairs)

let natives ?(shared = lazy None) () =
  let families : (string, family) Hashtbl.t = Hashtbl.create 16 and order = ref [] and limits = Hashtbl.create 4 in
  (* in a worker of cesia run --workers, each count is also added in the workers' shared memory, and a scrape gives
     the sums of every worker *)
  let cell kind name key = match Lazy.force shared with Some (m : cells) -> m.series (if kind = "counter" then 1 else 2) (name ^ "\000" ^ key) | None -> -1 in
  let bump c x = if c >= 0 then Option.iter (fun m -> m.bump c x) (Lazy.force shared) in
  (* The series of the last calls, by their kind and name (the same texts) and labels (the same keys, the same plain values):
     a route gives the same labels at each request, whose text and two lookups took a microsecond. *)
  let recent = ref [] in
  let plain = function Text _ | Int _ | Float _ | True | False | Missing -> true | _ -> false in
  let rec series ctx kind (a : t array) make =
    match if Array.length a > 2 then a.(2) else Undef with
    | Dict { keys; vals = V d; _ } when Array.for_all plain d -> seen ctx kind a make keys d
    | Undef | Missing -> seen ctx kind a make Trie.no_keys [||]
    | _ -> find ctx kind a make
  and seen ctx kind a make keys d =
    let same (k, n, ks, vs, _) = k == kind && n == a.(0) && ks == keys && Array.length vs = Array.length d && Array.for_all2 ( == ) vs d in
    match List.find_opt same !recent with
    | Some (_, _, _, _, s) -> s
    | None ->
      let s = find ctx kind a make in
      recent := (kind, a.(0), keys, Array.copy d, s) :: List.filteri (fun i _ -> i < 15) !recent;
      s
  and find ctx kind (a : t array) make =
    let name = Native.text_arg ctx "metrics" a.(0) in
    if not (valid (fun c -> letter c || c = ':') (fun c -> letter c || digit c || c = ':') name) then
      Runtime.fail ctx Type (Messages.metric_name name);
    let f =
      match Hashtbl.find_opt families name with
      | Some f when f.kind = kind -> f
      | Some f -> Runtime.fail ctx Type (Messages.metric_kind name f.kind)
      | None ->
        let f = { kind; series = Hashtbl.create 4; order = []; most = Option.value (Hashtbl.find_opt limits name) ~default:max_int } in
        Hashtbl.replace families name f;
        order := name :: !order;
        f
    in
    let key = labels ctx (if Array.length a > 2 then a.(2) else Undef) in
    (* past the limit that metrics.Limit set, the other series count in one, as OpenTelemetry's SDKs do *)
    let key = if Hashtbl.length f.series >= f.most && not (Hashtbl.mem f.series key) then "otel_metric_overflow=\"true\"" else key in
    match Hashtbl.find_opt f.series key with
    | Some s -> s
    | None ->
      let s = make (cell kind name key) in
      Hashtbl.replace f.series key s;
      f.order <- key :: f.order;
      s
  in
  let amount ctx name (v : t) =
    match v with
    | Int i -> Float.of_int i
    | Float x when Float.is_finite x -> x
    | v -> Runtime.fail ctx Type (Messages.need_number name (Value.describe v))
  in
  let add ctx (a : t array) =
    let n = if Array.length a > 1 && a.(1) <> Undef then amount ctx "metrics.Add" a.(1) else 1. in
    if n < 0. then Runtime.fail ctx Type (Messages.metric_negative n);
    (match series ctx "counter" a (fun c -> Count (ref 0., c)) with Count (c, k) -> c := !c +. n; bump k n | Spread _ -> ());
    Missing
  in
  let observe ctx (a : t array) =
    let x = amount ctx "metrics.Observe" a.(1) in
    (match series ctx "histogram" a (fun c -> Spread { counts = Array.make (Array.length buckets) 0; sum = 0.; n = 0; cell = c }) with
     | Spread s ->
       Array.iteri (fun k bound -> if x <= bound then (s.counts.(k) <- s.counts.(k) + 1; bump (s.cell + k) 1.)) buckets;
       s.sum <- s.sum +. x;
       s.n <- s.n + 1;
       bump (s.cell + 11) x;
       bump (s.cell + 12) 1.
     | Count _ -> ());
    Missing
  in
  let limit ctx (a : t array) =
    let name = Native.text_arg ctx "metrics.Limit" a.(0) in
    let n = match a.(1) with Int n when n >= 0 -> n | v -> Runtime.fail ctx Type (Messages.need_count "metrics.Limit" (Value.describe v)) in
    Hashtbl.replace limits name n;
    Option.iter (fun f -> f.most <- n) (Hashtbl.find_opt families name);
    Missing
  in
  let text _ _ =
    let b = Buffer.create 1024 in
    let number x = if Float.is_integer x && Float.abs x < 1e15 then Printf.sprintf "%.0f" x else Value.float_text x in
    let braces key extra = match key, extra with "", "" -> "" | k, "" | "", k -> "{" ^ k ^ "}" | k, e -> "{" ^ k ^ "," ^ e ^ "}" in
    let write name key = function
      | Count (c, _) -> Printf.bprintf b "%s%s %s\n" name (braces key "") (number !c)
      | Spread s ->
        Array.iteri
          (fun k bound -> Printf.bprintf b "%s_bucket%s %d\n" name (braces key (Printf.sprintf "le=\"%s\"" (number bound))) s.counts.(k))
          buckets;
        Printf.bprintf b "%s_bucket%s %d\n" name (braces key "le=\"+Inf\"") s.n;
        Printf.bprintf b "%s_sum%s %s\n%s_count%s %d\n" name (braces key "") (number s.sum) name (braces key "") s.n
    in
    (match Lazy.force shared with
     | Some m ->
       (* the sums of every worker, each family once, in the order its first series was made *)
       let all = m.scrape () in
       List.iter (fun name ->
           let mine = List.filter (fun (n, _, _, _) -> n = name) all and int x = Float.to_int x in
           Printf.bprintf b "# TYPE %s %s\n" name (match mine with (_, _, 2, _) :: _ -> "histogram" | _ -> "counter");
           List.iter (fun (_, key, k, s) ->
               write name key (if k = 1 then Count (ref s.(0), -1) else Spread { counts = Array.map int (Array.sub s 0 11); sum = s.(11); n = int s.(12); cell = -1 })) mine)
         (List.rev (List.fold_left (fun acc (n, _, _, _) -> if List.mem n acc then acc else n :: acc) [] all))
     | None ->
       List.iter
         (fun name ->
            let f = Hashtbl.find families name in
            Printf.bprintf b "# TYPE %s %s\n" name f.kind;
            List.iter (fun key -> write name key (Hashtbl.find f.series key)) (List.rev f.order))
         (List.rev !order));
    Text (Buffer.contents b)
  in
  [ "Add", Native.nat ~params:[| "name"; "n"; "labels" |] "Add" 1 3 add;
    "Observe", Native.nat ~params:[| "name"; "value"; "labels" |] "Observe" 2 3 observe;
    "Limit", Native.nat ~params:[| "name"; "series" |] "Limit" 2 2 limit;
    "Text", Native.nat "Text" 0 0 text ]

(* std/otel's own natives, private to it: the context of the fiber, and its hooks. *)
let hook name r = Native.nat name 1 1 (fun ctx a -> r := (match a.(0) with Fun _ | Native _ -> Some (ctx.w, a.(0)) | _ -> None); Missing)

let rng = lazy (Random.State.make_self_init ())

let otel_natives =
  [ "context", Native.nat "context" 0 0 (fun ctx _ -> ctx.local);
    "setContext", Native.nat "setContext" 1 1 (fun ctx a -> let before = ctx.local in ctx.local <- a.(0); before);
    "onLog", hook "onLog" log_hook; "onEngine", hook "onEngine" engine_hook;
    (* n random digits of hexadecimal, for the ids of traces and spans: a draw of std/random's costs ten times more *)
    "ids", Native.nat "ids" 1 1 (fun ctx a -> let r = Lazy.force rng and n = (match a.(0) with Int n -> n | _ -> 32) in Text (String.init (max 0 (min n 64)) (fun _ -> "0123456789abcdef".[Random.State.int r 16])));
    (* the bytes of an id in hexadecimal, as protobuf sends it: encode.Unhex, in Cesia, takes 30 times longer *)
    "bin", Native.nat "bin" 1 1 (fun ctx a -> let h = Native.text_arg ctx "bin" a.(0) in Text (String.init (String.length h / 2) (fun i -> Char.chr (int_of_string ("0x" ^ String.sub h (2 * i) 2))))) ]
