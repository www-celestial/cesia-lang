# Speed

In this chapter you see how Cesia makes a program fast without your help, what it makes fast, and how to see it.

Cesia starts at once and runs a program in its [interpreter](glossary.md#interpreter-and-jit). As the program runs, the
parts that run often, the hot functions and loops, become machine code: that is the JIT. You write nothing for it, and a
[type](types.md) never makes code faster: the JIT finds the types itself, in what the program does. The results, the
errors and the limits are the same as the interpreter's, to the last digit. The JIT runs on x86-64, on Linux, macOS and
Windows; on arm64, as Apple's chips, it is off for now, and programs run in the interpreter, with the same results.

A function that gives a number is *hot* after 1,000 calls, and a loop after 10,000 to 20,000 turns: [How Cesia works](internals.md#the-jit)
says exactly when, what kind of JIT it is, how it bets on types and how it gives back to the interpreter when a bet
fails.

## What becomes machine code

- Loops over numbers, and arrays of floats, of integers or of values read and written by index: a sparse product over
  lists of row numbers, a histogram, a permutation followed.
- In a loop, small arrays of floats, up to 15 cells, made and worked on cell by cell, as the state of an equation in
  `y + h * f(t, y)`: they are never made while the loop runs, and a function that gives one, as `f` here, is inlined.
- Functions on numbers that call each other, as a recursion.
- Functions that give any value, called from a loop or a recursion: a test that loops and gives a Bool, as `isPrime(k)`
  in `for k in 1..n`, a search that gives a number or `missing`, a recursion that makes maps, as
  [How Cesia works](internals.md#versions-that-give-values) shows.
- In a loop, maps and structs: reading their fields, computing with them, making new ones, storing them in a list.
- In a loop, a call of a function held in a variable, as `f(x)` where `f` came from a list, or `f()` with no
  argument: the machine code tests the functions the call met, at most four, and runs the one it finds, as
  [How Cesia works](internals.md#calls-through-a-value) shows; a function that a cell or the prompt defines again with
  the same code is the same to it.
- Functions as a whole, as the handlers of a server's routes, without a bet: their fields, and the keys written in the
  code of `dict.Get`, `dict.Has` and `dict.GetOr`, read through inline caches, their tests and arithmetic of values,
  their texts of parts, `text.ByteLength`, and the frame of a closure, as
  [How Cesia works](internals.md#versions-as-a-whole-without-a-bet) shows. What machine code can't make there it calls
  through OCaml, so such a function is machine code only when it computes enough between those calls; in a loop, the
  cached keys and lengths call nothing: `dict.Has` of a key in a loop takes 5 ns a call instead of 54.
- A variable of a module whose number changes under machine code, as a slider's that [cells.Set] gives in place: read
  from a slot at each run, so the code stays for each new number.
- `random.Float()`, the step of its generator made in place, the same numbers as the interpreter's in the same order.

A sparse product, its matrix in columns (CSC: the rows and values of each column, one after the other, and where each
column starts), is two loops over lists of integers: `for j in 1..n` over the columns, and inside it
`for q in colptr[j]..colptr[j + 1] - 1` over the non-zeros of column `j`, which adds `vals[q] * x[j]` to `y[i]` for the
row `i = rowidx[q]`. Once hot, it takes 2.8 ns a non-zero: 1.25 ms for the 448,800 non-zeros of a 2-D Poisson matrix of
300 × 300 points, against 4.9 ns for Octave's product and 1.2 ns for scipy's (medians of 21 runs). scipy's loop is C
that reads each row as a 32-bit integer, 12 bytes a non-zero against Cesia's 16, and checks no row against the size of
`y`, where Cesia checks each one, so that a wrong row is an error at its line, never a write outside the array. The
checks of `x[j]`, `colptr[j]` and `colptr[j + 1]` are made once, before the loops, as the part *What it makes* of How
Cesia works says.

This loop over a list of structs runs as machine code once it is hot, about fifteen times as fast as in the interpreter:
`bench/real/particles.ce`, a loop of the same kind on 2,000 particles, with gravity, walls and a floor, takes 49 ms
against 811 ms without the JIT, the medians of 11 and 5 runs on the machine of [Beside the giants](#beside-the-giants):

```cesia
use std/list

struct Particle { X, V }

defn move(n, steps)
  ps = list.Fill(0, n)
  for i in 1..n
    ps[i] = Particle(i * 1.0, 0.5)
  end
  for s in 1..steps
    for i in 1..n
      p = ps[i]
      ps[i] = Particle(p.X + p.V * 0.01, p.V)
    end
  end
  ps[n].X
end

move(1000, 300) --> 1001.4999999999986
```

The JIT bets on what it saw: that `p` is a `Particle`, that `p.X` holds a float. When a bet fails, say a field holds a
text, the program goes on in the interpreter from that line, then the loop comes back to machine code: the answer is the
same, a little later. While the bets hold, `p` is never made: the machine code keeps its two floats in registers, and
writes the new `Particle` in place of the old one, which nothing else holds, as
[How Cesia works](internals.md#what-it-makes) shows.

## What stays in the interpreter

- Calls to the functions of packages written in OCaml, as [text.Split] or [json.Parse], when they come too often for
  what the code around them computes: machine code calls them through OCaml, for about 100 ns more than the interpreter
  does, so a loop made only of such calls stays interpreted; those of the functions that wait, as on the network, always
  do
  ([How Cesia works](internals.md#machine-code-that-calls-ocaml)). A server's handlers, which mostly call such
  functions, lower now, and stay interpreted for that reason.
- Loops over the elements of a list, `for x in xs`, and a call through a value that met five functions or more, or a
  closure called from machine code, which go through OCaml.
- In a loop, a statement inside an if that it can't make, as the `return` of an error or an `io.Print`: that statement
  goes to the interpreter each time it runs, and the rest of the loop stays machine code.
- Under a debugger, a function whose code holds a breakpoint, and the code you step through: the rest stays machine code,
  as the chapter [The prompt and the debugger](debug.md#speed) says.
- At the prompt, under `--watch` and under a debugger, the code that uses what the program's own functions give: such a
  function can be defined again while a call to it runs, with results of another type, and that code takes them at once.

## Seeing it

`CESIA_JIT_SHOW=1` prints what became machine code, and why the JIT didn't load; `--no-jit` runs the interpreter alone,
to compare:

```bash
CESIA_JIT_SHOW=1 cesia run particles.ce
cesia run --no-jit particles.ce
```

See [Environment variables](env.md) and [Commands](commands.md#cesia-run).

## Beside the giants

The same programs in Cesia, Python, Node, Java, Go, OCaml, Lua and LuaJIT, on one machine: an Intel Core i7-4720HQ of
2015, 8 logical cores, Linux 7.2, measured on 2026-11-19 while other work ran on it (load 1.0 to 4.6). The versions:
Python 3.14.10, Node 26.13 (V8), Java 21.0.13 (OpenJDK, HotSpot), Go 1.26.3, OCaml 5.5.0 (`ocamlopt`, without
flambda), Lua 5.5.1, LuaJIT 2.1, and Cesia 1.2.0+dev in its `release` build.

**The method.** Each program does the same work and prints the same answer, which is checked at each run. The runs of
all the languages alternate, one of each in turn, so that a slower minute of the machine falls on all of them. Each time
is the whole process, from its start to its end, start-up included: a Java or a Node program pays 25 to 40 ms before
its first line. Each cell gives the *median* of 101 runs, the middle one, and after it the *95% confidence interval* of
that median: the range that holds the true median with a probability of at least 95%, here 95.4%, found from the
ranks of the sorted runs, the 41st and the 61st, with no guess about how the times are spread. A wide range means a
noisy measure. The programs are in `bench/` of the repository: `NAME.ce`, `.py`, `.js`, `.lua`, `.go`, `.java` and
`ocaml/NAME.ml`.

### Start-up

A program that prints `1`, 101 runs of each, alternated:

| | Median | 95% interval |
|---|---:|---:|
| `/usr/bin/true`, nothing | 0.53 ms | 0.52 to 0.54 |
| Lua | 0.88 ms | 0.85 to 0.90 |
| LuaJIT | 1.00 ms | 0.98 to 1.01 |
| OCaml, native | 1.08 ms | 1.06 to 1.09 |
| Go | 1.32 ms | 1.29 to 1.35 |
| **Cesia** | **2.68 ms** | 2.67 to 2.70 |
| Python | 13.88 ms | 13.86 to 13.94 |
| Java | 23.99 ms | 23.94 to 24.14 |
| Node | 37.24 ms | 35.93 to 38.29 |

```cesia allow=read,write
use std/plot
starters = ["true", "Lua", "LuaJIT", "OCaml", "Go", "Cesia", "Python", "Java", "Node"]
startMs = [0.53, 0.88, 1.00, 1.08, 1.32, 2.68, 13.88, 23.99, 37.24]
startup = plot.Of([plot.Bars(starters, startMs)], title = "Start-up: a program that prints 1, median of 101 runs",
  y = "milliseconds", size = [640, 340])
plot.Save(startup, "speed-startup.svg") -->
```

Measured again on 2026-11-09: 2.84 ms for the binary before its young heap grew only when a program needs it,
alternated in the same runs. Cesia starts 5 times sooner than Python, 9 times sooner than Java and 13 times sooner than
Node. A compiled Go or OCaml program, or Lua, starts in a half to a third of its time: Cesia carries its whole runtime, its
standard library and its compiler in one binary, 22,247 places in its code that OCaml's collector must know, against 322
in OCaml's own program, and the system must fix up the addresses of its data at each start, as
[How Cesia works](internals.md#start-up) shows.

The start had grown since Cesia 1.1.0, by 0.11 ms: a bug, as nothing may slow the start, now fixed. Each start joined
the natives of `std/` by package with a search of a list for each group, by OCaml's polymorphic compare, and made three
tables, those of `text.Fold`, of `json.Parse`'s powers of ten and of the digits of an integer: 243,000 instructions in
all; the join is now one pass over a table, and the tables are constants of the binary. Built the same way and run
alternated, 101 rounds of 50 runs of each on 2026-11-19, each round the median of its 50, the output thrown away: 1.1.0
prints `1` in 2.52 ms (2.51 to 2.53), this one in 2.52 (2.50 to 2.53), and before the fix 2.63 (2.61 to 2.64). What
1.2.0 still adds to the start is its new code, 22,247 *frame descriptors* instead of 19,746, each the slots of the stack
that hold values at a place where a call returns, which the loader relocates and the runtime puts in its table: by the
processor's counters, 180,000 instructions more there, and the start runs 2.04 million instructions in all, against 2.06
million for 1.1.0 and 2.29 million before the fix.

A program that uses packages written in Cesia reads them at its first run and keeps them in the
[cache of loaded packages](internals.md#the-cache-of-loaded-packages): from the next run on, a package whose files are the
same is neither lexed, parsed nor resolved again. Measured on 2026-11-12, 21 runs of each, alternated, medians: `use
std/plot` starts in 5.69 ms against 9.66 before, and Cemacs reaches its first frame in 36.97 ms against 52.16. The first
run, whose entries are written once it has ended, takes about the time it took before: 9.61 and 54.26 ms. Since
2026-11-13, the body of a function is read from the cache at its first call only: `use std/plot` then starts in 4.03 ms
against 5.74 with every body read at the load, and Cemacs with its cells and its IDE, from `bin/cemacs` to its first
frame, in 50.62 ms against 61.12, 21 runs of each, alternated, medians. Since 2026-11-19, a function that gives no
number is inferred only when it runs, a growing array of the core no longer empties OCaml's minor heap, and an entry is
checked by XXH64 instead of BLAKE2b: a first [plot.Svg] of a line, from the start of the program to its end, takes
6.99 ms against 10.29, a session of cells that draws one 7.74 against 11.54, and `use std/plot` 4.08 against 4.38, 21
runs of each, alternated, medians ([How Cesia works](internals.md#the-cache-of-loaded-packages)).

Before Cesia's first instruction, the system's loader relocates the binary, which is *position-independent* so that it
lands at a random address at each start, a defence against exploits that Cesia keeps: 0.99 of the 2.23 million
instructions of `io.Print(1)`, measured on 2026-12-03. The plugins, loaded at their first use, are linked so that their
load looks up none of their own names: 2.4 to 5.5 times fewer instructions for each load. [How Cesia
works](internals.md#what-the-loader-does) gives the numbers and the commands that measure them.

### Computing

Milliseconds, median and 95% interval of 101 runs; the row `dyn` measured again, the same way, once its slowdown was
fixed, below:

| Program | Cesia | Cesia, no JIT | Python | Node | Java | Go | OCaml | Lua | LuaJIT |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| `fib` | **59** (59–59) | 454 (452–455) | 1,439 (1,435–1,443) | 171 (170–171) | 70 (70–70) | 50 (49–50) | 52 (52–52) | 694 (693–696) | 95 (94–97) |
| `mandel` | **61** (61–62) | 471 (470–473) | 2,624 (2,615–2,639) | 91 (90–91) | 81 (81–81) | 52 (52–52) | 57 (57–57) | 434 (433–435) | 55 (55–55) |
| `matmul` | **45** (45–45) | 980 (976–983) | 4,720 (4,701–4,756) | 96 (95–97) | 82 (82–82) | 33 (33–34) | 60 (60–60) | 832 (831–835) | 87 (87–88) |
| `structs` | **38** (38–40) | 614 (611–616) | 1,722 (1,715–1,732) | 168 (167–169) | 110 (109–111) | 9 (9–9) | 30 (30–30) | 1,533 (1,521–1,537) | 397 (396–399) |
| `dyn` | **58** (58–58) | 685 (683–690) | 1,370 (1,363–1,381) | 165 (164–165) | 96 (96–96) | 28 (28–28) | 68 (67–68) | 716 (715–717) | 57 (57–57) |
| `maps` | **255** (254–255) | 250 (249–250) | 399 (399–400) | 528 (524–531) | 247 (244–248) | 268 (265–271) | 496 (493–500) | 788 (784–794) | 307 (306–309) |

The same medians on a log scale, each language a little beside the others at each program:

```cesia allow=read,write
programs = ["fib", "mandel", "matmul", "structs", "dyn", "maps"]
langs = [
  {Name: "Cesia", Ms: [59, 61, 45, 38, 58, 255], Shape: "circle", Color: "#3a5ad9"},
  {Name: "Cesia, no JIT", Ms: [454, 471, 980, 614, 685, 250], Shape: "circle", Color: "#9aaae8"},
  {Name: "Python", Ms: [1439, 2624, 4720, 1722, 1370, 399], Shape: "square", Color: "#000000"},
  {Name: "Node", Ms: [171, 91, 96, 168, 165, 528], Shape: "triangle", Color: "#000000"},
  {Name: "Java", Ms: [70, 81, 82, 110, 96, 247], Shape: "diamond", Color: "#000000"},
  {Name: "Go", Ms: [50, 52, 33, 9, 28, 268], Shape: "cross", Color: "#000000"},
  {Name: "OCaml", Ms: [52, 57, 60, 30, 68, 496], Shape: "plus", Color: "#000000"},
  {Name: "Lua", Ms: [694, 434, 832, 1533, 716, 788], Shape: "square", Color: "#999999"},
  {Name: "LuaJIT", Ms: [95, 55, 87, 397, 57, 307], Shape: "triangle", Color: "#999999"}]
dots = [plot.Points([p + (k - 5) * 0.07 for p in 1..6], langs[k].Ms, label = langs[k].Name, shape = langs[k].Shape,
  color = langs[k].Color, size = 7) for k in 1..9]
computing = plot.Of(dots, title = "Six programs: milliseconds, median of 101 runs", y = "milliseconds (log scale)",
  yscale = "log", xticks = 1..6, xlabels = programs, size = [640, 400])
plot.Save(computing, "speed-computing.svg") -->
```

Measured again on 2026-11-09, after the leaves of a recursion were tested at their call and the JIT gave MIR two fifths
fewer lines to compile ([How Cesia works](internals.md#what-it-makes)): `fib` took 74 ms the day before, `matmul` 47,
`structs` 49, `dyn` 57, the other rows within a few percent of today's.

What each program does: `fib` is `fib(35)`, about 30 million recursive calls on integers; `mandel` a loop of floats over
$600 \times 400$ points; `matmul` the product of two $300 \times 300$ matrices read by index; `structs` 1,000 records of four floats,
each remade at each of 5,000 steps; `dyn` 10 million calls through a list of two functions, on values of mixed kinds;
`maps` a map of 500,000 text keys, written then read.

**Where Cesia wins.** On loops of numbers and on recursion, the JIT puts Cesia ahead of Java, Node and LuaJIT:
`matmul` runs in about half the time of Java, Node and LuaJIT, and ahead of OCaml's, `fib` in 59 ms against Java's 70
and LuaJIT's 95, and `mandel` ahead of Java and Node. Against Python, the language most of its users come from, Cesia
is 24 times faster on `fib`, 43 times on `mandel` and 105 times on `matmul`; against Lua, 7 to 40 times, and 3 times on
`maps`. On `dyn` it is ahead of Node, Java and OCaml, 58 ms against 165, 96 and 68, and 24 times Python. On `structs`
it is ahead of Java, 38 ms against 110, of Node, 168, and of LuaJIT, 397. On `maps` it is ahead of every language but
Java, Go included: 255 ms against 268.

**Where a giant wins, and why.**

- **Go wins every line but `maps`; OCaml wins `fib`, `mandel` and `structs`; LuaJIT wins `mandel` and `dyn`; Java
  wins `maps`.** Go and OCaml compile the whole program to machine code before it runs, with every type known, and start
  in 1.1 to 1.4 ms. A call of `fib` now
  costs Cesia 5.5 cycles of the processor, against Go's 5.9 (the counters, the cost of one more call): what keeps Go
  9 ms ahead is the fixed cost, the start (2.68 ms against 1.32), loading the JIT, 0.65 ms, and MIR's compiling,
  3.4 ms ([How Cesia works](internals.md#what-it-costs-to-make)). `mandel`'s inner loop waits on its chain of floats,
  a subtraction, an addition and a multiplication from one turn to the next, 11 cycles, the floor of any language: Cesia
  and Go both take 3.7 to 3.8 ns a turn, and the 10 ms between them are the fixed cost again; LuaJIT, 55 ms, traces
  the loop and starts in 1.0 ms. `matmul`'s inner loop runs
  at Go's speed too, 1.15 ns a step; its two loops each cost MIR 3 to 5 ms to compile.
- **`structs`: OCaml takes 0.77 times Cesia's time, Go less than a quarter.** A map of four floats now keeps them as doubles, and the
  JIT never makes the map it reads from the list: it keeps its four doubles in registers and writes the new ones in place
  of the old, which nothing else holds ([How Cesia works](internals.md#what-it-makes)). A step allocates nothing:
  219 ms, then 186, 49, 46, and 38 on 2026-11-19. What was left at 46 ms, by the processor's counters, about 60
  instructions and 24 cycles a step against Go's 19 and 5: each step
  reads the map's address from the list and checks its kind, its keys, that it is owned and that its store holds
  doubles, where Go's array holds the records' floats themselves at known places; and about 10 ms of fixed cost, the
  start of the process, the first steps in the interpreter, and the compiling of the loop. OCaml makes a new record of 5
  words at each step, with no check: 30 ms.
- **`dyn`: Go takes less than half the time, LuaJIT 2 % less; Cesia is ahead of Java, OCaml and Node.** `total` comes
  from a call through a function held in a list, which the inference can't type; the JIT keeps it a float in a register
  for the whole loop, and the call is a test of the two functions it met, inlined, the *polymorphic inline cache* of
  [How Cesia works](internals.md#calls-through-a-value): 714 ms, then 182, 114, 57, 55 on 2026-11-08, 64 on 2026-11-19,
  and 58 once a bug found that day was fixed: when neither function matched, the run went back to the interpreter with
  the *fuel* of the statement's start, the count of the steps the run may still make before it lets other fibers run,
  and so the statement copied its fuel at its start at every turn, though no step ran on that way. Cesia 1.1.0, built
  the same way and run alternated with this one, 101 runs of each, takes 55.4 ms (55.3 to 55.5) against 58.9 (58.5 to
  59.1): the call now tests the function by the identity of its code, two loads where 1.1.0 compared one with a
  register, so that a function that a session defines again with the same code keeps its machine code, about 1.5 ms; and
  the loop runs at MIR's level 1 for its first 7 ms, until level 2 comes from another core. Go's step is a call of
  all-float code with no test of kinds and no count of steps.
- **`maps`: Java takes 3 % less time; Cesia is ahead of every other, Go included.** A big map that one name alone holds is now an
  insertion-ordered hash table, Python's layout, and becomes the [CHAMP](glossary.md#champ) trie of
  [persistent](glossary.md#persistent-data-structure) maps only once it is shared and written
  ([How Cesia works](internals.md#maps-a-hash-table-then-a-hash-trie)): 815 ms before, 275 with the table, 258 since each
  key `"key$k"` is made in one copy instead of three ([How Cesia works](internals.md#running-closures-as-code)), in 68 MB,
  against 70 MB for Python, 51 for Go and 148 for Java. The processor's counters say why: 3.1 misses of its last level of cache an
  operation, where the trie took 18.7, against 3.7 for Python and 4.3 for Go. Java's 247 ms comes from a collector that
  works on the other cores and a hash kept inside each of its strings; and the loop of `maps`, which builds a text at
  each turn, stays in Cesia's interpreter: its share is about a tenth of the time, and native code would call OCaml for
  the hash, the table and the text, each call costing more than that
  ([How Cesia works](internals.md#what-stays-in-the-interpreter)).
  The price of the table: the first [dict.Put] on a big map that was built in place turns it into the trie, about
  0.25 s for a million keys, once.
- **Node and Java start slowly but run fast**: their JITs compile more, and later, with more time to spend on it.

### Fibers beside goroutines, async and virtual threads

100,000 tasks that park on one gate, then all end once it opens: Cesia's fibers, Go's goroutines, Node's `async`
functions on one promise, Python's `asyncio` tasks on an event, Java 21's virtual threads on a latch, and Lua's
coroutines, which have no scheduler, resumed by a loop. 101 runs of each, alternated, on 2026-11-19; the time per task is
that of 100,000 tasks less that of one, divided by 100,000, and the memory per task the peak memory of the process with 100,000 tasks less
that with one, divided by 100,000:

| | 100,000 tasks | 95% interval | Per task | Memory per task |
|---|---:|---:|---:|---:|
| LuaJIT coroutines | 61 ms | 60 to 61 | 0.6 µs | 0.4 KB |
| Go goroutines | 120 ms | 120 to 121 | 1.2 µs | 2.6 KB |
| Lua coroutines | 133 ms | 133 to 134 | 1.3 µs | 1.0 KB |
| Node `async` | 169 ms | 167 to 170 | 1.3 µs | 1.3 KB |
| **Cesia fibers** | **321 ms** | 320 to 322 | **3.1 µs** | **2.2 KB** |
| Python `asyncio` | 1,075 ms | 1,072 to 1,078 | 10.0 µs | 1.4 KB |
| Java virtual threads | 1,725 ms | 1,692 to 1,751 | 16.8 µs | 2.0 KB |

```cesia allow=read,write
tasks = ["LuaJIT", "Go", "Lua", "Node", "Cesia", "Python", "Java"]
perTask = [0.6, 1.2, 1.3, 1.3, 3.1, 10.0, 16.8]
memory = [0.4, 2.6, 1.0, 1.3, 2.2, 1.4, 2.0]
fibers = plot.Of([plot.Points(perTask, memory), plot.Text(perTask, memory, tasks)],
  title = "A task that starts, parks and ends: its time and its memory", x = "microseconds per task (log scale)",
  y = "KB per task", xscale = "log", xlim = [0.4, 30], ylim = [0, 3], size = [640, 360])
plot.Save(fibers, "speed-fibers.svg") -->
```

A Cesia fiber takes a third of the time of a Python task and a fifth of a Java virtual thread to start, park and end,
and 2.6 times a goroutine; with its task it takes 2.2 KB, less than a goroutine's 2.6 KB, and more than a virtual
thread's 2.0 KB, Python's 1.4 and Node's 1.3. It took 3.4 µs and 2.1 KB on 2026-11-09, and 4.3 µs and 2.5 KB until
2026-11-08: its stacks now start at 8 slots, not 16, its body and its end make no
closure, a fiber that waits for a task leaves its own wake there, and one handler, made once, serves every fiber. Each
fiber has three stacks of its own, for values, integers and floats, beside its OCaml stack: they double when they fill,
as a goroutine's stack starts at 2 KB and is copied into a larger one. About 1 KB of the 2.2 is that OCaml stack: OCaml
starts a fiber at 64 words and doubles it at the first call of the interpreter inside it (gdb counts one growth per
fiber), so a parked fiber holds 128 words. What a goroutine doesn't pay is
the collector: OCaml's copies each live fiber out of its young heap and marks it again at each major cycle, which is
most of the time of a fiber here. Go's goroutines also run in parallel on every core; Cesia's fibers run on one, and
`--workers` gives a server every core, as [HTTP](http.md#every-core) shows.

### Texts and files

A text of 100 MB, 2.46 million lines of OCaml source: read whole from a warm [page cache](glossary.md#page-cache), a word
searched to its end with case and without, its lines joined back, and 16 MB of it written, with and without
[fsync](glossary.md#fsync). Each timed inside the program, around the one operation, 7 runs of each language alternated;
the median, and the lowest and the highest of the 7, which hold the median with a probability of 98.4%. Milliseconds:

| | Cesia | Python | Node | Go |
|---|---:|---:|---:|---:|
| read the file, its bytes | **22** (22–23) | 20 (19–25) | 19 (19–22) | 18 (17–20) |
| read it as checked UTF-8 | | 56 (51–80) | 47 (45–51) | |
| search a word, exact | **39** (38–40) | 46 (44–48) | 49 (49–52) | 7 (6–19) |
| search a word, case ignored | **41** (40–44), `fold` | 797 (761–906), `re.I` | 26 (25–28), `/i` | 3,296 (3,224–3,562), `(?i)` |
| a lower-case copy, then a search | 317 (314–366) | 100 (95–116) | 74 (73–80) | 186 (183–295) |
| join the 2.46 million lines | 218 (217–223) | 59 (58–88) | 142 (137–151) | 50 (49–53) |
| write 16 MB | **3.5** (3.5–4.0) | 6.0 (5.8–7.0) | 7.2 (6.5–8.9) | 2.6 (2.4–3.1) |
| write 16 MB, then fsync | **44** (43–75) | 60 (47–105) | 50 (45–91) | 44 (41–60) |

The same medians on a log scale; a cell left empty in the table is a `NaN`, which [plot.Points] leaves out:

```cesia allow=read,write
use std/math
operations = ["read", "as UTF-8", "search", "no case", "lowercase", "join", "write", "fsync"]
texts = [
  {Name: "Cesia", Ms: [22, math.Nan, 39, 41, 317, 218, 3.5, 44], Shape: "circle", Color: "#3a5ad9"},
  {Name: "Python", Ms: [20, 56, 46, 797, 100, 59, 6.0, 60], Shape: "square", Color: "#000000"},
  {Name: "Node", Ms: [19, 47, 49, 26, 74, 142, 7.2, 50], Shape: "triangle", Color: "#000000"},
  {Name: "Go", Ms: [18, math.Nan, 7, 3296, 186, 50, 2.6, 44], Shape: "cross", Color: "#000000"}]
textDots = [plot.Points([p + (k - 2.5) * 0.12 for p in 1..8], texts[k].Ms, label = texts[k].Name, shape = texts[k].Shape,
  color = texts[k].Color, size = 7) for k in 1..4]
textTimes = plot.Of(textDots, title = "A text of 100 MB: milliseconds, median of 7 runs", y = "milliseconds (log scale)",
  yscale = "log", xticks = 1..8, xlabels = operations, size = [660, 400])
plot.Save(textTimes, "speed-texts.svg") -->
```

Cesia's [sys.Read] reads the bytes in one text of the file's size, as fast as the others read bytes; it doesn't check
the UTF-8 (a program asks with [text.IsUtf8], 26 ms more), where Python and Node decode into their own strings.
[text.ByteFind] with `fold` ignores case as fast as it searches with it, 19 times sooner than Python's `re` and 80
times Go's `regexp`, which run a general pattern engine for it.

**Where a giant wins, and why.** Go's exact search, 7 ms, is assembly that compares 32 bytes at a time with the AVX2
instructions of the processor; Cesia's core is OCaml only, which compares 8 at a time in a 64-bit word. Node's `/i`, 26
ms, is a regular expression compiled to machine code by V8, which skips ahead by the bytes that can't start a match.
And joining lines takes 3.7 times less in Python and 4.4 in Go: the bytes are copied at the same speed, but the
profile puts most of Cesia's time in OCaml's collector, which marks the 2.46 million live lines again while the program
allocates the 100 MB of the result, where Python counts references and Go's collector runs on the other cores. The time of an fsync is the disk's, the same for all.

## A server under load

[std/http] against Node's `http` module and Go's `net/http`, each on one core, on the machine of
[Beside the giants](#beside-the-giants): the server pinned to the first core, the load client to the second, Go held to
one core with `GOMAXPROCS=1`. Each serves the same two routes, a tiny text and a small JSON object, from
`bench/http.ce`, `bench/http.js` and `bench/http.go`. `tools/http-bench.sh` ran 6 times, the three servers and the binary
before this change in turn, the order turned by one at each run, each load for 3 seconds; each cell gives the median of the 6 runs, and in parentheses the lowest and the highest, which
hold the median with a probability of 96.9%. No request failed, in any run.

| Load | Cesia | Node | Go |
|---|---:|---:|---:|
| tiny route, 10 kept connections | **66,935** (64,769–68,234) | 44,398 (43,057–45,727) | 66,676 (65,570–67,089) |
| tiny route, 100 kept connections | **64,070** (56,386–65,963) | 45,619 (42,014–51,156) | 66,140 (62,414–67,089) |
| tiny route, 1,000 kept connections | **36,200** (34,482–36,992) | 42,235 (38,249–45,212) | 54,369 (53,777–54,619) |
| JSON route, 100 kept connections | **47,728** (46,565–50,264) | 41,228 (38,300–45,993) | 52,330 (51,391–52,859) |
| a new connection per request, 10 | **23,024** (22,616–23,298) | 12,066 (11,902–12,184) | 20,578 (19,774–20,728) |
| a new connection per request, 100 | **22,973** (21,888–23,297) | 13,116 (12,663–13,791) | 20,188 (19,267–20,314) |

```cesia allow=read,write
loads = ["tiny 10", "tiny 100", "tiny 1,000", "JSON 100", "new 10", "new 100"]
served = plot.Bars(loads, [[66935, 64070, 36200, 47728, 23024, 22973], [44398, 45619, 42235, 41228, 12066, 13116],
  [66676, 66140, 54369, 52330, 20578, 20188]], label = ["Cesia", "Node", "Go"], color = ["#3a5ad9", "#999999", "#000000"])
server = plot.Of([served], title = "A server on one core: requests per second, median of 6 runs", x = "route, connections",
  y = "requests per second", size = [640, 360])
plot.Save(server, "speed-server.svg") -->
```

Requests per second, measured on 2026-11-09, the binary before this change alternating in the same runs: it answered
53,918 and 53,546 on the tiny route at 10 and 100 connections, 32,682 at 1,000, and 41,980 on the JSON route. The 99th
percentile of the latency, the time under which 99 requests of 100 are answered, at 100 kept connections on the tiny
route: Cesia 3.2 ms, Node 3.3 ms, Go 3.2 ms; at 1,000: Cesia 34.5 ms, Node 17.7 ms, Go 27.3 ms. An idle connection takes
2.3 KB in Cesia, 2.5 KB in Node and 18 KB in Go, and a server at rest 15 MB, 54 MB and 10 MB.

Cesia answers as many small requests as Go on one core, and two fifths more than Node; on new connections it is the
fastest of the three; on the JSON route it is ahead of Node by a sixth, and Go keeps a tenth: its encoder is compiled
code, where Cesia's handler and its response run partly in the interpreter. Each request's handler runs in a fiber of
its own, and each grew its stacks, which asked OCaml for the size of its heap at each growth, a tenth of the server's
time, until stacks this small were left to the checkpoints ([How Cesia works](internals.md#what-it-serves)).

**Where a giant wins, and why: 1,000 connections.** Node and Go answer more requests at 1,000 kept connections, and
Node holds its 99th percentile at half of Cesia's. One core runs Cesia's 1,000 fibers in turn: by *Little's law*, 1,000
requests waiting, answered at 36,200 a second, wait 27.6 ms each on average, so the 99th percentile can't come under
25 ms before the server answers more, and the requests in flight live through OCaml's minor collections, which copy
them to the major heap, seven times the words they copy at 100 connections. Go's goroutines take every core of the
machine by themselves, and Node's event loop keeps no stack per connection. `--workers 2` gives Cesia two cores, and
about 1.5 times the requests, as `tools/http-gate.sh` checks at each change.

```bash
tools/http-bench.sh    # each load against Node, and Go if it is there
tools/http-gate.sh     # the gate that a change to the server must pass
```

`tools/http-bench.sh` also runs 10 active connections beside 10,000 idle ones, which gives the memory of an idle
connection. `tools/http-gate.sh` runs the main loads and fails if one request fails, if Cesia answers fewer requests than
Node or than its floors, if its 99th percentile passes 10 ms, if an idle connection takes more than 4 KB, or if two
workers don't give one and a half times one process. `HTTP_GATE_SCALE=0.5` halves the floors on a slower machine.

### A framework's request beside the giants

Centauri, a framework of Cesia, answers `/hello` with a JSON of one field through its door, its session, its limits,
its shapes and its log; [std/http] alone answers the same route with nothing around it, as Go's `net/http`, Node's
`http` and the JDK's `HttpServer` (on a pool of 4 threads) do. Measured on 2026-11-27, `release` profile, each server
pinned to 4 cores and the load client (256 kept connections, 4 threads) to the 4 others, 21 measures of 2 s each, the
order turned at each round, while other work ran on the machine (load 3.0 to 5.2); the CPU is the server's over the
measure, its threads together; the median, then the lowest and the highest:

| Server | Requests a second | Cores | Requests a second per core | 99th percentile | Memory |
|---|---:|---:|---:|---:|---:|
| Centauri | 14,009 (12,735–14,770) | 0.95 | 14,702 | 29.2 ms | 51 MB |
| Centauri, main's binary before | 14,002 (8,205–14,504) | 0.95 | 14,693 | 26.3 ms | 51 MB |
| `std/http` alone | 32,674 (17,799–34,469) | 0.90 | 36,218 | 15.4 ms | 45 MB |
| Go, `net/http` | 73,141 (35,722–106,921) | 3.10 | 22,814 | 21.3 ms | 21 MB |
| Node, `http` | 39,982 (30,086–42,563) | 0.85 | 46,755 | 9.9 ms | 95 MB |
| Java, `HttpServer` | 32,967 (17,586–34,664) | 1.87 | 17,732 | 42.6 ms | 637 MB |

```cesia allow=read,write
servers = ["Centauri", "std/http", "Go", "Node", "Java"]
perSecond = plot.Bars(servers, [[14009, 32674, 73141, 39982, 32967], [14702, 36218, 22814, 46755, 17732]],
  label = ["requests a second", "per core"], color = ["#3a5ad9", "#999999"])
hello = plot.Of([perSecond], title = "/hello under load: median of 21 measures", x = "server", y = "requests a second",
  size = [640, 360])
plot.Save(hello, "speed-hello.svg") -->
```

The binary before and now answer alike: paired by round, now gave 1.01 times the requests of before (0.90 to 1.61),
ahead in 15 rounds of 21, and in a second run of 21, 1.00 (0.76 to 2.33), ahead in 11; the units of the request path
that lower now stay interpreted, as they make too few operations for their calls through OCaml ([How Cesia
works](internals.md#versions-as-a-whole-without-a-bet)). Java's `HttpServer` failed about 51,600 requests in each
measure, more than two fifths of what it was sent: it is the JDK's small server, for tools and tests, and Netty or Jetty
are what a Java server runs on: Jetty is measured below.

Measured again on 2026-11-27 with the changes to the interpreter that [How Cesia
works](internals.md#a-request-of-centauri-counted) counts, with Jetty 11 and Spring Boot 4.2 (Tomcat, virtual threads)
in place of the JDK's small server, while other jobs loaded the machine far more (load 13.4 to 22.4): each server pinned
to one core and its second thread, the load client to the other core of the pair, the same 21 rounds of 2 s. Other
processes took the cores in turns, so each server's spread is wide:

| Server | Requests a second | Cores | Requests a second per core | 99th percentile | Memory |
|---|---:|---:|---:|---:|---:|
| Centauri | 5,894 (1,920–10,952) | 0.88 | 7,186 | 128.4 ms | 48 MB |
| Centauri, main's binary before | 4,299 (2,157–10,468) | 0.90 | 4,915 | 144.0 ms | 48 MB |
| `std/http` alone | 14,269 (5,743–28,261) | 0.85 | 16,723 | 63.9 ms | 38 MB |
| Go, `net/http` | 23,589 (12,220–40,279) | 1.20 | 19,303 | 56.2 ms | 17 MB |
| Node, `http` | 13,817 (5,238–36,383) | 0.79 | 18,232 | 61.9 ms | 86 MB |
| Java, Jetty 11 | 25,842 (12,275–40,367) | 1.19 | 25,270 | 39.7 ms | 354 MB |
| Java, Spring Boot 4.2 | 14,209 (1,019–21,718) | 1.52 | 10,408 | 61.5 ms | 233 MB |

```cesia allow=read,write
servers = ["Centauri", "std/http", "Go", "Node", "Jetty", "Spring"]
core = plot.Bars(servers, [[5894, 14269, 23589, 13817, 25842, 14209], [7186, 16723, 19303, 18232, 25270, 10408]],
  label = ["requests a second", "per core"], color = ["#3a5ad9", "#999999"])
pair = plot.Of([core], title = "/hello, one core and its second thread each: median of 21", x = "server",
  y = "requests a second", size = [640, 360])
plot.Save(pair, "speed-hello-core.svg") -->
```

Paired by round, Centauri now answered 1.27 times the requests of main's binary before (0.49 to 1.91), ahead in 15
rounds of 21, and 1.22 times (0.63 to 4.21), ahead in 15, in a first run of 21 at a load of 13.8 to 32.6. The
processor's counters, which such a load moves much less, say it more firmly: under the same 256 connections, a request
of Centauri's server took 268,000 instructions of its process before and 190,000 now, 29% fewer, and 260,000 to 320,000
cycles before, 190,000 to 200,000 now (3 runs of each, alternated). No request failed. Jetty answers 1.5 times
`std/http` per core and 3.5 times Centauri: the JVM's JIT compiles its parser and the handler, where `std/http` parses
in OCaml and runs the handler in the interpreter; Spring Boot, on Tomcat, its filters and its JSON writer, answers less
than Jetty for the same work.

**Where a giant wins, and why.** Per core, Node answers 1.3 times what `std/http` does and 3.2 times Centauri: its
parser of HTTP is C, `llhttp`, and V8 compiles the handler; `std/http` parses in OCaml and runs the handler in the
interpreter. Go answers 2.2 times `std/http`, as its goroutines take the cores by themselves, where this Cesia server is
one process on one core: `--workers` gives it more, as [A server under load](#a-server-under-load) measures. A request
of Centauri takes 2.3 times that of `std/http` alone, for its session, its limits and its log, much of it in natives (a
sampling gives 33% of its time to them and 12% to the collector); the interpreter's own share, 53%, is what machine
code could take, and only where it calls OCaml less often than it computes.

## Further reading

- Craig Chambers and David Ungar, *Customization*, 1989, and the papers of Self after it on inline caches, deoptimization
  and type feedback: the ideas of Cesia's JIT.
- Urs Hölzle, Craig Chambers and David Ungar, *Optimizing Dynamically-Typed Object-Oriented Languages With Polymorphic
  Inline Caches*, 1991: the test of each function a call met, which Cesia's JIT makes for a call through a value.
- Michael J. Steindorfer and Jurgen J. Vinju, *Optimizing Hash-Array Mapped Tries for Fast and Lean Immutable JVM
  Collections*, 2015: CHAMP, the trie of Cesia's maps.
- Andreas Gal and others, *Trace-based Just-in-Time Type Specialization for Dynamic Languages*, 2009: the tracing JIT,
  which LuaJIT is, and Cesia isn't.
- Vladimir Makarov's MIR, which makes Cesia's machine code.

Each with its link in [References](references.md#the-jit) and [Values and maps](references.md#values-and-maps); [How Cesia works](internals.md#the-jit) shows the JIT inside.

## Next

Your programs run fast with nothing to write. The next chapter, [Compiling to WebAssembly](wasm.md), runs them in a web
page.
