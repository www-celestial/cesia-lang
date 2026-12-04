# Permissions

In this chapter you decide what a program may touch: files, the network, other programs. A Cesia program can touch nothing
outside itself until its command line allows it: it runs in a [sandbox](glossary.md#sandbox), a place where a program has
only the rights it was given. Python, Node, Java and Go give a program every right of the user who runs it; Deno, a
runtime of JavaScript, works as Cesia does, with no right by default and `--allow` flags. You also set limits on how long it runs and how much memory it takes, so that
a program you don't trust, or a bug, can't harm the machine.

## Nothing by default

Without a permission, a program computes and prints, and that is all. A function that needs more stops the program, and the
message says what to add:

```cesia fails
use std/sys
sys.Read("notes.txt")
```

A denied permission is a bug, not an `Err`: the program asked for something it was not given, and the fix is on the command
line.

## --allow

`--allow` takes a list of permissions, separated by commas:

```bash
cesia run --allow read program.ce
cesia run --allow read=./data,write=./out program.ce
cesia run --allow net=:8080,env=HOME server.ce
```

| Permission | Allows |
|---|---|
| `read`, `read=./data` | reading files, all of them or those under a folder, and telling where they are, as [path.Abs] does |
| `write`, `write=./out` | writing, renaming and removing files, all of them or under a folder |
| `net`, `net=:8080` | the network, or listening on one port of this machine only: the address, or the one a name resolves to, is 127.0.0.1 or ::1 |
| `net=0.0.0.0:8080`, `net=[::]:8080` | listening on one port for other machines too, on every address or on one |
| `net=example.com`, `net=example.com:443` | connecting to one host, on any port or on one |
| `net=own` | listening on this machine, and connecting only to the program's own listeners while they are open, by address or `localhost`, with no name looked up: what a test gets |
| `exec`, `exec=git` | running other programs, all of them or one, with any arguments: what it runs has all its own powers, see below |
| `env`, `env=HOME` | reading environment variables, all of them or one |
| `ffi=m`, `ffi=build/libdemo.so` | loading a C library, by its name or by the exact path of its file |
| `native=cepheus` | running the engine of a [native package](native.md), by the label of its `[deps]` in `cesia.toml`: total trust, as `ffi=` |
| `debug` | the breakpoints and the code run by [std/debug]; `cesia run --debugger` and `cesia run --repl` give it by themselves, with no `--allow` |
| `all` | everything |

![What cesia run --allow read=./data,write=./out program.ce opens: reading files under ./data and writing files under ./out; every other file, the network, other programs, environment variables, C libraries, the engine of a native package and the breakpoints stay closed. The program computes and prints always; exec, ffi and native are total trust.](images/permissions-allow.svg)

### This machine or the network

A server listens on 127.0.0.1 by default, which only programs of the same machine reach, and `net=:8080` allows that alone.
To take connections from other machines, as from a phone on the same wifi, the server listens on `0.0.0.0` (every address
of the machine), and the permission names that address too:

```bash
cesia run --allow net=0.0.0.0:8080 server.ce
```

where `server.ce` calls `http.Serve(app, host = "0.0.0.0")`. Under `net=:8080`, that listen is denied, and the message says
which permission to write.

### As narrow as you can

A permission after `=` is as narrow as you can make it. Give that one, by the
[principle of least privilege](glossary.md#principle-of-least-privilege): a program that reads its data from `./data` needs
`read=./data`, not `read`. Reading outside the folder is denied as if nothing had been given. A folder holds a path by where
it leads, its links followed: a link in `./data` that points outside it is denied too, as is writing a new file through one.
A folder written from the root holds the same files as the folder written from the current one: `read=/home/me/data` and
`read=data`, run from `/home/me`, allow the same reads.

An act on a [symbolic link](glossary.md#hard-and-symbolic-links) itself, [sys.ReadLink], [sys.Remove] or [sys.Rename],
checks where the link is, not where it points: a program can clean up a link of its folder that points out of it. A
[hard link](glossary.md#hard-and-symbolic-links) is not a path that leads somewhere: it is the same file under a second
name, and every write through it writes that file. So [sys.Link] needs the write permission on its target as well as on the
new name, and a program allowed to read a file can't make itself a name of it that it may write.

Another program of the machine can swap a folder of a path for a link between the check and the act: someone else who
may write the folder, or the program's own workers. On Linux, under a folder of `read=` or `write=`, the act opens its
file or its folder from the folder of the grant with *openat2*, a system call of Linux 5.6 and later that tells the
kernel to keep the whole walk of the path below that folder: a link, or a `..`, that leads out makes the open fail in
the same call, so a swap can't lead the act out, and the act is then done through what was opened. A path that leaves
and comes back in, as through an absolute link to a file of the same folder, is then opened where it leads, once
checked; a grant that names a file, as `read=notes.txt`, opens that file itself, where its path leads. Where openat2 is
missing, on an older Linux or under a filter of system calls that refuses it, as in some containers, the act is checked
a second time where the system holds the file or the folder it opened, then done through that open one, to the same end.
Either way, a file is emptied only once it is seen inside. On macOS and Windows the act is on the path as it was
checked: there, give a folder that no one else may write. [sys.RemoveTree] and [sys.CopyTree] go further on every system
but Windows: they walk by the folders they hold open, never by paths made again.

Permissions say what the program may touch; the other people of the machine are kept out by the modes of the files. What
holds a secret, keys or a session, is written with `private = true`, which [sys.Write] and [sys.Mkdir] take: the file or
the folder is then its owner's alone from its first byte (see [Yours alone](files.md#yours-alone)).

## ffi is total trust

A C library, called through the [foreign function interface](glossary.md#foreign-function-interface), runs outside
Cesia's checks: it can read any file, open any connection, and break the memory of the program.
`ffi=NAME` gives a program everything for that library, so give it only to libraries you trust, as the ones Cesia's own
modules use. `native=LABEL` is the same trust, for the OCaml engine of a [native package](native.md).

`exec=PROGRAM` is a trust of the same kind. Cesia checks the name of the program it starts, never what that program does:
it runs with every power of the person, with the arguments the program gives it, outside `read=`, `write=` and `net=`.
`exec=git` lets a program run `git` with any arguments, `-c` options too; `exec=firefox` or another browser lets it open
any file, write anywhere through the browser's own options and reach any host; `exec=sh`, `exec=bash`, `exec=python3` and
`exec=cesia` run any code at all. Give `exec=` only for a program you would let do what the whole program may not.

## A task keeps its permissions

Typing permissions each time is slow and error-prone. A task of `cesia.toml` writes them once, next to the file it runs:

```toml
[tasks.serve]
file = "src/server.ce"
allow = ["read=data", "write=data/uploads", "net=:8080"]
limit = "memory=1G"
```

`cesia do serve` runs it, and prints the exact `cesia run` command first. A reader of the project sees in one place what each
program may do.

## --limit

`--limit` stops a program that goes too far, with `Limit "memory" reached.` and the line where it was:

```bash
cesia run --limit memory=512M,steps=10000000 program.ce
```

| Limit | Stops the program when |
|---|---|
| `memory=512M` | it holds more memory than that: `K`, `M` and `G` are its units |
| `steps=1000000` | it has run that many steps, as a loop that never ends: a step is a call or a turn of a loop, and a native counts about one step per 16 values it makes. The message names the step past the limit: the loop, the native, or the function a call enters, at its line, then the call |
| `depth=10000` | calls inside calls go deeper than that: the default is 10,000 |
| `nesting=600` | code, JSON or values are nested deeper than that: the default is 600 |

### The defaults

Without `--limit memory`, a program may take at most 80% of the machine's memory, so that one large array can't freeze it.
A function that calls itself forever stops at the depth limit, with the function it enters, at its line, then the calls
that led there, as Python names the frame being entered:

```cesia fails
forever(n) = forever(n + 1) + 1
forever(1)
```

### Where the limits come from

The steps and the depth are counted by the interpreter and by the machine code of the JIT alike, so a limit stops a
program at the same step whichever runs it; the memory is the heap of OCaml, looked at every million steps and before
each large allocation, as [How Cesia works](internals.md#memory-and-the-garbage-collector) explains. A limit reached
stops the program with exit code 1. In a fiber, a memory or nesting limit stops that fiber only, as the request of a
server; the steps belong to the whole program.

## What Cesia's own commands may touch

The commands of `cesia` that run Cesia code, as `cesia check` or `cesia lsp`, run it with these permissions only:

| Command | Its permissions |
|---|---|
| `cesia check`, `cesia lsp` | `read` |
| `cesia fmt` | `read,write` |
| `cesia pkg` | `read,write,exec=git,env=HOME,env=XDG_CACHE_HOME,net,ffi=ssl,ffi=crypto` |
| `cesia doc --site` | `read`, `write` in the site's folder, the cache and the folder of the book's programs, `exec` of this `cesia` and of the system's opener of pages, `env=CESIA_CORES` |
| `cesia upgrade` | `read,write,net,exec,env=HOME,env=CESIA_RELEASES,ffi=ssl,ffi=crypto,debug` |
| `cesia test` | per test, as below |

`cesia pkg` reaches the network itself for one thing: the engine of a [native package](native.md#using-one) and its
plugins, over https alone, redirects included, and checked against the fingerprint its release lists; `git` fetches the sources.

A test of `cesia test` may read the project, write in its own temporary folder, and use `net=own`; the `allow` of `[test]`
in `cesia.toml` and `--allow` add to that, as [Tests](tests.md) shows.

## Running someone else's code

Permissions and limits together make it safe to run a program you just downloaded:

- run it first with no `--allow`: each message says what it wants, one at a time;
- give the narrowest permission for each, a folder or a port;
- add a `--limit memory` and `steps` while you look at what it does.

## Next

Your programs touch only what you allow. The next chapter, [Files](files.md), reads and writes files, lists folders, runs other
programs, and reads the clock.
