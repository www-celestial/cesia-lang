# Commands

Every command of `cesia`, and every option. `cesia` alone prints the short form of this page.

## Exit codes

The *exit code* of a command is the number it gives back to the shell or the program that started it: `$?` in a shell.

| Code | When |
|---|---|
| `0` | all went well |
| `1` | an error stopped the program: a syntax error, a panic, a denied permission, a limit reached; or a test failed, or `cesia check` found an error |
| `2` | the command line is wrong: an unknown option, a bad value of `--limit` or `--workers`, a file that can't be read |
| `3` | an internal error of Cesia itself, a bug to report |
| `128 + N` | a second stop signal ended the program at once: 130 for INT, 143 for TERM |
| any other | the code a program gave to [sys.Exit] |

![A terminal: cesia new shop makes the project; cesia do run runs its task run, which prints Hello from shop; cesia test runs the example of src/prices/tax.ce, 1 passed; cesia check finds a name that doesn't exist, Taxd, without running anything, and its exit code is 1; cesia run of a file that isn't there says it can't read it, with the exit code 2.](images/commands-session.svg)

## cesia run

```bash
cesia run [--allow LIST] [--limit LIST] [--watch] [--workers N] [--debugger FILE] [--repl] [--cells] [--no-spec] [--no-jit] [--seed N] file.ce [args...]
```

Runs a program. The words after the file are its arguments, in [sys.Args].

| Option | What it does |
|---|---|
| `--allow LIST` | the permissions, separated by commas: `read`, `write`, `net`, `exec`, `env`, `ffi`, `debug`, `all`, each with `=` and a scope if needed. See [Permissions](permissions.md). |
| `--limit LIST` | the limits: `memory=512M`, `steps=N`, `depth=N`, `nesting=N`. See [Permissions](permissions.md). |
| `--watch` | reloads the code at each save of one of its files, without stopping the program: a change runs within 100 ms. A program that ended starts again at the next change |
| `--workers N` | serves on N processes, from 1 to 1,024, or one per logical core with `cores`, under a supervisor that starts again a worker that ends and replaces them all on HUP. See [Every core](http.md#every-core) and [How Cesia works](internals.md#on-every-core). Not with `--watch`, and not on Windows. |
| `--debugger FILE` | runs a debugger written in Cesia beside the program, and gives it the `debug` permission by itself: no `--allow debug`. `--debugger debugger` is the one that comes with Cesia. See [The prompt and the debugger](debug.md). |
| `--repl` | opens a prompt beside the program, in the package of its main file: an expression shows its value, a function defined again replaces the program's own. Without a file, a prompt on an empty program. See [The prompt and the debugger](debug.md). |
| `--cells` | runs none of the file: a session of [std/cells] on it, which [cells.Session] starts, reads the cells to run on its input and answers on its output. The cells run at the file level, as at the prompt, without the hooks of a debugger, and with the `debug` permission by itself. See [Cells](cells.md). |
| `--no-spec` | runs without the versions of each function that Cesia makes for the types it sees: the results must be the same |
| `--no-jit` | runs without native code, in the [interpreter](glossary.md#interpreter-and-jit) only |
| `--seed N` | gives [std/random] the seed N, a whole number, in place of one from the system: the same seed gives the same numbers. [random.Seed] tells the seed of a run. |

`cesia run .` runs all the files of the current folder as one program. `cesia run --repl` without a file opens the prompt
on an empty program. Without `--limit memory`, the limit is 80% of the machine's memory.

Each package of the program, once loaded, is kept in `~/.cache/cesia/load`, or `$XDG_CACHE_HOME/cesia/load`, so that the
next run doesn't read it again while its files are the same: the output stays the same. See
[The cache of loaded packages](internals.md#the-cache-of-loaded-packages).

## cesia test

```bash
cesia test [path | file.ce:isName] [--seed N] [--cases N] [--update] [--allow LIST] [--no-spec]
```

Runs the examples of the documentation and the test functions of the project, or of a folder or a file, or one test function
of a file. Ends with the code 1 when a test fails, or when a file doesn't parse, even one with nothing to run. See
[Tests](tests.md).

| Option | What it does |
|---|---|
| `--seed N` | the cases of [test.ForAll] of an earlier run again: the summary of a run that tried properties gives its seed |
| `--cases N` | how many cases each [test.ForAll] tries, 100 by default |
| `--update` | accepts the new and the changed [test.Snapshot]s of the tests that run |
| `--allow LIST` | more permissions for the tests, as for `cesia run`, beyond those a test has by default |
| `--no-spec` | runs without the versions of each function by type, as `cesia run --no-spec` |

A project is tested in units side by side: each package with its test files, and each file that stands alone, as those of
a `tests/` folder. Each unit runs in a `cesia test` of its own, as many at once as the machine has cores, each with its
share of the memory limit; the files that `serial` of `[test]` names run alone, after the others. The option
`--worker` is the one the runner gives each of those: it is not for the command line.

## cesia check

```bash
cesia check [--json] [--fix] [--stdin file.ce] [path...]
```

Reads the code and says what is wrong, without running any of it: syntax, names, the arguments of a known function, struct or
native, values that surely don't fit a type, and [results](types.md#checking-without-running-cesia-check) left unhandled. A path is a file, or a
folder with its subfolders; with none, the source folders of `cesia.toml`. A file of a source folder is read with the other
files of its package, as `use` reads them, and a test with its package; any other file stands alone, as a program. It needs
the read permission only, so checking a project from elsewhere is safe. Ends with the code 1 when there is an error; warnings
alone give 0.

It also finds what runs but is surely a mistake, as the linters of other languages do: a variable, a parameter, an import or
a private name never read, code that never runs, a condition always true, both sides of `==` the same, a key twice in a
literal, a value computed and dropped, a loop that never loops. Each mark has a code, as `W0102`, and a page that explains it:
[the error codes](../errors/index.md), or `cesia explain W0102`.

| Option | What it does |
|---|---|
| `--json` | one JSON object per line, and nothing else: `file`, `line`, `column`, `end` (the column after the span), `severity` (`"error"` or `"warning"`), `message`, `hint`, `code`, and `fixes`, each with its `title`, whether it is `safe`, and its `edits` (`line`, `column`, `endLine`, `endColumn`, `text`) |
| `--fix` | makes the safe fixes in the files, as an import to add or a `use` never read to take out, then shows what is left; it needs the write permission, which it takes only with this option |
| `--stdin file.ce` | the text of that file comes from the input instead of the disk, as an editor sends a buffer not yet saved |

`[check]` of `cesia.toml` sets the level of each check, by its code or its name: `"error"`, `"warning"` or `"off"`.

```toml
[check]
W0103 = "warning"          # unused parameters, off by default
unused-variable = "error"
```

A comment `(* allow W0102 *)` on a line, or on the line above it, keeps that line from the check.

## cesia explain

```bash
cesia explain [code]
```

Prints the page of an error code or a check, as `E0201` or `W0102`, or a check by its name, as `unused-variable`: what the
message means, code that gives it, the fix, and why. With no code, lists every code and its title. The pages are in the
binary, and on the site: [the error codes](../errors/index.md).

## cesia build

```bash
cesia build --target wasm file.ce
```

Compiles a program to WebAssembly: `file.wasm`, the module, `file.js`, its loader, and `file.sites`, the places of its
errors, beside `file.ce`, with the JavaScript modules that it calls by `js.Call`; `node file.js` runs it, and a page runs
it with `<script type="module" src="file.js">`. What it doesn't compile yet is an error at its place, with the exit code
1; a `file.js` that `cesia build` didn't write stays, and the build stops with the code 2. See
[Compiling to WebAssembly](wasm.md).

## cesia fmt

```bash
cesia fmt [--check] [path...]
```

Writes files in the style that the code of Cesia shares, and names each one it changes. A line that starts a statement is
indented two spaces for each block it is in, `defn`, `if`, `for`, `while`, `match`, `struct` or a `do` block (an `if` that
takes no `end`, as in `a if c else b`, `return x if c` or `break if c`, opens none), and a line that goes on with a statement, inside brackets or after a comma, moves with the line it continues; the body of a `do` block on a
line that starts with `then` goes two spaces in from that line, and its `end` under it; no line ends with spaces; no two blank
lines follow each other, and none starts or ends the file. Nothing else changes: not a word, not a comment, not a text, not
a `\r\n`. Before it writes a file, it checks that the code reads as the same program; a file that doesn't read stays as it
is, and is named with its error, as does one where fmt can't tell where a block ends, which is a bug of fmt. A path is a file, or a folder with its subfolders; with none, the project here, without
its `std/` and `deps/`. It needs the read and write permissions. Ends with the code 1 when a file stays as it is.

| Option | What it does |
|---|---|
| `--check` | writes nothing: names each file out of the style, and ends with the code 1 if there is one |

## cesia lsp

```bash
cesia lsp
```

A *language server*, for the editors that speak the Language Server Protocol, LSP, version 3.17: a program that an
editor starts and talks to in JSON, so that one server gives every editor the errors, the documentation and the
definitions of a language. It reads their messages on its input and answers on its output, and counts the positions in
a line in UTF-16 code units, as the protocol says. It shows what `cesia check` finds in an open file as it is typed, the documentation of the name under the
cursor, where a name is defined, and the names of a package after its dot. The editor starts it in the folder of the
project, as [Editors](editors.md) shows for each one. It needs the read permission only.

## cesia do

```bash
cesia do [task [args...]]
```

Without a task, lists the tasks of `cesia.toml`. With one, runs the tasks it needs, then it, and prints each command first.
The words after the task go to its own program, after the words of its command: `cesia do seed 10 100` runs
`cesia run seed.ce 10 100` for a task of `file = "seed.ce"`, whose program finds them in `sys.Args`; the tasks it needs
get none, and a task that runs no program of its own takes none. Each word goes as it is, never through a shell. See
[cesia.toml](toml.md).

The tasks it needs run one after the other, each as a child of `cesia do`: one that ends with a code other than 0 stops
it with that code, and one killed by a signal with 1. A stop signal, TERM or INT, that comes meanwhile goes on to the
child, and `cesia do` ends with 1 once it ended, since the tasks after it didn't run. On Linux and macOS the last task
then takes the place of `cesia do`, in the same process, as `exec` does in a shell: a supervisor such as systemd sees
the program itself, stops it with one TERM, and gets its own exit code, as from `cesia run`; killed by a signal, the
shell gives 128 and its number, 143 for TERM. Windows has no such `exec`: there the last task runs as a child too.

## cesia new

```bash
cesia new name
```

Makes a project in a new folder: `cesia.toml`, `src/main.ce`, `.gitignore`, `std/` and `cesia.lock`.

## cesia pkg

```bash
cesia pkg [install | update [label] [--to tag] | add url@tag [package...] | move old new | --check]
```

| Command | What it does |
|---|---|
| `cesia pkg` | each package, its version, and whether it is as installed |
| `cesia pkg install` | makes `std/` and `deps/` what `cesia.toml` and `cesia.lock` say |
| `cesia pkg update [label] [--to tag]` | a dependency to its newest tag, or to that one, and `std/` to this Cesia |
| `cesia pkg add url@tag [package...]` | writes a `[deps]` table and installs it |
| `cesia pkg move old new` | takes a fork instead of a repository, and rewrites the uses of the project |
| `cesia pkg --check` | the newer tags, through the network |

See [Packages](packages.md).

## cesia upgrade

```bash
cesia upgrade [--nightly]
```

Shows the notes of the newest release of Cesia, and asks before it installs it. `--nightly` takes the build of the day.

## cesia doc

```bash
cesia doc [name]
cesia doc --site [folder] [--open]
```

`cesia doc` lists the modules; with a module, such as `std/num`, its names; with a name, such as `num.Solve` or `Sort`, its
text and its examples. `--site` builds the site of the project in `site/`, or in the folder given, and `--open` opens it in
the browser. See [Tests](tests.md).

## cesia version

```bash
cesia version
```

Prints the version of Cesia.
