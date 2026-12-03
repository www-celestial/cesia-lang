(* std/sql's servers, PostgreSQL, MySQL and MariaDB, and its lists of statements on every database. The SQLite plugin hands
   here, under the names of sqlite3's natives, what is none of its own: the URL or a handle of a server, a list of
   statements. What only servers have goes through SQL as each server writes it: a transaction's isolation by "set
   transaction isolation level", COPY by Exec and Each, LISTEN by Each, NOTIFY by pg_notify. *)
open Cesia
open Types
module D = Driver

let pools : (int, D.pool) Hashtbl.t = Hashtbl.create 4
let leases : (int, D.conn) Hashtbl.t = Hashtbl.create 16  (** by the id of a handle Take gave *)

type stream =
  | Portal of Pg.portal
  | Rows of My.statement * My.column array
  | Copy  (** COPY ... TO STDOUT: its text, about 64 kB at a time *)
  | Notices  (** LISTEN: the notifications, as they come *)
  | Ended of int  (** a COPY that wrote a file of the server: the rows it copied *)

type cursor = { cur : int; owner : D.conn; stream : stream; names : t }

let cursors : (int, cursor) Hashtbl.t = Hashtbl.create 16

let error_keys = Trie.names [| "Kind"; "Code"; "Message" |]
let constraint_keys = Trie.names [| "Kind"; "Code"; "Message"; "Constraint" |]

let failure ctx code message constraint_name =
  match constraint_name with
  | None -> Value.err ctx.w (Trie.record error_keys [| Text "sql"; Text code; Text message |])
  | Some n -> Value.err ctx.w (Trie.record constraint_keys [| Text "sql"; Text code; Text message; Text n |])

(* Kinds of their own, "server pool" and not "pool": the SQLite plugin knows them by their first word. *)
let handle kind id = Handle { kind; id; task = None }

(* An Err of sqlite3's, given back as it is. *)
exception Gave of t

(* f, its failures made Errs of std/sql. *)
let guard ctx f =
  match f () with
  | v -> v
  | exception D.Failed (code, message, c) -> failure ctx code message c
  | exception Gave e -> e
  | exception Pg.Convert k | exception My.Convert k ->
    failure ctx "convert" (Printf.sprintf "Parameter %d is no value a server takes as it is." (k + 1)) None

let elements (v : t) = match v with Array a -> let a = Value.trim a in Array.init (a.rows * a.cols) (Value.elt a) | _ -> [||]

(* The parameters of a statement: not a list, an Err that std/sql turns into its own, as SQLite's are. *)
let params_of name (v : t) =
  match v with
  | Array _ -> elements v
  | v -> raise (D.Failed ("convert", (Messages.need_array name (Value.describe v)).text, None))

let seconds ctx (v : t) =
  match v with
  | Int i when i >= 0 -> float_of_int i
  | Float x when x >= 0. -> x
  | v -> Runtime.fail ctx Type (Messages.bad_timeout (Value.describe v))

let closed () = raise (D.Failed ("closed", (Messages.sql_closed).text, None))
let busy () = raise (D.Failed ("busy", "A stream is open on this connection: close it first.", None))

(* -- Values -- *)

let date_names = [| "Year"; "Month"; "Day"; "Hour"; "Minute"; "Second"; "Offset" |]

(* A date.Date as its text in UTC, 2026-11-01 12:30:05, as std/sql writes it: date.Format of date.Utc, without T and Z. *)
let date_text (fields : store) =
  let f k = match Trie.vget fields k with Int i -> float_of_int i | Float x -> x | _ -> 0. in
  let day = float_of_int (Pg.days_from_civil (Float.to_int (f 0)) (Float.to_int (f 1)) (Float.to_int (f 2))) in
  let days_s = day *. 86400. and hours_s = f 3 *. 3600. and minutes_s = f 4 *. 60. in
  let whole = Float.to_int (Float.floor (days_s +. hours_s +. minutes_s +. f 5 -. f 6)) in
  let days = if whole >= 0 then whole / 86400 else -((-whole + 86399) / 86400) in
  let rest = whole - (days * 86400) in
  let y, m, d = Pg.civil days in
  let rec year y = if y >= 1000 && y <= 9999 then string_of_int y else if y < 0 then "-" ^ year (-y) else Printf.sprintf "%04d" y in
  Printf.sprintf "%s-%02d-%02d %02d:%02d:%02d" (year y) m d (rest / 3600) (rest / 60 mod 60) (rest mod 60)

(* A parameter as std/sql's sqlValue makes it: a date.Date its text in UTC; a list or a map its JSON when [json], for MySQL
   and SQLite, as they are for PostgreSQL, which takes them. *)
let sql_value ctx ~json (v : t) =
  match v with
  | Missing | True | False | Int _ | Float _ | Text _ -> v
  | Struct { shape; fields; _ } when shape.names = date_names -> Text (date_text fields)
  | Struct _ -> raise (D.Failed ("params", "A struct can't be a value of SQL: give its fields, as dict.Fields(u).Name.", None))
  | (Array _ | Dict _) when json -> Text (Json.text ctx v)
  | Array _ | Dict _ -> v
  | _ -> raise (D.Failed ("params", "A function can't be a value of SQL.", None))

let json_parse = lazy (match List.assoc_opt "Parse" Json.natives with Some (Native n) -> n.run | _ -> fun _ a -> a.(0))

(* The dates the drivers read are std/date's Date, made like those of the program, once for its world. *)
let made_for = ref None

let makers ctx =
  match !made_for with
  | Some w when w == ctx.w -> ()
  | _ ->
    made_for := Some ctx.w;
    let date (m : modul) =
      Filename.basename (Filename.remove_extension m.mname) = "date" && List.mem_assoc "Date" m.mnames && List.mem_assoc "Utc" m.mnames
    in
    (* std/date may wait for its first use (Loader): its cells are read here, not by code that names them. *)
    (match Array.find_index date ctx.w.modules with
     | Some i ->
       Infer.load ctx.w i;
       let m = ctx.w.modules.(i) in
       (match Compile.call_back ctx m.cells.(List.assoc "Date" m.mnames) [| Int 2000; Int 1; Int 1; Int 0; Int 0; Int 0; Int 0 |] with
        | Struct { shape; _ } ->
          Pg.date_maker :=
            fun y mo d h mi s -> Struct { shape; fields = V [| Int y; Int mo; Int d; Int h; Int mi; s; Int 0 |]; r_owned = true }
        | _ -> ())
     | None -> ());
    Pg.json_parse :=
      (fun ctx s ->
         match (Lazy.force json_parse) ctx [| Text s |] with
         | Struct { shape = { sname = Some "Ok"; _ }; fields; _ } -> Trie.vget fields 0
         | _ -> Text s);
    Pg.json_text := fun ctx v -> Json.text ctx v

(* -- Pools and connections -- *)

let db_keys = Trie.names [| "Pool"; "Wait"; "Tx" |]

(* [Pool([url], max, wait)], from std/sql's Open given a URL that isn't SQLite's: the db of std/sql on a pool of that
   server's connections, opened when needed, {Pool, Wait, Tx}; or an Err "url" or "pool". *)
let new_pool ctx (a : t array) =
  let url = match elements a.(0) with [| Text url |] -> url | _ -> Native.text_arg ctx "sqlite3.Pool" a.(0) in
  guard ctx (fun () ->
      (match String.index_opt url ':' with
       | Some k when k + 2 < String.length url && String.sub url k 3 = "://" -> ()
       | _ -> raise (D.Failed ("url", "No database for " ^ url ^ ": use sqlite:PATH, sqlite::memory: or a server's URL.", None)));
      let size = match a.(1) with Int n when n >= 1 -> n | _ -> raise (D.Failed ("pool", "max is a number of connections, 1 or more.", None)) in
      let wait = seconds ctx a.(2) in
      let cfg = D.parse_url url in
      makers ctx;
      let id = D.fresh_id () in
      Hashtbl.replace pools id { D.pcfg = cfg; size; wait; free = []; opened = 0; shut = false; waiters = [] };
      Value.ok ctx.w (Trie.record db_keys [| handle "server pool" id; a.(2); False |]))

(* f on a connection: the one given, or one of the pool given, which goes back after f, a panic too. *)
let using ctx name (v : t) f =
  match v with
  | Handle { kind = "server connection"; id; _ } ->
    (match Hashtbl.find_opt leases id with
     | Some c when not c.closed -> if c.cursor then busy () else f c
     | _ -> closed ())
  | Handle { kind = "server pool"; id; _ } ->
    (match Hashtbl.find_opt pools id with
     | None -> closed ()
     | Some p ->
       let c = D.take ctx p 0. in
       (match f c with
        | r -> D.give ctx p c; r
        | exception e -> D.give ctx p c; raise e))
  | v -> Runtime.fail ctx Type (Messages.sql_need_handle name "pool or connection" (Value.describe v))

let take ctx (a : t array) =
  guard ctx (fun () ->
      match a.(0) with
      | Handle { kind = "server pool"; id; _ } ->
        (match Hashtbl.find_opt pools id with
         | None -> closed ()
         | Some p ->
           let c = D.take ctx p 0. in
           (* A handle of its own, which Give forgets: kept past its end, it finds nothing. *)
           let lease = D.fresh_id () in
           Hashtbl.replace leases lease c;
           Value.ok ctx.w (handle "server connection" lease))
      | v -> Runtime.fail ctx Type (Messages.sql_need_handle "sqlite3.Take" "pool" (Value.describe v)))

let give ctx (a : t array) =
  (match a.(0), a.(1) with
   | Handle { kind = "server connection"; id; _ }, Handle { kind = "server pool"; id = pool; _ } ->
     (match Hashtbl.find_opt leases id, Hashtbl.find_opt pools pool with
      | Some c, Some p -> Hashtbl.remove leases id; (try D.give ctx p c with _ -> ())
      | _ -> ())
   | _ -> ());
  Missing

(* -- Statements -- *)

let pg_keys (s : Pg.statement) =
  match s.keys with
  | Some k -> k
  | None -> let k = Columns.row_keys true (Array.map (fun c -> c.Pg.cname) s.cols) in s.keys <- Some k; k

let my_keys (s : My.statement) =
  match s.keys with
  | Some k -> k
  | None -> let k = Columns.row_keys true (Array.map (fun c -> c.My.cname) s.cols) in s.keys <- Some k; k

(* The rows of cells given row after row, [width] each: a list of maps, or with [one] the first map or missing. *)
let rows_value ctx keys width cells ~one =
  match keys with
  | _ when width = 0 -> if one then Missing else Arrays.list [||]
  | Error m -> raise (D.Failed ("names", m, None))
  | Ok _ when one && Vec.length cells = 0 -> Missing
  | Ok keys when one -> Trie.record keys (Array.init width (fun k -> Value.share (Vec.get cells k)))
  | Ok keys -> Columns.make_rows ctx keys (Vec.to_array cells)

let changed_keys = Trie.names [| "Changed"; "LastId" |]
let changed n last = Trie.record changed_keys [| Int n; (if last = 0 then Missing else Int last) |]

(* [Query(text, params, db, limit)] and [One(text, params, db)]: rows as maps, or the first or missing. *)
let rec query ~one ctx (a : t array) =
  let name = "sqlite3.Query" in
  match a.(0) with
  | Array _ -> statements ~query:true ctx a
  | _ ->
    let text = Native.text_arg ctx name a.(0) in
    let limit =
      match if one then Int 1 else if Array.length a > 3 then a.(3) else Undef with
      | Undef | Missing -> 0
      | Int n when n > 0 -> n
      | v -> Runtime.fail ctx Type (Messages.sql_batch (Value.describe v))
    in
    guard ctx (fun () ->
        let params = params_of name a.(1) in
        using ctx name a.(2) (fun c ->
            let cells = Vec.create () in
            D.timed ctx c (fun () ->
                match c.b with
                | D.P p ->
                  let s, _ = Pg.execute ~rows:limit ~lead:(fun () -> D.lead c) p ctx text params ~add:(Vec.add_last cells) in
                  Value.ok ctx.w (rows_value ctx (pg_keys s) (Array.length s.cols) cells ~one)
                | D.M m ->
                  D.begun ctx c;
                  let s, _, _ = My.execute m ctx text params ~add:(Vec.add_last cells) in
                  let width = Array.length s.cols in
                  let cells =
                    if limit > 0 && Vec.length cells > limit * width then begin
                      let first = Vec.create () in
                      for k = 0 to (limit * width) - 1 do Vec.add_last first (Vec.get cells k) done;
                      first
                    end
                    else cells
                  in
                  Value.ok ctx.w (rows_value ctx (my_keys s) width cells ~one))))

(* -- Lists of statements -- *)

(* [Query(texts, params, db)] and [Exec(texts, params, db)]: the statements of a list, each with its list of parameters,
   all or none: on a server in one round trip, as one transaction of their own, or inside one as a savepoint; on SQLite
   one after the other, the same way. The rows of each, or the {Changed, LastId} of each. *)
and statements ~query ctx (a : t array) =
  let name = if query then "sqlite3.Query" else "sqlite3.Exec" in
  let texts = Array.map (Native.text_arg ctx name) (elements a.(0)) in
  guard ctx (fun () ->
      let lists = match a.(1) with Array _ -> elements a.(1) | _ -> [||] in
      if Array.length lists <> Array.length texts || Array.exists (function Array _ -> false | _ -> true) lists then
        raise (D.Failed ("params", "A list of statements takes a list of their parameters: one list for each, [] for none.", None));
      if Array.length texts = 0 then Value.ok ctx.w (Arrays.list [||])
      else
        match a.(2) with
        | Handle { kind = "server pool" | "server connection"; _ } ->
          using ctx name a.(2) (fun c ->
              let json = match c.b with D.P _ -> false | D.M _ -> true in
              let params = Array.map (fun l -> Array.map (sql_value ctx ~json) (elements l)) lists in
              D.timed ctx c (fun () ->
                  D.begun ctx c;
                  match
                    match c.b with
                    | D.P p ->
                      let ss, cells, changes = Pg.steps ctx p texts params in
                      Array.mapi
                        (fun k (s : Pg.statement) ->
                           if query then rows_value ctx (pg_keys s) (Array.length s.cols) cells.(k) ~one:false else changed changes.(k) 0)
                        ss
                    | D.M m ->
                      let ss, cells, changes, lasts = My.steps ctx m texts params in
                      Array.mapi
                        (fun k (s : My.statement) ->
                           if query then rows_value ctx (my_keys s) (Array.length s.cols) cells.(k) ~one:false
                           else changed changes.(k) lasts.(k))
                        ss
                  with
                  | out -> Value.ok ctx.w (Arrays.list out)
                  | exception (Pg.Convert k | My.Convert k) ->
                    raise (D.Failed ("params", Printf.sprintf "A parameter of a list of statements, number %d, is no value of SQL." (k + 1), None))))
        | db -> on_sqlite ~query ctx texts (Array.map (fun l -> Array.map (sql_value ctx ~json:true) (elements l)) lists) db)

(* SQLite's statements, through its own natives: on a connection of the pool taken for them, inside BEGIN, or inside the
   transaction of the connection given, as a savepoint. *)
and on_sqlite ~query ctx texts params (db : t) =
  let call name args =
    match List.assoc_opt name !Cesia_sys.Sys_modules.sqlite3 with
    | Some f -> f ctx args
    | None -> raise (D.Failed ("library", "SQLite's plugin has no " ^ name ^ ".", None))
  in
  let get r = match r with Struct { shape = { sname = Some "Ok"; _ }; fields; _ } -> Trie.vget fields 0 | e -> raise (Gave e) in
  let none = Arrays.list [||] in
  let run conn ~inside =
    let exec t = get (call "Exec" [| Text t; none; conn |]) in
    let start, keep, undo =
      if inside then "savepoint cesia_list", [ "release cesia_list" ], [ "rollback to cesia_list"; "release cesia_list" ]
      else (if query then "begin" else "begin immediate"), [ "commit" ], [ "rollback" ]
    in
    let back e = List.iter (fun t -> ignore (call "Exec" [| Text t; none; conn |])) undo; raise e in
    ignore (exec start);
    match Array.mapi (fun k t -> get (call (if query then "Query" else "Exec") [| Text t; Arrays.list params.(k); conn |])) texts with
    | out -> (match List.iter (fun t -> ignore (exec t)) keep with () -> Value.ok ctx.w (Arrays.list out) | exception e -> back e)
    | exception e -> back e
  in
  match db with
  | Handle { kind = "connection"; _ } -> run db ~inside:true
  | _ ->
    let conn = get (call "Take" [| db |]) in
    (match run conn ~inside:false with
     | r -> ignore (call "Give" [| conn; db |]); r
     | exception e -> ignore (call "Give" [| conn; db |]); raise e)

(* -- Exec -- *)

(* The words of a statement std/sql sends for its transactions, lowercased; [] for the others, read no further than their
   first word. *)
let control text =
  let n = String.length text in
  let i = ref 0 in
  while !i < n && Lex.blank text.[!i] do incr i done;
  let j = ref !i in
  while !j < n && Lex.ident text.[!j] do incr j done;
  match String.lowercase_ascii (String.sub text !i (!j - !i)) with
  | ("begin" | "commit" | "rollback" | "savepoint" | "release" | "set" | "copy" | "listen") when n <= 200 ->
    List.filter (( <> ) "") (String.split_on_char ' ' (String.map (fun c -> if Lex.blank c then ' ' else c) (String.lowercase_ascii text)))
  | _ -> []

let levels = [ "serializable"; "repeatable read"; "read committed"; "read uncommitted" ]

(* COPY ... FROM STDIN's data: a text, a list of texts or of rows, or a function that gives these, then missing. *)
let feed ctx p (data : t) =
  let b = Buffer.create 65536 in
  let flush () = if Buffer.length b > 0 then (Pg.copy_put ctx p (Buffer.contents b); Buffer.clear b) in
  let bad () = raise (D.Failed ("params", "COPY ... FROM STDIN takes a text, a list of texts or of rows, or a function that gives them, then missing.", None)) in
  let text s = if String.length s >= 65536 then (flush (); Pg.copy_put ctx p s) else Buffer.add_string b s in
  let rec piece ~called (v : t) =
    match v with
    | Missing when called -> false
    | Text s -> text s; true
    | Array _ ->
      Array.iter
        (fun (x : t) ->
           match x with
           | Text s -> text s
           | Array _ -> Pg.copy_row ctx b (Array.map (sql_value ctx ~json:false) (elements x)); if Buffer.length b >= 65536 then flush ()
           | _ -> bad ())
        (elements v);
      true
    | (Fun _ | Native _ | Bound _) when not called -> while piece ~called:true (Compile.call_back ctx v [||]) do () done; true
    | _ -> bad ()
  in
  ignore (piece ~called:false data);
  flush ()

let copy_in ctx c p text (data : t) =
  D.begun ctx c;
  match Pg.copy_begin ctx p text with
  | `Done n -> changed n 0
  | `Out ->
    let rec drain () = match Pg.copy_next ctx p 1048576 with `Data _ -> drain () | `Last _ | `Done _ -> () in
    drain ();
    raise (D.Failed ("usage", "COPY ... TO STDOUT gives its data as rows: read them with sql.Each.", None))
  | `In ->
    (match feed ctx p data with
     | () -> changed (Pg.copy_end ctx p None) 0
     | exception e -> (try ignore (Pg.copy_end ctx p (Some "std/sql stopped the copy")) with _ -> ()); raise e)

(* [Exec(text, params, db)]: an Ok of {Changed, LastId}. BEGIN, COMMIT and ROLLBACK of std/sql begin and end the
   transaction that its first statement starts; savepoints go as they are, MySQL's RELEASE with its word SAVEPOINT. *)
let rec exec ctx (a : t array) =
  match a.(0) with
  | Array _ -> statements ~query:false ctx a
  | _ ->
    let text = Native.text_arg ctx "sqlite3.Exec" a.(0) in
    guard ctx (fun () ->
        using ctx "sqlite3.Exec" a.(2) (fun c ->
            D.timed ctx c (fun () ->
                let none = match a.(1) with Array _ -> elements a.(1) = [||] | _ -> false in
                match control text, c.b with
                | "copy" :: _, D.P p -> Value.ok ctx.w (copy_in ctx c p text a.(1))
                | words, _ when none && words <> [] -> transaction ctx c text words
                | _ -> plain ctx c text (params_of "sqlite3.Exec" a.(1)))))

and plain ctx c text params =
  match c.D.b with
  | D.P p ->
    let _, n = Pg.execute ~lead:(fun () -> D.lead c) p ctx text params ~add:ignore in
    Value.ok ctx.w (changed n 0)
  | D.M m ->
    D.begun ctx c;
    let _, n, last = My.execute m ctx text params ~add:ignore in
    Value.ok ctx.w (changed n last)

(* What std/sql sends to begin and end its transactions, and a "set transaction isolation level" before their first
   statement; any other statement as it is. *)
and transaction ctx c text words =
  let mysql = match c.D.b with D.M _ -> true | D.P _ -> false in
  let simple t =
    (match Lex.one ~mysql t with Ok _ -> () | Error _ -> raise (D.Failed ("statements", Messages.sql_statements.text, None)));
    match c.b with
    | D.P p -> Pg.simple p ctx (String.concat "; " (D.lead c @ [ t ]))
    | D.M m -> My.simples m ctx (D.lead c @ [ t ])
  in
  let none () = Value.ok ctx.w (changed 0 0) in
  match words, c.pending with
  | [ "begin" ], _ -> c.pending <- Some (true, ""); none ()
  | [ "begin"; "immediate" ], _ -> c.pending <- Some (false, ""); none ()
  | "set" :: "transaction" :: "isolation" :: "level" :: l, Some (read, _) when List.mem (String.concat " " l) levels ->
    c.pending <- Some (read, String.concat " " l);
    none ()
  | ([ "commit" ] | [ "rollback" ]), Some _ -> c.pending <- None; none ()
  | [ "release"; name ], _ when mysql -> simple ("release savepoint " ^ name); none ()
  | ("commit" | "rollback" | "savepoint" | "release") :: _, _ -> simple text; none ()
  | _ -> plain ctx c text [||]

let script ctx (a : t array) =
  let text = Native.text_arg ctx "sqlite3.Script" a.(0) in
  guard ctx (fun () ->
      using ctx "sqlite3.Script" a.(1) (fun c ->
          D.timed ctx c (fun () ->
              D.begun ctx c;
              (match c.b with D.P p -> Pg.simple p ctx text | D.M m -> My.script ctx m text);
              Value.ok ctx.w Missing)))

(* -- Streams -- *)

let batch_keys = Trie.names [| "Names"; "Cells"; "Done"; "Changed"; "LastId" |]
let names l = Arrays.list (Array.map (fun s -> Text s) l)

(* A stream on one statement: its rows; COPY ... TO STDOUT's text as rows {Data}; LISTEN's notifications as rows
   {Channel, Payload, Sender}, of the channels the statement names and of those its parameters give. *)
let open_stream ctx c text (params : t) =
  match control text, c.D.b with
  | "copy" :: _, D.P p ->
    (match Pg.copy_begin ctx p text with
     | `Out -> Copy, names [| "data" |]
     | `Done n -> Ended n, names [||]
     | `In ->
       (try ignore (Pg.copy_end ctx p (Some "no data")) with _ -> ());
       raise (D.Failed ("usage", "COPY ... FROM STDIN takes its data from sql.Exec.", None)))
  | "listen" :: rest, D.P p ->
    (match Lex.one ~mysql:false text with Ok _ -> () | Error _ -> raise (D.Failed ("statements", Messages.sql_statements.text, None)));
    let channels =
      Array.to_list
        (Array.map
           (fun (v : t) -> match v with Text s -> "listen " ^ Pg.quote_name s | _ -> raise (D.Failed ("params", "LISTEN's parameters are names of channels, texts.", None)))
           (params_of "sqlite3.Run" params))
    in
    Pg.simple p ctx (String.concat "; " ((if rest = [] then [] else [ text ]) @ channels));
    Notices, names [| "channel"; "payload"; "sender" |]
  | _, D.P p ->
    let pt = Pg.open_portal ctx p text (params_of "sqlite3.Run" params) in
    Portal pt, names (Array.map (fun col -> col.Pg.cname) pt.ps.cols)
  | _, D.M m ->
    let s, cols = My.start ctx m text (params_of "sqlite3.Run" params) in
    Rows (s, cols), names (Array.map (fun col -> col.My.cname) cols)

(* [Run(text, params, conn)]: a cursor on one statement, on a connection taken from its pool. *)
let run ctx (a : t array) =
  let text = Native.text_arg ctx "sqlite3.Run" a.(0) in
  guard ctx (fun () ->
      match a.(2) with
      | Handle { kind = "server connection"; id; _ } ->
        (match Hashtbl.find_opt leases id with
         | Some c when not (c.closed || c.cursor) ->
           let stream, names = D.timed ctx c (fun () -> D.begun ctx c; open_stream ctx c text a.(1)) in
           c.cursor <- (match stream with Ended _ -> false | _ -> true);
           let cur = D.fresh_id () in
           Hashtbl.replace cursors cur { cur; owner = c; stream; names };
           Value.ok ctx.w (handle "server cursor" cur)
         | Some c when c.cursor -> busy ()
         | _ -> closed ())
      | v -> Runtime.fail ctx Type (Messages.sql_need_handle "sqlite3.Run" "connection" (Value.describe v)))

let end_cursor cur =
  Hashtbl.remove cursors cur.cur;
  match cur.stream with Ended _ -> () | _ -> cur.owner.cursor <- false

(* The notifications heard, waiting for one, at most n: the others stay for the next call. No timeout: a listener waits as
   long as it wants. *)
let notices ctx c p n add =
  let got = match D.protocol_errors (fun () -> Pg.wait_notices ctx p) with l -> l | exception e -> c.D.broken <- true; raise e in
  List.iteri
    (fun k (channel, payload, sender) ->
       if k < n then begin add (Text channel); add (Text payload); add (Int sender) end
       else p.Pg.notices <- (channel, payload, sender) :: p.Pg.notices)
    got;
  false, 0, 0

(* [Next(n, cursor)]: up to n more rows, their cells row after row. *)
let next ctx (a : t array) =
  let n = match a.(0) with Int n when n > 0 -> n | v -> Runtime.fail ctx Type (Messages.sql_batch (Value.describe v)) in
  match a.(1) with
  | Handle { kind = "server cursor"; id; _ } ->
    (match Hashtbl.find_opt cursors id with
     | None -> failure ctx "closed" (Messages.sql_closed).text None
     | Some cur ->
       let cells = Arrays.builder () in
       let add = Arrays.add ctx ctx.site cells in
       guard ctx (fun () ->
           let c = cur.owner in
           match
             match cur.stream, c.b with
             | Notices, D.P p -> notices ctx c p n add
             | Ended k, _ -> true, k, 0
             | stream, b ->
               D.timed ctx c (fun () ->
                   match stream, b with
                   | Portal pt, D.P p -> let d = Pg.fetch ctx p pt n ~add in d, pt.rows_changed, 0
                   | Rows (_, cols), D.M m -> My.fetch ctx m cols n ~add
                   | Copy, D.P p ->
                     (match Pg.copy_next ctx p 65536 with
                      | `Data d -> add (Text d); false, 0, 0
                      | `Last (d, k) -> add (Text d); true, k, 0
                      | `Done k -> true, k, 0)
                   | _ -> raise (D.Failed ("closed", (Messages.sql_closed).text, None)))
           with
           | finished, changed, last ->
             if finished then end_cursor cur;
             Value.ok ctx.w
               (Trie.record batch_keys
                  [| cur.names; Arrays.built cells; Value.of_bool finished; Int changed; (if last = 0 then Missing else Int last) |])
           | exception e -> end_cursor cur; raise e))
  | v -> Runtime.fail ctx Type (Messages.sql_need_handle "sqlite3.Next" "cursor" (Value.describe v))

(* -- Close -- *)

let close ctx (a : t array) =
  (match a.(0) with
   | Handle { kind = "server cursor"; id; _ } ->
     Option.iter
       (fun cur ->
          let c = cur.owner in
          (try
             D.timed ctx c (fun () ->
                 match cur.stream, c.b with
                 | Portal p, D.P pc -> Pg.close_portal ctx pc p
                 | Rows (_, cols), D.M m -> My.drain_rows ctx m cols
                 | Notices, D.P p -> Pg.simple p ctx "unlisten *"; p.notices <- []
                 (* The rest of its data would come first: the connection goes instead. *)
                 | Copy, _ -> c.broken <- true
                 | _ -> ())
           with _ -> c.broken <- true);
          end_cursor cur)
       (Hashtbl.find_opt cursors id)
   | Handle { kind = "server connection"; id; _ } ->
     Option.iter (fun c -> Hashtbl.remove leases id; c.D.broken <- true; D.close_conn ctx c) (Hashtbl.find_opt leases id)
   | Handle { kind = "server pool"; id; _ } -> Option.iter (D.shut ctx) (Hashtbl.find_opt pools id)
   | v -> Runtime.fail ctx Type (Messages.sql_need_handle "sqlite3.Close" "pool, connection or cursor" (Value.describe v)));
  Missing

let natives =
  [ "Pool", new_pool; "Take", take; "Give", give; "Query", query ~one:false; "One", query ~one:true; "Exec", exec;
    "Script", script; "Run", run; "Next", next; "Close", close ]
