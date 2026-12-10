# cesia.toml

Every table and every key of `cesia.toml`, the file at the root of a project. It is written in TOML, a format of tables
in brackets and `key = value` lines, and Cesia reads a strict subset of TOML 1.0: texts, `true` and `false`, and lists of
texts. A file that Cesia accepts means the same to any TOML reader, and anything else is an error on its line, never a
guess. A key that Cesia doesn't know stops `cesia do` with its line, so a typo can't go unseen. The keys of `[site]` are the exception: `cesia doc --site` reads them, and it is
the one that checks them.

![A cesia.toml, each of its tables beside the command that reads it: the table project for every command, deps.ceres for cesia pkg and use deps/www-celestial/ceres, tasks.serve for cesia do serve, test for cesia test, site for cesia doc --site.](images/toml-sections.svg)

## `[project]`

```toml
[project]
name = "shop"
cesia = "1.0"
src = ["src"]
native = ["sodium"]
```

| Key | What it says |
|---|---|
| `name` | the name of the project |
| `cesia` | the oldest Cesia it needs: an older one stops at once, and says to run `cesia upgrade` |
| `src` | the folders of its code, `["src"]` when it is left out: what another project takes without `take`, and what `cesia doc` and `--site` read |
| `native` | the C libraries it loads: each task that runs a file gets `ffi=` for each of them |

## `[native]`

The engine of a [native package](native.md): OCaml compiled once, which runs the natives of one of the project's packages.

```toml
[native]
package = "cesia/echo"
natives = ["reverse", "later"]
engines = "https://github.com/someone/echo/releases/download/{version}/"
plugins = ["echo_more"]
```

| Key | What it says |
|---|---|
| `package` | the package whose files see the natives, as a path from the root |
| `natives` | their names, each a private name: the engine `native/NAME-TAG.cmxs` must register exactly these |
| `engines` | where each release of the package keeps its engines and their list, an `https://` address in which `{version}` is the tag: `cesia pkg` fetches the engine of the Cesia that runs it ([Publishing the engines](native.md#publishing-the-engines)) |
| `plugins` | the plugins that the engine loads beside it, each a name, kept by each release as the engine is, `NAME-TAG.cmxs` and `NAME-engines.txt`: `cesia pkg` brings them with the engine ([Plugins beside the engine](native.md#plugins-beside-the-engine)) |

## `[tasks.NAME]`

A task is a program to run with its permissions, a command, or a group of other tasks. `cesia do NAME` runs it.

```toml
[tasks.serve]
file = "src/server.ce"
allow = ["read=data", "write=data", "net=:8080"]
limit = "memory=1G"
watch = true
needs = ["test"]

[tasks.test]
run = ["tests/run.sh"]

[tasks.all]
needs = ["test", "serve"]
```

| Key | What it says |
|---|---|
| `file` | the Cesia file to run, or `"."` for all the files of the root as one program |
| `allow` | its permissions, as `--allow` takes them, one per text |
| `limit` | its limits, as `--limit` takes them, in one text |
| `watch` | `true` to reload at each save, as `--watch` |
| `workers` | the workers of a server, as `--workers` takes them, in a text: `"4"` or `"cores"`; not with `watch` |
| `run` | a command and its arguments, run as they are, without a shell; a task has `file` or `run`, not both |
| `needs` | the tasks to run first, in order; a task with only `needs` is a group |

## `[test]`

What `cesia test` gives every test of the project, beyond its defaults: reading the project, writing in its own temporary
folder, and `net=own`.

```toml
[test]
allow = ["net=example.com:443", "exec=git"]
timeout = "30"
serial = ["tests/db"]
skip = ["tests/e2e"]
```

| Key | What it says |
|---|---|
| `allow` | more permissions, as `--allow` takes them, one per text |
| `timeout` | the seconds a test may take, as a text: `"10"` without it |
| `serial` | the files and folders whose tests share something, as a port or a database, and run alone, after the others |
| `skip` | the files and folders that `cesia test` leaves out, unless its path is in one of them: `cesia test tests/e2e` runs those |

## `[deps.LABEL]`

A project whose packages this one takes. `cesia pkg add` writes the table.

```toml
[deps.geometry]
from = "github.com/someone/geometry"
version = "v1.2.0"
take = ["src/shapes"]
```

| Key | What it says |
|---|---|
| `from` | the repository, without `https://` |
| `version` | a tag of it, or the whole hash of a commit for a project that has no tag yet |
| `take` | the packages taken, as paths from its root; without it, every package of its `src` |

## `[site]`

What `cesia doc --site` writes on each page.

```toml
[site]
title = "Shop"
source = "https://github.com/someone/shop/blob/main/"
color = "#0c8599"
```

| Key | What it says |
|---|---|
| `title` | the name at the top of each page |
| `source` | the start of a link to the code, an `https://` or `http://` address: a name's page links to its file and line. Its host, owner and name are the place of the project, so the book's examples can use its packages as another project does: see Tests, A site for your project |
| `color` | the color of the project, `#rrggbb`, from which the site makes its colors at AA contrast: see [Tests](tests.md#colors) |

Beside the title, each page names the version of the project's last release: the first heading of its `CHANGELOG.md`
that has a date, `## 0.5.0 (2026-12-10)`, one still `(unreleased)` passed over. Without one, it names the Cesia that
built the site.
