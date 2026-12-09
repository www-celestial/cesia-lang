# Under the hood

This page is a short look inside Cesia, for the curious: what happens between the text of a program and its output, and
why a program gets faster as it runs. You need none of it to write programs. The code lives in the repository, under
`src/`, and the [References](references.md) give the papers it follows.

## The path of a program

Cesia is an [interpreter](glossary.md#interpreter-and-jit) written in OCaml, with a JIT for what gets hot. A program goes
through these steps, each one a module of `src/lib/`:

| Step | What it makes | File |
|---|---|---|
| The lexer | the tokens: names, numbers, texts, operators, ends of lines | `lexer.ml` |
| The parser | the syntax tree: one node per expression | `parser.ml` |
| The resolver | each name tied to its place: a variable of the function, a captured one, a name of the file or of a package | `resolve.ml` |
| Inference | a type for each variable and node of a version of a function | `infer.ml` |
| The compiler | OCaml closures, one per node, which run the program | `compile.ml` |
| The JIT | machine code for the hot functions and loops | `src/jit/`, loaded when needed |

The steps run per file, when the program first needs it, and per function, when it is first called: a function that never
runs is never compiled. `cesia check` runs the first three steps and its own checks of calls and types, and never runs the
program.

![The path of total = price * (1 + tax) through Cesia: per file, when the program first needs it, the lexer makes its tokens, the parser its syntax tree and the resolver ties each name to its place; per function, at its first call, inference gives types and the compiler OCaml closures; when it gets hot, the JIT writes it for MIR, which makes machine code; a failed guard goes back to the interpreter.](images/internals-path.svg)

## Value semantics and copy-on-write

Cesia values have *value semantics*: giving a value a second name, or passing it to a function, acts as a copy, and a
change through one name never shows through the other.

```cesia
xs = [1, 2, 3]
ys = xs
ys[1] = 10
xs --> [1, 2, 3]
ys --> [10, 2, 3]
```

Copying a list at every assignment would be slow, so Cesia copies only when it must, which is called *copy-on-write*. A
write to a list, a struct or a map that one place alone holds changes it in place; a write to one that a second name
holds copies it first, once. So a loop that fills a list it alone holds never copies it.

## Maps: a hash table, then a hash trie

A map, which Cesia calls a dictionary, takes any number or text as a key and keeps its keys in the order they came in. Its
storage, in `src/lib/trie.ml`, has three forms, and a program sees none of them: the same keys, values, order, `==` and
errors in each.

- Up to 32 keys, one block: the keys beside their hashes, and the values. The maps made at one place of the code share
  their array of keys, as the structs of one kind share their shape.
- Past 32 keys, while one name alone holds the map, a hash table in the order of insertion, as Python's `dict`.
- Once a map is shared and written, as by [dict.Put], a *hash array mapped trie*: the new map and the old one share most
  of their memory, and a write copies only a path of the trie.

![A map m of 100,000 keys, then dict.Put of the key City: the new map copies the three nodes on the path of the key, the root, the node at place 17 and the node at place 4, which gets City inline, and shares the rest with m, as the node at place 12; m is unchanged.](images/maps-trie-put.svg)

## The JIT

As a program runs, the parts that run often, the *hot* functions and loops, become machine code: that is the JIT, in
`src/jit/`. You write nothing for it, and a [type](types.md) never makes code faster: the JIT finds the types itself, in
what the program does. The results, the errors and the limits are the same as the interpreter's, to the last digit.

A function is hot after 1,000 calls, and a loop after 10,000 to 20,000 turns. The JIT is a plugin, loaded when the first
function or loop gets hot, so a program that never gets hot never pays for it. It runs on x86-64, on Linux, macOS and
Windows; on arm64, as Apple's chips, it is off for now, and programs run in the interpreter, with the same results.

### What it makes

The JIT turns a hot function or loop into instructions of its own, typed, on registers, and hands them to
[MIR](references.md), a small compiler written in C, which makes the machine code. What becomes machine code:

- loops over numbers, and arrays of floats or integers read and written by index;
- functions on numbers that call each other, as a recursion;
- in a loop, maps and structs: reading their fields, computing with them, making new ones, storing them in a list;
- functions as a whole, as the handlers of a server's routes, their fields read through caches at each place of the code.

### Bets, guards and bails

Where it can't prove a type, the JIT bets on what it saw: that `p` stays a `Particle`, and `p.X` a float. Each bet is a
*guard*, a test in the machine code. When a guard fails, the program goes on in the interpreter from that statement, every
variable in its place: a *bail*. The loop gets its machine code back at its next turn. The answer is the same, a little
later.

### Calls through a value

A call of a function held in a variable, as `f(x)` where `f` came from a list, can reach a different function each time.
The interpreter notes the functions that each such call reached, at most four, and the machine code tests them in turn and
calls the one that matches. A call that reached five functions or more stays in the interpreter.

### What stays in the interpreter

- Calls of functions written in OCaml, as [text.Split] or [json.Parse], when they come too often for what the code around
  them computes, and those that wait, as on the network.
- `for x in xs` over the elements of a list, and a closure called from machine code.
- In a loop, a statement inside an if that the JIT can't make, as an `io.Print`: that statement alone goes to the
  interpreter, each time it runs.
- Under a debugger, a function that holds a breakpoint, and the code you step through.

### Seeing it

`CESIA_JIT_SHOW=1` prints what became machine code, and why the JIT didn't load; `--no-jit` runs the interpreter alone, to
compare:

```bash
CESIA_JIT_SHOW=1 cesia run app.ce
cesia run --no-jit app.ce
```

See [Environment variables](env.md) and [Commands](commands.md#cesia-run).

## Fibers and the scheduler

A [fiber](fibers.md) is a function that runs beside the others, in the same program, with its own stack. All fibers run on
one system thread, one at a time: they take turns, and never run at the same instant.

### How a fiber stops and starts

Cesia's fibers are OCaml 5's *effect handlers*. A fiber that must wait, on a channel, a timer or a socket, hands the rest
of its work, its *continuation*, to the thing it waits for, and the scheduler runs another fiber. When the thing is ready,
the fiber goes back on the queue and goes on in its turn. A new fiber takes about 2 KB of memory.

## The server

[http.Serve] is written in Cesia, on [std/net]. One fiber accepts the connections, and each connection gets a fiber of its
own, so a slow client only parks its own fiber.

### On every core

One process uses one core. `cesia run --workers N` serves on `N` processes, as nginx does: the first process opens the
listener and becomes the supervisor, which starts the workers and starts again one that ends; each worker accepts its
connections from that listener, with its own memory. The tables, rings and metrics that a program shares by name are seen
by every worker. `--workers cores` starts one worker per logical core.

## Memory and the garbage collector

Cesia doesn't free memory itself: OCaml's garbage collector does. It is generational: new blocks go to a small heap,
emptied often and fast, since most of them die young, and the others are collected little by little, so a program never
stops for long.

## Start-up

A program starts at once: Cesia reads a file when the program first needs it, compiles a function at its first call, and
loads the JIT only when something gets hot.

## The cache of loaded packages

Cesia keeps the loaded form of each package in the folder `cesia/load` of the folder of caches, `$XDG_CACHE_HOME`, or
`~/.cache` without that variable. At the next run, a package whose files are the same isn't read again from its text.
Nothing else changes: the same output, and the same errors on the same lines. The folder can be deleted at any time, as
any cache.

## Reloading code: --watch

Under `cesia run --watch`, Cesia watches the files of the program. A changed file is read again: if it has an error, the
old code stays and the error is shown; otherwise its functions and structs replace the old ones, and the values and fibers
of the program stay as they were.
