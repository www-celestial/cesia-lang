# Cesia

Cesia is a small language for solving real problems directly: a script that cleans a CSV, a web server on a database, a
program that drives other programs. It starts at once, it is safe by default, and when something goes wrong it says what
to write.

**Documentation: https://www-celestial.github.io/cesia-lang/** (in French: https://www-celestial.github.io/cesia-lang/fr/)

## Install

On Linux and macOS:

```bash
curl --proto '=https' --tlsv1.2 -fsSL https://raw.githubusercontent.com/www-celestial/cesia-lang/main/install.sh | sh
```

On Windows, in PowerShell: `irm https://raw.githubusercontent.com/www-celestial/cesia-lang/main/install.ps1 | iex`.

A release brings every C library it uses, so nothing else is installed by hand, and `cesia upgrade` later takes the next
one. [Install and first run](docs/book/install.md) tells the details, and how to build Cesia from its sources.

## A first program

A web server that says hello. Write it in `hello.ce`:

```cesia
use std/http

app = http.App() then http.Get("/hello/:name", r -> http.Plain("Hello, $(r.Params.name)!"))
http.Serve(app, port = 8080)!
```

Run it, with the right to listen on port 8080 and nothing more:

```bash
cesia run --allow net=:8080 hello.ce
```

Then, from another terminal, `curl http://localhost:8080/hello/Ana` answers `Hello, Ana!`. Without `--allow`, a program
may not touch the network, your files or other programs: Cesia stops it at that line and says what to add.

`cesia check hello.ce` reads a program and says what is wrong without running it. Every error has a code, as `E0701` for
a permission missing, and `cesia explain E0701` tells what it means and how to fix it.

## How it fits

Cesia is the language of a small family of tools that work together, each written in Cesia.
[Cepheus](https://www-celestial.github.io/cepheus/) is the database, [Centauri](https://www-celestial.github.io/centauri/)
the web framework on top of it, and [Ceres](https://www-celestial.github.io/ceres/) draws the user interface, in a browser
or in a window. [Cemacs](https://www-celestial.github.io/cemacs/) is an editor made for Cesia, and
[Ceti](https://www-celestial.github.io/ceti/) tests web apps in Firefox. Other editors work too:
[Editors](docs/book/editors.md) tells how to set up Neovim, Helix or Emacs with `cesia lsp`.

## Learn more

- [The book](docs/book/index.md) teaches Cesia from the start, one short chapter at a time, and its reference has a page
  for every name, each with examples that ran when the site was built. `cesia doc list.Sort` prints one page in the
  terminal.
- [A real program](docs/book/project.md): a web service of notes on SQLite, with its tests, from `cesia new` to a server.
- [`CHANGELOG.md`](https://github.com/www-celestial/cesia-lang/blob/main/CHANGELOG.md) says what each version brings.

Linux on x86-64 is where Cesia is tried most; each release runs its tests on Linux and macOS, and Windows is built but not
yet tested. Cesia is under the MIT License: see
[`LICENSE`](https://github.com/www-celestial/cesia-lang/blob/main/LICENSE).
