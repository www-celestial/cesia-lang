open Types

let default_period = 1_000_000
(* The entries of a program's three stacks at its start: 256 words each, made in the young heap, where they cost a bump of
   its pointer. 4,096 made 96 KB in the old heap at every start, and its pages, for programs that mostly never go that
   deep; [grow] doubles them when a call needs more, as it does a fiber's. *)
let initial_stack = 256

let default_limits = { steps = max_int; memory_words = max_int; max_depth = 10_000; nesting = 600 }

(* 80% of the RAM, in words, from its size in bytes. Unknown RAM, given as 0, means no limit. *)
let default_memory bytes = if bytes > 0 then bytes / 10 else max_int

type options = {
  o_limits : limits;
  o_grants : grants;
  o_no_spec : bool;
  o_debugger : string option;
  o_repl : bool;
  o_cells : bool;
  o_period : int;
  o_sink : string -> unit;
  o_err : string -> unit;
}

let default_options =
  { o_limits = default_limits; o_grants = { all = false; perms = [] }; o_no_spec = false; o_debugger = None; o_repl = false; o_cells = false;
    o_period = default_period;
    o_sink = (fun s -> print_string s; flush stdout);
    o_err = (fun s -> prerr_string s; flush stderr) }

let flush_out w =
  if Buffer.length w.out > 0 then begin
    w.sink (Buffer.contents w.out);
    Buffer.clear w.out
  end

let[@inline never] fail ctx kind (m : Messages.t) =
  let m = if kind = Type then Messages.block_hint m else m in
  ctx.w.on_error ctx m.text;
  raise (Value.Kerr { kind; text = m.text; hint = m.hint; at = ctx.site })

(* The link to the caller holds its base and, above it, the depth of the frame once counted. A new frame writes a link
   without a depth: the one read is therefore always true, and each frame is counted only once. *)
let depth_shift = 32
let base_mask = (1 lsl depth_shift) - 1
let link_base link = link land base_mask

let frames ctx =
  let i = ctx.i in
  let walked = ref 0 and known = ref 0 and b = ref ctx.b in
  while !b > 0 && !known = 0 do
    let link = i.(!b) in
    known := link lsr depth_shift;
    if !known = 0 then begin
      incr walked;
      b := link
    end
  done;
  let d = !known + !walked in
  let depth = ref d and b = ref ctx.b in
  for _ = 1 to !walked do
    let link = i.(!b) in
    i.(!b) <- link lor (!depth lsl depth_shift);
    decr depth;
    b := link
  done;
  d

let limit what at = raise (Value.Limit { what; at })

let bridged = ref (fun (_ : ctx) -> false)

let heap_words () = (Gc.quick_stat ()).Gc.heap_words

(* An entry of v beyond [top] belongs to a finished frame: it must not keep an array alive. *)
let clear_above ctx top = if top < ctx.cap then Array.fill ctx.v top (ctx.cap - top) Undef

(* heap_words only sees a big allocation at the next cycle: also count what was just allocated. The limit is reached
   only if the memory stays occupied after a full cycle. *)
let check_memory ctx n top =
  let w = ctx.w in
  let most = w.limits.memory_words in
  if heap_words () + w.big_words > most then begin
    clear_above ctx top;
    Gc.full_major ();
    w.big_words <- 0;
    if (Gc.stat ()).Gc.live_words + n > most then limit "memory" ctx.site
  end

(* The background work, every [period] steps. *)
let full_checkpoint ctx top =
  let w = ctx.w in
  flush_out w;
  if w.limits.memory_words <> max_int then begin
    check_memory ctx 0 top;
    w.big_words <- 0
  end;
  w.on_checkpoint ctx;
  w.yield ctx

(* A 16 MB young heap: the boxed floats of the generic path nearly all die young, and the trees and code of what a program
   loads, which 8 MB promoted once or twice for most programs of a few packages, stay young until they are done. Growing
   it from OCaml's 2 MB costs about 0.3 ms, which a program that ends before its first checkpoint, having loaded little,
   never pays. *)
let grown = ref false
let grow_young () = if not !grown then (grown := true; Gc.set { (Gc.get ()) with minor_heap_size = 1 lsl 21 })

(* The checkpoint, with the top of the v stack still in use. A call adds a single frame and counts one step: at depth
   d, the limit can't fall before max_depth - d steps. Bounding fuel this way makes the limit exact without adding
   anything to a call; the price, counting d frames, only matters very close to the limit. A limit of steps or of depth
   names [at], the site of the step that reached it, never the last site written: native code writes none of those, so
   the two engines name the same. A frame's own step names the frame entered, its function at its line. *)
let[@inline never] checkpoint ctx top at =
  let w = ctx.w in
  grow_young ();
  let spent = ctx.refill - ctx.fuel in
  (* Counted now: a fiber that runs at the full checkpoint below finds them gone from what is left. *)
  ctx.refill <- ctx.fuel;
  if w.steps_left <> max_int then w.steps_left <- w.steps_left - spent;
  if w.steps_left < 0 then limit "steps" at;
  let d = frames ctx in
  if d > ctx.max_depth then limit "depth" at;
  ctx.until <- ctx.until - spent;
  if ctx.until <= 0 then begin
    ctx.until <- w.period;
    full_checkpoint ctx top
  end;
  ctx.refill <- min (min ctx.until w.steps_left) (ctx.max_depth - d);
  ctx.fuel <- ctx.refill

(* The top of the v stack at the current site, written just before every native and slow path. *)
let site_top ctx =
  let w = ctx.w in
  if ctx.site < Vec.length w.sites then ctx.b + (Vec.get w.sites ctx.site).soff else ctx.cap

(* A native's steps: its site is written before it runs. *)
let charge ctx n =
  ctx.fuel <- ctx.fuel - n;
  if ctx.fuel < 0 then checkpoint ctx (site_top ctx) ctx.site

(* Under a limit of steps, while a fiber waits, the steps it spent since its last checkpoint are off what is left, so
   that the others run within what is truly left; when it runs again they are back, for its checkpoint to count, and its
   fuel is cut to what the others left, its steps spent unchanged. Each fiber then runs out of fuel at the step that goes
   past the limit, as the main program does alone: the limit is reached at the same step whether the interpreter or
   machine code runs, whose budget is what is left. A new fiber starts as after a wait. Without a limit, nothing. *)
let pause ctx =
  let w = ctx.w in
  if w.steps_left <> max_int then w.steps_left <- w.steps_left - (ctx.refill - ctx.fuel)

let resume ctx =
  let w = ctx.w in
  if w.steps_left <> max_int then begin
    let left = w.steps_left in
    w.steps_left <- left + (ctx.refill - ctx.fuel);
    if ctx.fuel > left then begin
      let cut = ctx.fuel - left in
      ctx.fuel <- left;
      ctx.refill <- ctx.refill - cut
    end
  end

(* What a fiber spent since its last checkpoint, when it ends, at the site [at] that spawned it. Short fibers would
   otherwise run for free. *)
let settle ctx at =
  let w = ctx.w in
  if w.steps_left <> max_int then begin
    w.steps_left <- w.steps_left - (ctx.refill - ctx.fuel);
    if w.steps_left < 0 then limit "steps" at
  end

(* The steps of a function that fiber.Run ran in place, in [fiber], count toward a full checkpoint of who calls it, as
   those of a function it calls: a loop of such runs gives way to the other fibers too. Of a run past its own full
   checkpoints, only the steps since the last count, so that the caller, who holds its result, isn't made to give way at
   once. They are counted apart, and the caller's checkpoint comes at its next step once they make a period: taken off
   the caller's own count at each run, they made the JIT take the loops around for hot ones, and compile them for
   nothing (measured: a third more for a short program). What the caller itself spent stays as it is, for the
   limit of steps. *)
let took ctx fiber =
  let s = ctx.w.sched and period = ctx.w.period in
  s.ran <- s.ran + ((period - fiber.until + (fiber.refill - fiber.fuel)) mod period);
  if s.ran >= period then begin
    s.ran <- 0;
    ctx.until <- ctx.refill - ctx.fuel;
    if ctx.fuel > 0 then begin
      ctx.refill <- ctx.refill - ctx.fuel;
      ctx.fuel <- 0
    end
  end

let create_world o =
  { modules = [||];
    files = Vec.create ();
    sites = Vec.create ();
    shapes = Hashtbl.create 16;
    limits = o.o_limits;
    grants = o.o_grants;
    no_spec = o.o_no_spec;
    hooks = o.o_debugger <> None;
    debugger = o.o_debugger;
    repl = o.o_repl;
    cell_session = o.o_cells;
    debug =
      { mode = Starting; stopped = false; breaks = []; on_stop = Missing;
        stamp = 0; marked = (fun _ _ -> false); watches = []; test = (fun _ _ _ -> Ok true); scope = []; typed_uses = []; main = "";
        made = Hashtbl.create 8; defined = Hashtbl.create 8 };
    on_hook = (fun _ _ _ -> ());
    hook_count = 0;
    sched = { ready = Queue.create (); next_id = 1; jobs = 0; current = None; alone = None; runs = 0; ran = 0 };
    idle = (fun block -> not block);
    timer = (fun _ _ -> ignore);
    remote = (fun wake () -> wake ());
    native_modules = [];
    yield = (fun _ -> ());
    next_in = (fun _ _ -> None);
    on_panic = (fun _ _ -> ());
    on_error = (fun _ _ -> ());
    out = Buffer.create 4096;
    sink = o.o_sink;
    err = o.o_err;
    period = o.o_period;
    steps_left = o.o_limits.steps;
    big_words = 0;
    on_checkpoint = (fun _ -> ());
    compile_ver = (fun _ _ -> ());
    charge;
    loaded = Hashtbl.create 8;
    waiting = Hashtbl.create 8;
    methods = Hashtbl.create 16;
    interfaces = Hashtbl.create 8;
    reloads = 0;
    root = "." }

let first_refill w = min (min w.period w.limits.steps) w.limits.max_depth

let create_ctx ?(stack = initial_stack) ?(fiber = false) ?(id = 0) w =
  { v = Array.make stack Undef;
    f = Float.Array.make stack 0.;
    i = Array.make stack 0;
    b = 0;
    cap = stack;
    fuel = first_refill w;
    refill = first_refill w;
    until = w.period;
    site = 0;
    again = false;
    max_depth = w.limits.max_depth;
    fiber;
    id;
    parks = 0;
    cancelled = false;
    wake = (fun () -> false);
    w;
    local = Missing }

(* Three stacks of [cap] entries. Under 4,096 they are left to the full checkpoints: OCaml's count of the heap walks its
   pools, and a server's fibers, which each grow their stacks at a request, paid a tenth of their time for it. From 4,096,
   they count as a big allocation does, since the heap's count sees them only at the next cycle. *)
(* A fiber that grows takes first the stacks of one that ended: std/http answers each request in a fiber of its own, which
   grew four times from 8 entries (800 words, a dozen calls of C). A few of them, of 4,096 entries at most. *)
let spares = ref []

let[@inline never] grow ctx need =
  let cap = Int.max need (2 * ctx.cap) in
  if cap > base_mask then limit "memory" ctx.site;
  if ctx.w.limits.memory_words <> max_int && cap >= 4096 then begin
    ctx.w.big_words <- ctx.w.big_words + (3 * cap);
    check_memory ctx (3 * cap) ctx.cap
  end;
  let v, f, i =
    match !spares with
    | ((v, _, _) as s) :: rest when ctx.fiber && Array.length v >= cap -> spares := rest; s
    | _ -> Array.make cap Undef, Float.Array.make cap 0., Array.make cap 0
  in
  Array.blit ctx.v 0 v 0 ctx.cap;
  Float.Array.blit ctx.f 0 f 0 ctx.cap;
  Array.blit ctx.i 0 i 0 ctx.cap;
  ctx.v <- v;
  ctx.f <- f;
  ctx.i <- i;
  ctx.cap <- Array.length v

let spare ctx =
  if ctx.fiber && ctx.cap > 8 && ctx.cap <= 4096 && List.compare_length_with !spares 8 < 0 then begin
    Array.fill ctx.v 0 ctx.cap Undef;
    spares := (ctx.v, ctx.f, ctx.i) :: !spares;
    ctx.v <- [||];
    ctx.f <- Float.Array.create 0;
    ctx.i <- [||];
    ctx.cap <- 0
  end

let backtrace ?(above = 0) ctx at =
  let w = ctx.w in
  let place s =
    let path, _ = Vec.get w.files s.sfile in
    Printf.sprintf "%s (%s:%d)" s.sfn path (Pos.line s.spos)
  in
  let lines = ref [] in
  if at >= 0 then begin
    let first = Vec.get w.sites at in
    if first.sfn <> "" then lines := [ "in " ^ place first ]
  end;
  let b = ref ctx.b in
  while !b > above do
    let s = Vec.get w.sites ctx.i.(!b + 1) in
    if s.sfn <> "" then lines := ("called from " ^ place s) :: !lines;
    b := link_base ctx.i.(!b)
  done;
  let lines = List.rev !lines in
  let n = List.length lines in
  if n <= 20 then lines
  else List.filteri (fun i _ -> i < 10) lines @ [ Printf.sprintf "... and %d more" (n - 10) ]

(* The site an error shows first: where it was raised, or, when that is in a library of std/ or deps/, the line of the
   program that called into the library, since that is the line to change. The trace still names the library's line. *)
let user_site ctx at =
  let w = ctx.w in
  let library k =
    let path, _ = Vec.get w.files (Vec.get w.sites k).sfile in
    String.starts_with ~prefix:"std/" path || String.starts_with ~prefix:"deps/" path
  in
  if at < 0 || not (library at) then at
  else begin
    let found = ref at and b = ref ctx.b in
    while !b > 0 && !found = at do
      let k = ctx.i.(!b + 1) in
      if not (library k) then found := k;
      b := link_base ctx.i.(!b)
    done;
    !found
  end

(* A larger dimension can't exist in memory, even if the other is 0. *)
let max_dimension = 1 lsl 40

let cells ctx rows cols =
  if rows > max_dimension || cols > max_dimension
     || (rows <> 0 && cols > Sys.max_floatarray_length / rows)
  then limit "memory" ctx.site;
  rows * cols

(* Before allocating n words. The heap is looked at once each time the words reserved pass a quarter of the limit. Below
   the first quarter, no division: two of them and a polymorphic max took a quarter of a text of parts. *)
let reserve ctx n =
  let w = ctx.w and quarter = Int.max 1 (ctx.w.limits.memory_words lsr 2) in
  if w.limits.memory_words <> max_int then begin
    w.big_words <- w.big_words + n;
    if w.big_words >= quarter && w.big_words / quarter > (w.big_words - n) / quarter then check_memory ctx n (site_top ctx)
  end

let pay ctx n = charge ctx ((n / 16) + 1)
let pay_bytes ctx n = charge ctx ((n / 128) + 1)

let build ctx n =
  pay ctx n;
  reserve ctx n

let alloc_float ctx n x =
  reserve ctx n;
  match Float.Array.make n x with
  | d -> d
  | exception (Out_of_memory | Invalid_argument _) -> limit "memory" ctx.site

let alloc_vals ctx n x =
  reserve ctx n;
  match Array.make n x with
  | d -> d
  | exception (Out_of_memory | Invalid_argument _) -> limit "memory" ctx.site

let alloc_ints ctx n x =
  reserve ctx n;
  match Array.make n x with
  | d -> d
  | exception (Out_of_memory | Invalid_argument _) -> limit "memory" ctx.site

let perm_name = function
  | Read -> "read"
  | Write -> "write"
  | Net -> "net"
  | Exec -> "exec"
  | Env -> "env"
  | Ffi -> "ffi"
  | Native -> "native"
  | Debug -> "debug"

(* a/./b/../c becomes a/c. *)
let normalize path =
  let parts = String.split_on_char '/' path in
  let absolute = String.length path > 0 && path.[0] = '/' in
  let rec go acc = function
    | [] -> List.rev acc
    | ("" | ".") :: rest -> go acc rest
    | ".." :: rest ->
      (match acc with
       | p :: tail when p <> ".." -> go tail rest
       | _ -> go (".." :: acc) rest)
    | p :: rest -> go (p :: acc) rest
  in
  let body = String.concat "/" (go [] parts) in
  if absolute then "/" ^ body else if body = "" then "." else body

let inside dir path =
  let dir = normalize dir and path = normalize path in
  let is_absolute = path.[0] = '/' in
  let is_parent = path = ".." || String.starts_with ~prefix:"../" path in
  if dir = "." then not (is_absolute || is_parent)
  else if dir = "/" then is_absolute
  else path = dir || String.starts_with ~prefix:(dir ^ "/") path

(* Does a scope of --allow cover this target? Paths nest, a network scope may name a host alone, the rest is exact. net=own
   is no host: it doesn't let a program connect to a machine named own. *)
let scope_matches perm scope target =
  match perm with
  | Read | Write -> inside scope target
  | Net ->
    String.equal scope target
    || (scope <> "own" && (not (String.contains scope ':')) && String.starts_with ~prefix:(scope ^ ":") target)
  | Exec | Env | Ffi | Native | Debug -> String.equal scope target

(* Where a path leads, links resolved, or None when no place can be told. The system sets it, as it reads links; without
   it a path is taken as written. *)
let real_path = ref (fun (p : string) -> Some p)

(* The words of an error of the system that a native let out: src/sys adds those of its calls. A handler at each call of
   a native cost 0.6 to 1.8 ns a call, a twentieth of sys.Now's: what catches a panic catches it instead, for nothing. *)
let stray = ref (function Sys_error m -> Some m | _ -> None)

let stray_panic ctx e =
  Option.map (fun why -> Value.Kerr { kind = Io; text = (Messages.stray why).text; hint = None; at = ctx.site }) (!stray e)

(* Where a path leads when the act is on the name itself, a link that it names not followed (removed, renamed, read as a
   link): its folder resolved, then the name as written. A name that ends in a / or is . or .. is followed, as the system
   does. *)
let real_name p =
  match Filename.basename p with
  | "." | ".." -> !real_path p
  | _ when String.ends_with ~suffix:"/" p -> !real_path p
  | base -> Option.map (fun d -> if String.ends_with ~suffix:"/" d then d ^ base else d ^ "/" ^ base) (!real_path (Filename.dirname p))

(* Where a path leads, for read= and write=: with [name], as the act on the name itself sees it. *)
let leads ?(name = false) p = if name then real_name p else !real_path p

(* Has [perm] a grant with no folder, as --allow read gives: one for any path? A plain walk, with no closure to make, as
   each act asks. *)
let rec whole (perm : perm) = function
  | [] -> false
  | (p, None) :: _ when p = perm -> true
  | _ :: rest -> whole perm rest

(* Does a folder hold a place that no link leads through? When the folder as written, made absolute, is above it, it
   does, unresolved: each folder of such a place is no link, so the folder leads there, and the check costs no system
   call but the current folder. A folder written with .., which after a link is not what its text says, is resolved. A
   relative folder holds nothing once the current folder is gone: no one can tell where it leads. *)
let holds scope place =
  ((not Sys.win32)
   && (not (List.mem ".." (String.split_on_char '/' scope)))
   && match if Filename.is_relative scope then Filename.concat (Sys.getcwd ()) scope else scope with
      | absolute -> inside absolute place
      | exception Sys_error _ -> false)
  || match !real_path scope with Some s -> inside s place | None -> false

let offline = ref false

(* A folder of read= or write= holds a path when it holds where the path leads, both resolved: a link in it can't lead
   out, and an absolute folder holds a relative path as the relative one holds the absolute. With [name], the last name
   is the one acted on, and isn't followed; with [at], the path is checked where it truly leads, as the system holds an
   open file. *)

let granted ?(name = false) ?at w perm path =
  (not !offline) && (w.grants.all || whole perm w.grants.perms
  ||
  let where = lazy (match at with Some _ -> at | None -> Option.bind path (leads ~name)) in
  List.exists
    (fun (p, scope) ->
       p = perm
       && (match scope, path with
           | None, _ | _, None -> true
           | Some scope, Some target ->
             (match perm with
              | Read | Write ->
                (match Lazy.force where with Some t -> holds scope t | None -> false)
              | Net | Exec | Env | Ffi | Native | Debug -> scope_matches perm scope target)))
    w.grants.perms)

(* Does a folder of read= or write= bound this permission? Without one, any path is granted, and nothing needs to be
   checked again where the system opened it; offline, everything is checked first, and refused. *)
let bounded w perm = not (!offline || w.grants.all || whole perm w.grants.perms)

let deny ctx perm path = fail ctx Permission (Messages.denied (perm_name perm) path)

let check_perm ?name ?at ctx perm path = if not (granted ?name ?at ctx.w perm path) then deny ctx perm path

let copy ctx v =
  match v with
  | Array a ->
    build ctx (a.rows * a.cols);
    let store =
      match a.store with
      | F d -> F (Float.Array.sub d 0 (a.rows * a.cols))
      | I d -> I (Array.sub d 0 (a.rows * a.cols))
      | V d ->
        let cells = Array.sub d 0 (a.rows * a.cols) in
        Array.iter (fun x -> ignore (Value.share x)) cells;
        V cells
    in
    Array { rows = a.rows; cols = a.cols; store; a_owned = true; a_tip = true; dims = a.dims }
  | Struct r ->
    pay ctx (Trie.nvals r.fields);
    (match r.fields with
     | F d -> Struct { shape = r.shape; fields = F (Float.Array.copy d); r_owned = true }
     | s ->
       let d = Trie.vals_array s in
       Array.iter (fun x -> ignore (Value.share x)) d;
       Struct { shape = r.shape; fields = V (Array.copy d); r_owned = true })
  | Dict { vals; _ } ->
    pay ctx (Trie.nvals vals);
    Trie.own_copy v
  | _ -> v

let own ctx v =
  match v with
  | Array { a_owned = true; _ } | Struct { r_owned = true; _ } | Dict { d_owned = true; _ } -> v
  | _ -> copy ctx v
