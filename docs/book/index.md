# Cesia

Cesia is a small language for solving real problems directly. Use it for:

- a script that cleans a CSV;
- a web server on a database;
- a program that drives other programs.

It starts at once and is safe by default, and when something goes wrong it says what to write.

```cesia
use std/io
io.Print("Hello from Cesia")
```

This book teaches Cesia from the start. Every example on these pages ran when the site was built, and the text under it is what
it printed. When the site builds, an example that gives another result stops the build, so the book can't drift from the
language.

## Basics

Where to find the first things you need:

- Install Cesia and run a first program: [Install and first run](install.md).
- Start a project with `cesia new`: [A project](install.md#a-project).
- Numbers, texts and names: [Values and names](values.md).
- `if`, `for` and `while`: [Choices and loops](choices.md).
- Write a function: [Functions](functions.md).
- Lists: [Lists and arrays](lists.md). Values under names: [Maps](maps.md). Texts: [Texts](texts.md).
- Handle an error: [Errors](errors.md).
- Read and write a file: [Files](files.md).
- Read and write JSON or CSV: [JSON and CSV](json.md).
- Make a web server, with its routes: [An application](http.md#an-application).
- Call a web API: [The client](http.md#the-client).
- Keep data in a database: [SQLite](sqlite.md).
- Test your code: [Test functions](tests.md#test-functions).
- All of it in one program, a small web service: [A real program](project.md).

## How to read it

- Read the chapters in order the first time: each one uses what the ones before it showed.
- Type the examples yourself, in a file or in your editor. Change them and run them again: that is the fastest way to learn.
- A name in the text leads to its page in the reference: [io.Print], for instance, or the keyword [match].
- Press `/` to search, `n` and `p` to turn the pages, and `?` to see every key.

## Contents

1. [Install and first run](install.md): Cesia on your machine, a first program, a project.
2. [Values and names](values.md): numbers, texts, true and false, missing, and how names work.
3. [Texts](texts.md): cutting, joining and searching texts.
4. [Lists and arrays](lists.md): from 1, ranges, sorting, sums and matrices.
5. [Choices and loops](choices.md): `if`, `for`, `while` and `match`.
6. [Functions](functions.md): your own functions, and those that take functions.
7. [Maps](maps.md): values under names, counting, nested dictionaries.
8. [Structs](structs.md): shapes declared once, defaults, methods, `From` and `Fields`.
9. [Errors](errors.md): `Ok` and `Err`, `?` and `!`, steps on results, and bugs.
10. [Types](types.md): types on fields, parameters and results, `?` for missing, interfaces.
11. [Packages](packages.md): `use`, folders as packages, `cesia.toml`, tasks, code from other projects.
12. [Annotations](annotations.md): labels above definitions, `Collect` and `Wrap` inside them, `program.Collected`,
    and services by name with `std/inject`.
13. [Permissions](permissions.md): `--allow`, `--limit`, and the permissions of a task.
14. [Files](files.md): reading, writing, folders and paths, arguments and flags, other programs, the clock and local time.
15. [Data](data.md): comprehensions, groups, counts and ranks, tables of columns from a CSV file, random samples.
16. [Numbers and algorithms](numbers.md): std/math, std/num and LAPACK, the classic algorithms, sets, queues and heaps,
    and what each costs.
17. [Graphs](graphs.md): lines, points, bars, histograms, heatmaps and densities as values, and animations of them,
    drawn to SVG, and the methods each step follows.
18. [3D objects](3d.md): parts made of triangles, boxes, cylinders, cones, spheres and STL files, moved and turned,
    lit and shaded, with their edges and a camera, as a CAD program shows them, and how each step works.
19. [Numerical methods](numerical.md): the zero of a function, its minimum, differential equations, integrals and
    sparse systems, with what each method promises.
20. [Statistics](statistics.md): the laws of probability as values, their densities, tails, quantiles and draws, Monte
    Carlo means with their intervals, the special functions under them, with what each method promises.
21. [JSON and CSV](json.md): reading, writing, and checking what comes in; CBOR, the binary data of passkeys.
22. [HTTP](http.md): a web server with routes and JSON, tested without the network, live screens, and the client.
23. [Cryptography](crypto.md): hashes, passwords, encryption with a key or for someone, signatures, through libsodium,
    and the RSA and ECDSA of ID tokens and passkeys, through OpenSSL.
24. [Fibers](fibers.md): several things at once, `Spawn`, `Wait`, `Pmap` and channels.
25. [SQLite](sqlite.md): tables, rows, queries with `?`, transactions and rows as structs.
26. [SQL servers](sql.md): PostgreSQL, MySQL and MariaDB through the same calls, chosen by the URL; errors with
    one set of codes, transactions that retry, batches, COPY, notifications, and TLS that a man in the middle can't undo.
27. [Tests](tests.md): examples in the documentation, test functions, properties, snapshots, `cesia test`, and a site
    for your project.
28. [The prompt and the debugger](debug.md): `--repl` beside a running program, breakpoints, stops on errors, fix and continue.
29. [Cells](cells.md): a notebook in a `.ce` file, cells that run again when what they read changes, a session,
    sliders, and a page to share.
30. [Compiling to WebAssembly](wasm.md): `cesia build --target wasm`, a program in a page and in Node with the
    same output and errors, what it compiles, and how.
31. [C and C++](c.md): libraries of the system, their types, memory, callbacks, and C++ through a C layer.
32. [Native packages](native.md): a package's engine in OCaml, compiled once, its permission, and how to write one.
33. [A real program](project.md): a web service of notes on SQLite, with its tests, from `cesia new` to a server.
34. [Solving a real problem](duplicates.md): which files of a folder are duplicates, in seven steps, from the first
    measure to the proof that it is solved: properties and the birthday bound.
35. [Images](images.md): photos and drawings read, resized, cropped, turned, marked and written in the formats of the
    web, without their place unless kept, by libvips in a worker that a hostile file can't leave.

Appendices, to look things up:

- [Commands](commands.md): every command of `cesia` and every option.
- [Editors](editors.md): the errors, the documentation and the definitions in Neovim, Helix and Emacs, through `cesia lsp`.
- [cesia.toml](toml.md): every table and key of a project's file.
- [Environment variables](env.md): those that Cesia reads.
- [Error messages](messages.md): every message Cesia can print, where it comes from, and what to do.
- [Modules for tools](tools.md): std/cesia, std/syntax, std/columns, std/sqlite3, std/vips and std/debug, which Cesia's own tools
  are written with.
- [PostgreSQL](postgresql.md) and [MySQL and MariaDB](mysql.md): what std/sql does on each server, its URL, logins,
  types and what only it has.
- [Under the hood](internals.md): a short look inside Cesia, for the curious: the path of a program, maps, the JIT,
  fibers, the server on every core and start-up.
- [Words](glossary.md): the names of the ideas of this book, as programmers say them, each with its chapter.
- [References](references.md): the papers, standards and books Cesia follows, each with what it took from them.

The reference, under [Reference](ref/index.html), lists every module, every name and every keyword, each with its examples.
