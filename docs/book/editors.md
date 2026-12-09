# Editors

Any editor works, since a program is a text file. An editor that speaks the
[Language Server Protocol](https://microsoft.github.io/language-server-protocol/) does more with
[cesia lsp](commands.md#cesia-lsp), a language server that comes in the binary:

- what [cesia check](commands.md#cesia-check) finds, under the code, as you type: a name that doesn't exist, a call with the
  wrong arguments, a result left unhandled, each with its code and a link to [its page](../errors/index.md), and its fixes
  as quick fixes;
- the documentation of the name under the cursor, `list.Map` or a function of your own;
- where a name is defined, in your project;
- the names of a package after its dot: `list.` lists `Map`, `Filter` and the others.

The editor starts `cesia lsp` in the folder of the project, the one that holds `cesia.toml`, and talks to it on its input and
output. The server reads the files and never writes one. Below, each editor's few lines of configuration.

## What the server speaks

The protocol is LSP 3.17: messages of JSON, each after a `Content-Length` header. `cesia lsp` answers `initialize`,
`shutdown` and `exit`; it takes the whole text of a file at each change, `textDocument/didOpen`, `didChange`, `didSave`
and `didClose`, and checks the files that changed once the editor has been quiet for 50 ms, so typing checks once, then
sends `textDocument/publishDiagnostics`, the marks under the code, each with its `code` and the page of that code in
`codeDescription`. It answers `textDocument/codeAction` with the fixes of the marks of a range, each a `quickfix` whose
edit the editor makes, the safe ones preferred. It answers `textDocument/hover` with the documentation
of a name, `textDocument/definition` with its place, and `textDocument/completion`, after a `.`, with the names of a
package. Positions count UTF-16 code units, as the protocol does, so a line with an emoji is marked at the right place.

## Neovim

The sources of Cesia hold `tools/editors/nvim/`: copy it into `~/.config/nvim/`. It gives Neovim the file type, the colours,
and `lsp/cesia.lua`, the configuration of the server. Then one line in `init.lua` starts the server on each `.ce` file, from
Neovim 0.11:

```lua
vim.lsp.enable('cesia')
```

Without the copy, the same in `init.lua`:

```lua
vim.filetype.add({ extension = { ce = 'cesia' } })
vim.lsp.config('cesia', { cmd = { 'cesia', 'lsp' }, filetypes = { 'cesia' }, root_markers = { 'cesia.toml', '.git' } })
vim.lsp.enable('cesia')
```

`K` shows the documentation under the cursor, `Ctrl-]` goes to a definition, and `Ctrl-X Ctrl-O` completes after a dot.

## Helix

In `~/.config/helix/languages.toml`:

```text
[language-server.cesia]
command = "cesia"
args = ["lsp"]

[[language]]
name = "cesia"
scope = "source.cesia"
file-types = ["ce"]
roots = ["cesia.toml"]
block-comment-tokens = { start = "(*", end = "*)" }
indent = { tab-width = 2, unit = "  " }
language-servers = ["cesia"]
```

Helix has no grammar of Cesia, so it doesn't colour the code; the errors, `Space k` for the documentation and `g d` for a
definition work.

## Emacs

`tools/editors/cesia-mode.el` is the mode of Cesia: add `(load "/path/to/cesia/tools/editors/cesia-mode.el")` to `init.el`.
It tells Eglot, the client that comes with Emacs, how to start the server: `M-x eglot` in a `.ce` file starts it.

## Cemacs

[Cemacs](https://www-celestial.github.io/cemacs/), an editor written in Cesia, starts `cesia lsp` by itself, with no
configuration, for the definition of a name, `M-.`, and its documentation, `C-c c i`; the errors under the code come
from [cesia check](commands.md#cesia-check), which it runs itself. [Its book](https://www-celestial.github.io/cemacs/names.html)
tells the rest.

![Cemacs after C-c c i on list.Map in a file of Cesia: the list Doc of list.Map(f, xs) with its signature, list.Map(f, xs), its text, Applies f to each element, keeping the shape, and its example, list.Map(it * 2, [1, 2]) --> [2, 4], as cesia lsp gives them; a Filter prompt under it.](images/editors-cemacs.png)

## Zed and VS Code

Both start a language server only through an extension of their own, and Cesia has none yet. Zed's also needs a grammar of
Cesia, which doesn't exist. Until there is one, use one of the editors above.
