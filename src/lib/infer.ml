open Types
open Ast

let join a b =
  if a == b then a
  else
    match a, b with
    | TBot, x | x, TBot -> x
    | _ -> TA

let make_version (p : proto) sg =
  let rec v =
    { owner = p; sg; ret = TBot; size = 0;
      rv = (fun ctx -> ctx.w.compile_ver ctx v; v.rv ctx);
      ri = (fun ctx -> ctx.w.compile_ver ctx v; v.ri ctx);
      rf = (fun ctx -> ctx.w.compile_ver ctx v; v.rf ctx);
      slots = [||]; state = 0; tv = [||]; tn = [||]; map = [||]; frame = 0; pk = [||]; call_off = 0; seen = []; entry = -1 }
  in
  v

let generic_version (p : proto) =
  match p.generic with
  | Some v -> v
  | None ->
    let v = make_version p (Array.make (Array.length p.func.params) TA) in
    p.generic <- Some v;
    v

let max_versions = 8

(* Does a function hold a loop of its own, outside the functions it makes. *)
let rec loops (e : expr) =
  let blk b = Array.exists loops b in
  match e.e with
  | For _ | While _ -> true
  | If (c, y, n) -> loops c || blk y || blk n
  | Bin (_, a, b) | And (a, b) | Or (a, b) | Range (a, b) | In_op (a, b) -> loops a || loops b
  | Neg a | Not a | Question a | Bang a | Field (a, _) | Assign (_, a) | Destructure (_, a) | Return { rvalue = Some a; _ } -> loops a
  | Call c -> loops c.callee || Array.exists (fun (a : arg) -> loops a.value) c.args
  | Index (a, ixs, _) -> loops a || Array.exists (function Ix x -> loops x | All -> false) ixs
  | Set { value; _ } -> loops value
  | Match { subject; arms } -> loops subject || Array.exists (fun (a : arm) -> loops a.abody) arms
  | Struct_lit { sfields; _ } -> Array.exists (fun (_, v) -> loops v) sfields
  | _ -> false

let blk_loops b = Array.exists loops b

(* Arguments of no known type give the generic version, where everything is A, unless the function has a loop: its own
   version then infers its variables, so that its loops can run typed, and native. A function of no parameter has one
   version, which infers its variables and its result: () -> 0.25 gives a float, which native code can call. *)
let version_for w (p : proto) sg =
  if w.no_spec || (Array.length sg > 0 && Array.for_all (fun t -> t == TA) sg && not (blk_loops (Lazy.force p.func.body)))
  then generic_version p
  else
    match List.find_opt (fun v -> v.sg = sg) p.versions with
    | Some v -> v
    | None ->
      if List.length p.versions >= max_versions then generic_version p
      else begin
        let v = make_version p sg in
        p.versions <- v :: p.versions;
        v
      end

(* Arranges the arguments of a call by parameter, or gives the error. *)
let bind_args (f : func) (args : arg array) =
  let np = Array.length f.params in
  let out = Array.make np None in
  let error = ref None in
  let fail m = if !error = None then error := Some m in
  Array.iteri
    (fun i (a : arg) ->
       match a.aname with
       | None ->
         if i < np then out.(i) <- Some a.value
         else fail (Messages.too_many f.fname np (Array.length args))
       | Some name ->
         let found = ref (-1) in
         Array.iteri (fun k (p : param) -> if String.equal p.pname name then found := k) f.params;
         if !found < 0 then fail (Messages.unknown_arg f.fname name)
         else if out.(!found) <> None then fail (Messages.duplicate_arg f.fname name)
         else out.(!found) <- Some a.value)
    args;
  Array.iteri
    (fun k v ->
       if v = None && f.params.(k).default = None then fail (Messages.missing_arg f.fname f.params.(k).pname))
    out;
  match !error with
  | Some m -> Error m
  | None -> Ok out

let arith a b =
  match a, b with
  | TBot, _ | _, TBot -> TBot
  | TI, TI -> TI
  | TF, (TF | TI) | TI, TF -> TF
  | TFA, (TFA | TF | TI) | (TF | TI), TFA -> TFA
  | _ -> TA

let divide a b =
  match a, b with
  | TBot, _ | _, TBot -> TBot
  | (TI | TF), (TI | TF) -> TF
  | TFA, (TFA | TF | TI) | (TF | TI), TFA -> TFA
  | _ -> TA

(* A package placed at its use, whose modules wait in [w.waiting], loads at the first code compiled that names it. Only
   a module without cells may wait: one loaded asks nothing of the table. *)
let later w m =
  if m >= 0 && m < Array.length w.modules && Array.length w.modules.(m).cells = 0 then Hashtbl.find_opt w.waiting m else None
