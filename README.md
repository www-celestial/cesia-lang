# Cesia

A small language for solving real problems directly: a script that cleans a CSV, a web server on a database, a program that
drives other programs. It starts at once, it is safe by default, and when something goes wrong it says what to write.

**Documentation: https://www-celestial.github.io/cesia-lang/** (in French: https://www-celestial.github.io/cesia-lang/fr/)

The family: [Cesia](https://www-celestial.github.io/cesia-lang/) (the language) · [Cemacs](https://www-celestial.github.io/cemacs/) (the editor) ·
[Cepheus](https://www-celestial.github.io/cepheus/) (the database) · [Ceti](https://www-celestial.github.io/ceti/) (the browser driver).

```cesia
use std/http

app = http.App() then http.Get("/hello/:name", r -> http.Plain("Hello, $(r.Params.name)!"))
http.Serve(app, port = 8080)
```

## Install

```bash
curl --proto '=https' --tlsv1.2 -fsSL https://raw.githubusercontent.com/www-celestial/cesia-lang/main/install.sh | sh    # Linux and macOS
irm https://raw.githubusercontent.com/www-celestial/cesia-lang/main/install.ps1 | iex                                    # Windows, in PowerShell
cesia upgrade              # later: the newest release, after its notes and a question
cesia upgrade --nightly    # a build of main between releases, made by hand
```

A release holds the binary and every C library its libraries use, in `~/.cesia/lib/`: OpenBLAS for BLAS and LAPACK (macOS has
its own), libsodium, SQLite, OpenSSL 3.5, its long-term version, and on Linux and macOS ngtcp2, the QUIC of HTTP/3, and
libvips 8.18 with its codecs, for std/image.
Nothing else is installed by hand. From 1.0, the first number of a version rises when a change can break a program, the
middle one when something is added, and the last one for a fix. [`CHANGELOG.md`](https://github.com/www-celestial/cesia-lang/blob/main/CHANGELOG.md) says what each version brings,
and the notes of a release come from the messages of its commits.

From the sources, with OCaml 5.5 and dune:

```bash
dune build --profile release
ln -s "$PWD/_build/default/src/bin/main.exe" ~/.local/bin/cesia
ln -s "$PWD/_build/default/src/bin/main.exe" ~/.local/bin/ce      # optional: the short name of the same binary
```

Such a binary says `cesia 1.3.0+dev`: `git pull` and `dune build` update it, not `cesia upgrade`. `ce` and `cesia` are one
program, as `vi` and `vim`: `ce run file.ce` is `cesia run file.ce`.

## Read the book

The book teaches Cesia from the start, in 33 short chapters, and the reference has a page for every name, each with examples
that ran when the site was built: **https://www-celestial.github.io/cesia-lang/**. It follows `main`, and each push publishes
it again.

The chapters are plain Markdown, in [`docs/book/`](docs/book/index.md). From a clone, `cesia doc --site --open` builds the same site in
`site/` and opens it, and `cesia doc list.Sort` or `cesia doc num.Solve` prints one page in the terminal.

## Check without running

`cesia check` reads the source folders of a project and says what is wrong, without running a line of it: names that don't
exist, calls with the wrong arguments, values that can't fit a type, and results whose `Err` would go unseen. It needs the read
permission only. `cesia check --json --stdin file.ce` takes an unsaved buffer from the input and writes one object per line,
for an editor to show each error on its line.

## Editors

`cesia lsp` is a language server: an editor that speaks the Language Server Protocol shows the errors of `cesia check` as you
type, the documentation under the cursor, the definition of a name and the names after a package's dot.

Neovim and Vim: copy `tools/editors/nvim/` into `~/.config/nvim/`; from Neovim 0.11, `vim.lsp.enable('cesia')` in `init.lua`
starts the server.

Emacs: add `(load "/path/to/cesia/tools/editors/cesia-mode.el")` to your `init.el`; `M-x eglot` starts the server.

Helix, and why not yet Zed and VS Code: [Editors](docs/book/editors.md).

## Limits

- Arrays have two dimensions at most.
- Linux on x86-64 is the verified platform. A release, and the nightly made again at each push to `main`, runs the tests
  on Linux and macOS before it builds; Windows is built, not tested.

## License

Cesia is under the MIT License: see `LICENSE`.