let load w m = match later w m with Some l -> l.force () | None -> ()

(* A native that says nothing of its result: what a caller's inference sees of a cell that waits and gives no number. *)
let quiet = Native.nat "" 0 max_int (fun _ _ -> Missing)

(* What cell [k] of module [m] holds, as the entry of its package says while it waits (Types.later), or -1 once loaded. *)
let waits w m k = match later w m with Some l when k < Array.length l.kinds -> l.kinds.(k) | Some _ -> 0 | None -> -1

let needs w (f : func) pm =
  if (not f.named) && Hashtbl.length w.waiting > 0 && pm >= 0 && pm < Array.length w.modules
     && List.exists (fun m -> Option.is_some (later w m)) w.modules.(pm).uses
  then begin
    let name (n : name) = match n.b with Cell { m; _ } -> load w m | _ -> () in
    let ptype (t : ptype) = name { text = ""; b = t.tb } in
    let rec pat = function
      | Pname n -> name n | Parray ps | Pcons { cargs = ps; _ } -> Array.iter pat ps
      | Pstruct fs -> Array.iter (fun (_, p) -> pat p) fs | Pwild | Plit _ -> () in
    let rec expr (e : expr) =
      (match e.e with
       | Var n | Assign (n, _) | Set { root = n; _ } | For { var = n; _ } | Comp { cvar = n; _ } -> name n
       | Destructure (p, _) -> pat p
       | Match { arms; _ } -> Array.iter (fun a -> pat a.pt) arms
       | _ -> ());
      Resolve.children expr e
    in
    Array.iter (fun (p : param) -> Option.iter ptype p.ptype; Option.iter expr p.default) f.params;
    Option.iter ptype f.ret;
    Array.iter expr (Lazy.force f.body);
    f.named <- true
  end

(* A function none of whose values given back can be a number, as [Resolve] found, but for the calls of stable cells it
   gives back: no number either when each of them gives none, a native that says nothing of its result, or a function
   such as this one. A function met again, in a cycle, adds no number. A function of a package that waits says it from
   its entry, which its package's first load wrote: no need to load it, nor to infer it. That answer may be older than a
   package it calls, changed since: when it says no number, the caller takes any value, which is never wrong; when it
   doesn't, the package loads ([load]) or the function counts as giving numbers, and the caller infers it as it is. *)
let gives_no_number ?(load = true) w (f : func) =
  let rec none seen (f : func) =
    match f.no_number with
    | None -> false
    | Some cells -> List.memq f seen || Array.for_all (cell (f :: seen)) cells
  and cell seen = function
    (* A struct, an interface or a function that gives no number, as its package's entry says while it waits. *)
    | Cell { m; k; _ } when Option.is_some (later w m) -> waits w m k >= 2
      || (load && (Option.iter (fun l -> l.force ()) (later w m); cell seen (Cell { m; k; stable = true })))
    | Cell { m; k; _ } when m >= 0 && m < Array.length w.modules && k >= 0 && k < Array.length w.modules.(m).cells ->
      (match w.modules.(m).cells.(k) with
       | Native n -> n.ret_ty == Native.any
       | Fun { proto; env = [||] } -> none seen proto.func
       | _ -> true)
    | _ -> false
  in
  none [] f

type env = {
  w : world;
  ver : version;
  fn : func;
  tv : ty array;
  tn : ty array;
  mutable rett : ty;
  mutable changed : bool;
}

let set_var env i t =
  let n = join env.tv.(i) t in
  if n != env.tv.(i) then begin
    env.tv.(i) <- n;
    env.changed <- true
  end

(* An Int that a parameter of type Float receives is a Float there. *)
let as_param (fn : func) k t =
  match t, fn.params.(k).ptype with
  | TI, Some { tname = "Float"; tpkg = None; _ } -> TF
  | _ -> t

(* And one that a function of type Float gives: its callers see a Float. Otherwise a return type changes no inference. *)
let as_result (fn : func) t =
  match t, fn.ret with
  | TI, Some { tname = "Float"; tpkg = None; tbang = false; _ } -> TF
  | _ -> t

let rec run w (ver : version) =
  if ver.state = 0 then begin
    ver.state <- 1;
    let fn = Cache.ready ver.owner.func in
    let generic = w.no_spec || (match ver.owner.generic with Some g -> g == ver | None -> false) in
    if generic then begin
      ver.tv <- Array.make fn.nvars TA;
      ver.tn <- Array.make fn.nnodes TA;
      ver.ret <- TA
    end
    else analyze w ver fn;
    place w ver fn;
    ver.state <- 2
  end

and analyze w ver fn =
  let tv = Array.make fn.nvars TBot in
  let env = { w; ver; fn; tv; tn = Array.make fn.nnodes TBot; rett = TBot; changed = false } in
  Array.iter (fun (_, inner) -> tv.(inner) <- TA) fn.captures;
  Array.iteri (fun i u -> if u then tv.(i) <- TA) fn.maybe_undef;
  Array.iteri (fun i k -> if k >= 0 then tv.(i) <- TA) fn.cell_of;
  Array.iteri (fun k t -> if t != TBot then tv.(k) <- join tv.(k) (as_param fn k t)) ver.sg;
  ver.tv <- tv;
  ver.tn <- env.tn;
  let pass () =
    env.changed <- false;
    Array.iteri
      (fun k t ->
         if t == TBot then
           match fn.params.(k).default with
           | Some d -> set_var env k (as_param fn k (ty env d))
           | None -> ())
      ver.sg;
    let last = block env (Lazy.force fn.body) in
    let r = join (as_result fn (join env.rett last)) ver.ret in
    if r != ver.ret then begin
      ver.ret <- r;
      env.changed <- true
    end
  in
  let passes = ref 0 in
  pass ();
  incr passes;
  while env.changed do
    if !passes >= 8 then begin
      Array.fill tv 0 (Array.length tv) TA;
      ver.ret <- TA
    end;
    pass ();
    incr passes;
    if !passes > 9 then env.changed <- false
  done;
  (* What never got a type is A, then a last pass updates the nodes. *)
  let bot = Array.exists (fun t -> t == TBot) tv || ver.ret == TBot in
  Array.iteri (fun i t -> if t == TBot then tv.(i) <- TA) tv;
  if ver.ret == TBot then ver.ret <- TA;
  if bot then begin
    let saved = ver.ret in
    pass ();
    ver.ret <- saved
  end

and block env (b : block) =
  let t = ref TA in
  Array.iter (fun e -> t := ty env e) b;
  !t

and ty env (e : expr) : ty =
  let t =
    match e.e with
    | Lint _ -> TI
    | Lfloat _ -> TF
    | Var { b = Local i; _ } -> env.tv.(i)
    | Var { b = Cell { m; k; stable = true }; _ } ->
      (* A variable of a package that waits loads it: its value may be a number, which its type says. *)
      if waits env.w m k = 0 then load env.w m;
      (match env.w.modules.(m).cells with
       | c when k < Array.length c -> (match c.(k) with Float _ -> TF | Int _ -> TI | _ -> TA)
       | _ -> TA (* of a package that waits: a function, a struct or an interface *))
    | Bin ((Add | Sub | Mul), a, b) ->
      let x = ty env a in
      let y = ty env b in
      arith x y
    | Bin (Div, a, b) ->
      let x = ty env a in
      let y = ty env b in
      divide x y
    | Bin (Pow, a, b) ->
      let x = ty env a in
      let y = ty env b in
      (match x, y, b.e with
       | TBot, _, _ | _, TBot, _ -> TBot
       | TI, TI, Lint n when n >= 0 -> TI
       | TF, (TF | TI), _ | TI, TF, _ -> TF
       | _ -> TA)
    | Neg a ->
      (match ty env a with
       | (TI | TF | TFA | TBot) as t -> t
       | TA -> TA)
    | If (c, a, b) ->
      ignore (ty env c);
      let x = block env a in
      let y = block env b in
      join x y
    | Assign ({ b = Local i; _ }, v) ->
      set_var env i (ty env v);
      TA
    | Set { root = { b = Local i; _ }; path; value } ->
      Resolve.children (fun x -> ignore (ty env x)) e;
      let simple =
        Array.length path = 1
        && (match path.(0).sk with
            | Sindex (ixs, _) -> Array.for_all (function Ix _ -> true | All -> false) ixs
            | Sfield _ -> false)
      in
      let t = env.tn.(value.id) in
      let keeps_fa = simple && (t == TF || t == TI || t == TBot) in
      if env.tv.(i) != TBot && not (env.tv.(i) == TFA && keeps_fa) then set_var env i TA
      else if env.tv.(i) == TBot then set_var env i TA;
      TA
    | For { var = { b = Local i; _ }; iter; fbody; _ } ->
      set_var env i (element env iter);
      ignore (block env fbody);
      TA
    | Comp { cbody; cvar = { b = Local i; _ }; csrc; cguard } ->
      set_var env i (element env csrc);
      ignore (ty env cbody);
      Option.iter (fun g -> ignore (ty env g)) cguard;
      TA
    | Destructure (pt, v) ->
      ignore (ty env v);
      pattern env pt;
      TA
    | Fn_def ({ b = Local i; _ }, _) ->
      set_var env i TA;
      TA
    | Match { arms; _ } ->
      Array.iter (fun a -> pattern env a.pt) arms;
      Resolve.children (fun x -> ignore (ty env x)) e;
      TA
    | Question a ->
      ignore (ty env a);
      env.rett <- join env.rett TA;
      TA
    | Return r ->
      let t = match r.rvalue with Some v -> ty env v | None -> TA in
      env.rett <- join env.rett t;
      TBot
    | Break -> TBot
    | Call call -> call_type env call
    | Index (b, ixs, _) ->
      let base = ty env b in
      let scalar =
        Array.for_all
          (function
            | Ix x -> ty env x == TI
            | All -> false)
          ixs
      in
      if base == TFA && scalar then TF else if base == TBot then TBot else TA
    | End_index -> TI
    | _ ->
      Resolve.children (fun x -> ignore (ty env x)) e;
      TA
  in
  env.tn.(e.id) <- t;
  t

and element env (iter : expr) =
  match iter.e with
  | Range (a, b) ->
    ignore (ty env a);
    ignore (ty env b);
    env.tn.(iter.id) <- TA;
    TI
  | _ ->
    (match ty env iter with
     | TFA -> TF
     | TBot -> TBot
     | _ -> TA)

and pattern env = function
  | Pname { b = Local i; _ } -> set_var env i TA
  | Pname _ | Pwild | Plit _ -> ()
  | Parray ps | Pcons { cargs = ps; _ } -> Array.iter (pattern env) ps
  | Pstruct fs -> Array.iter (fun (_, q) -> pattern env q) fs

and call_type env (call : call) =
  let w = env.w in
  let arg_types = Array.map (fun a -> ty env a.value) call.args in
  let callee =
    match call.callee.e with
    (* Of a package that waits, a struct, an interface or a function that gives no number is any value, as it would be
       loaded: the package loads for a function that may give one, which only its code says. *)
    | Var { b = Cell { m; k; stable = true }; _ } when waits w m k >= 2 -> Some quiet
    | Var { b = Cell { m; k; stable = true }; _ } -> load w m; Some w.modules.(m).cells.(k)
    | _ ->
      ignore (ty env call.callee);
      None
  in
  match callee with
  | Some (Native n) ->
    if Array.exists (fun t -> t == TBot) arg_types then TBot else n.ret_ty arg_types
  | Some (Fun { proto; env = [||] }) ->
    if Array.exists (fun t -> t == TBot) arg_types then TBot
    (* Where a function can be defined again while a call to it runs, at the prompt, under --watch or a debugger, its
       result may come back of another type: the caller takes it as any value, as without the versions by type. *)
    else if (!Tier.watching || w.hooks) && not (Package.embedded_std w.modules.(proto.pm).path) then TA
    (* A function that gives no number is any value to its caller, as its inference would find: the caller infers
       neither it nor the functions it calls. It is inferred when it runs, or when a function that calls it is
       compiled, which needs the slots of its parameters: a call in a branch that never runs costs no more. *)
    else if gives_no_number w proto.func then TA
    else (
      match bind_args proto.func call.args with
      | Error _ -> TA
      | Ok slots ->
        let sg = Array.map (function None -> TBot | Some (a : expr) -> env.tn.(a.id)) slots in
        let v = version_for w proto sg in
        if v == env.ver then v.ret
        else begin
          if v.state = 0 then run w v;
          if v.state = 2 then begin
            v.ret
          end
          else TA
        end)
  | _ -> TA

(* The slots: parameters first, in the stack of their type. *)
and place w ver fn =
  let tv = ver.tv in
  let map = Array.make fn.nvars 0 in
  let nv = ref 0 and nf = ref 0 and ni = ref 2 in
  for i = 0 to fn.nvars - 1 do
    match tv.(i) with
    | TI -> map.(i) <- !ni; incr ni
    | TF -> map.(i) <- !nf; incr nf
    | _ -> map.(i) <- !nv; incr nv
  done;
  ver.map <- map;
  ver.frame <- max !nv (max !nf !ni);
  ver.pk <-
    Array.init (Array.length fn.params) (fun k ->
        (map.(k) * 4) + (match tv.(k) with TI -> 1 | TF -> 2 | _ -> 0));
  if w.hooks then
    ver.slots <-
      Array.init fn.nvars (fun i ->
          { vname = fn.var_names.(i); sty = tv.(i); at = map.(i);
            cell = (if fn.cell_of = [||] then -1 else fn.cell_of.(i)) })
