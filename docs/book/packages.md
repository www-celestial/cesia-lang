# Packages

In this chapter you split a program into folders, use the libraries that come with Cesia, and take code from other projects.
You also meet `cesia.toml`, the file that describes a project: its name, its tasks, and what it uses.

## use

[use] brings a [package](glossary.md#package), a module of code, into a file. The name in the code is the last part of its path, followed by a dot:

```cesia
use std/encode
encode.Hex("hi") -->
encode.Base64("hi") -->
```

### as

`as` gives the package another name, which helps when two would have the same one, or when a name is long:

```cesia
use std/set as sets
s = sets.Of([3, 1, 3, 2])
sets.Items(s) -->
sets.Has(2, s) -->
```

### Where the code comes from

The first part of the path says where the code comes from:

| A use | Takes |
|---|---|
| `use std/csv` | what comes with Cesia: its libraries and the modules of the binary |
| `use src/geometry` | a folder of your project, from its root |
| `use deps/someone/project/src/x` | a folder of another project, from that project's root |

A use takes no `./`, no `../` and no quotes. The reference lists everything under `std/`: [std/sys], [std/json],
[std/http], [std/sql] and the others.

## A package is a folder

A package is all the `.ce` files of one folder, as in Go. There is no `package` line, and no import of one file. Here is a
project with two packages of its own:

```text
shop/
  cesia.toml
  src/
    main.ce
    prices/
      tax.ce
      round.ce
```

The two files of `src/prices/` are one package. Here they are, one after the other: `tax.ce` calls `cents`, a small name
of `round.ce`, without a `use`.

```cesia
(* src/prices/tax.ce *)
WithTax(price) = cents(price * 1.2)

(* src/prices/round.ce *)
use std/math
cents(x) = math.Round(x * 100) / 100

WithTax(10.25) -->
```

`src/main.ce` writes `use src/prices`, and calls `prices.WithTax(10.25)`.

- A name with a capital, `WithTax`, is public: other packages reach it as `prices.WithTax`. A name with a small letter,
  `cents`, stays inside its folder.
- A subfolder is another package: `src/prices/old/` is used as `use src/prices/old`, and named `old` in the code.

![The folders of the project shop beside the use that names each package: use src/prices for src/prices/, whose tax.ce and round.ce are one package, named prices in the code; use src/prices/old, named old; use std/csv, named csv, the copy of the project or else Cesia's own; use deps/someone/geometry/src/shapes, named shapes. use std/io is a module of the binary, with no folder.](images/packages-tree.svg)

### No name without a use

No name is seen by every file: a file sees the names of its package, the names of the packages it uses, and the words of
the language. Printing is [io.Print], of `std/io`; [list.Map] is in `std/list`, [text.Split] in `std/text`, [result.Ok] in
`std/result`. A name written without its package says which use it needs:

```cesia fails
Print(1)
```

So a package may name a function as another package does: [set.Has] asks whether a set holds an element, and [dict.Has]
whether a dictionary holds a key. In a file, no variable, parameter, function or pattern takes the name of a
package the file uses: with `use std/text`, `text = "hi"` would hide `std/text`, so it is refused when the file loads. Give
the variable another name, as `s` or `line`.

### Private names

A private name is no name of the package from outside, and the message says so:

```cesia fails
use std/encode
encode.hexDigit
```

## Names one by one

A use can list, in braces after its path, names of its package that the file then writes alone, without the package
and its dot. Here are the shapes of [std/check], the struct `Date` of [std/date], and `Ok` and `Err` of [std/result],
in a file that reads an invoice sent from outside:

```cesia
use std/check {Date as Day, Int, Record, Text}
use std/date {Date}
use std/result {Err, Ok}

Invoice = Record({Client: Text(1, 120), Due: Day(), Amount: Int(1, 1000000)})   (** What an invoice from outside holds. *)

defn read(body) Text
  (** An invoice from outside as a line: who pays, how much and by when, or what is wrong with it. *)
  match check.Read(Invoice, body)
    Ok(i) -> "$(i.Client) pays $(i.Amount) by $(date.FormatDate(date.FromUnix(i.Due)))"
    Err(wrong) -> "refused: $wrong"
  end
end

read({Client: " Ada ", Due: "2026-12-31", Amount: 120}) -->
read({Client: "", Due: "soon", Amount: 120}) -->
date.Weekday(Date(2026, 12, 31)) -->
```

Each name of the braces is the [syntax sugar](glossary.md#syntax-sugar) of its qualified name, as `a..b` is of
`list.Range(a, b)`: `Record(...)` is `check.Record(...)`, `Ok(i)` is `result.Ok(i)`, and `Day()`, imported with `as`,
is `check.Date()`. The same file, written with its packages:

```text
use std/check
use std/date
use std/result

Invoice = check.Record({Client: check.Text(1, 120), Due: check.Date(), Amount: check.Int(1, 1000000)})

defn read(body) Text
  match check.Read(Invoice, body)
    result.Ok(i) -> "$(i.Client) pays $(i.Amount) by $(date.FormatDate(date.FromUnix(i.Due)))"
    result.Err(wrong) -> "refused: $wrong"
  end
end
```

![Two columns: on the left, what the file writes, use std/check {Date as Day, Int, Record, Text}, then Record(...), Day() and check.Read(...); on the right, what Cesia reads, use std/check, then check.Record(...), check.Date() and check.Read(...), an arrow from each line to its twin. Under them: the checks, the compiler and the JIT get the right column, the same program.](images/packages-braces.svg)

When Cesia reads a file, it writes each imported name as its qualified name, and nothing else changes: the checks,
the compiler and the JIT get the program of the second form, so an imported name costs nothing when the program runs.
[cesia.SameTree], which tells whether two sources are one program, says so:

```cesia
use std/cesia
cesia.SameTree("use std/date {Date}\nd = Date(2026, 12, 31)", "use std/date\nd = date.Date(2026, 12, 31)")! -->
```

### What an imported name can be

Anything public of its package, wherever its qualified name goes: a function called or passed as a value, a value, a
struct with its static methods, an interface, a pattern (`Ok(i) ->` above), a type (`d Date`), the code of a text. The
names the braces don't list keep their package: `check.Read` above, and `date.FormatDate`. A use keeps its name for
the package, `check`, and can still take another with `as` before its braces: `use std/text as str {Upper}` gives
`Upper` and `str.Lower`.

In a type, `Int`, `Float`, `Number`, `Bool`, `Text`, `Array`, `Dict` and `Function` stay the kinds of values, though
the file imports a `Text` and an `Int` of [std/check]: in `defn read(body) Text`, `Text` is a text. A value and a type
never stand in the same place of the code, so no reader takes one for the other.

### Another name with as

`B as C` imports `B` under the name `C`. Two packages give a name the file wants from both, here `Date`, the struct of
[std/date] and the shape of a day of [std/check]: `as` gives one of them another name, and nothing is chosen in silence.
A name imported with `as` has only its new name in the file: `Day()` is `check.Date()`, and `Date` is `date.Date`.

`as` also names a thing for what it is in the file: Ceres's form has a `View`, which alone would read as any view;
`use src/form {View as Form}` calls it a form.

### One spelling per name

In a file, a name has one spelling. Listed in the braces, it is written alone, and its qualified form is refused when the
file loads; not listed, it is written with its package. So no file mixes `Text` and `check.Text`:

```cesia fails
check.Text(1, 20)
```

A name the package doesn't have is refused at the use, with the nearest one it has:

```cesia fails
use std/json {Parses}
```

The other rules, each refused when the file loads, with the message Cesia gives:

| The file | The message |
|---|---|
| `use src/shapes {point}` | `The field or method "point" is private to the package that declares it.` |
| `use src/shapes {Point as p}` | `An imported name starts with a capital: Point as P, not p.` |
| `use src/shapes {Point}` and `use src/geo {Point}` | `"Point" already names src/shapes.Point, at line 1.` and `Give one of them another name with as.` |
| `use src/shapes {Point}`, then `Point = 3`, or a parameter, a function, a struct or a pattern named `Point` | `Point is imported from src/shapes at line 1: choose another name here.` |
| `use src/shapes {Point}` in a file, and `Point = 3` in another file of its package | the same message, at the `Point` of the braces |
| `use src/shapes {Point as P}`, then `Point(1, 2)` | `Name "Point" doesn't exist.` |
| a line of code, then `use src/shapes {Point}` | `A use that names what it imports comes before the code of the file.` |
| `use src/shapes {*}` | `Expected a name, found *.` |

Braces come before the first line of code, as imports do in Go, Java and Haskell: a reader finds every name of the file
at its top. A use without braces stays free to come later, as before.

### Why there is no {*}

A use can't take every name of its package. A public name added to a package one day, say a `Badge` in Ceres's `web`,
would meet the `Badge` of a file that took all of `web`, and that file, which loaded the day before, would stop loading:
a change that should harm nobody would break working code. The style guides of other languages refuse it for the same
reason, and because a reader can't tell where a name comes from: Go's
[code review comments](https://go.dev/wiki/CodeReviewComments#import-dot), Python's
[PEP 8](https://peps.python.org/pep-0008/#imports) and
[Google's Java style](https://google.github.io/styleguide/javaguide.html#s3.3.1-wildcard-imports).

### When to import a name

- Import what the file writes often and what reads clearly alone: the components of a page (`Stack`, `Table`), structs
  (`Date`, `Invoice`), shapes (`Record`, `Text`), `Ok` and `Err`.
- Keep the package on verbs and short generic names: `list.Map`, `io.Print`, `text.Split`, `check.Read`.
  `Map(f, xs)` alone would hide that it is the list's.

`cesia check` warns of a name the braces list and the file never reads. `cesia fmt` sorts the names of the braces by
the name each takes from its package, keeps each `as`, and wraps a list longer than 120 columns, the lines after the use
two spaces in; it never moves a name between the braces and its qualified form. In Cemacs, Tab offers the names of the
packages with their package and the first line of their documentation, and accepting one adds it to the braces of its
use, or writes the use: see [Editors](editors.md).

### A page of Ceres, before and after

The page of invoices of Ceres's example, before: `web.` 25 times, `form.` 7 times.

```text
use examples/invoices/check
use src/form
use src/web
use std/plot

defn Page(p)
  clients = web.Live("clients", p)
  draft = form.New({Client: missing, Due: missing, Amount: missing}, check.Invoice)
  web.Stack([
    web.Title("Invoices"),
    form.View(draft, () -> web.Act("addInvoice", form.Values(draft), p), [
      form.Choice("Client", clients, c -> c.Id, c -> c.Name),
      form.Date("Due"),
      form.Number("Amount"),
      form.Submit("Add"),
    ]),
    web.Table(web.Pages("all", p), [
      web.Column("Number", i -> i.Number, sort = "Number", width = 120),
      web.Column("Total", i -> web.Money(i.Total), width = 140),
    ], height = 330, label = "All invoices"),
  ])
end
```

After: the components named once, at the top; the verbs and the generic names keep their package. `form.Number` stays,
since a `Number` alone reads as the kind of numbers, and `View` becomes `Form`:

```text
use examples/invoices/check
use src/form {Choice, Date, Submit, View as Form}
use src/web {Column, Live, Money, Pages, Stack, Table, Title}
use std/plot

defn Page(p)
  clients = Live("clients", p)
  draft = form.New({Client: missing, Due: missing, Amount: missing}, check.Invoice)
  Stack([
    Title("Invoices"),
    Form(draft, () -> web.Act("addInvoice", form.Values(draft), p), [
      Choice("Client", clients, c -> c.Id, c -> c.Name),
      Date("Due"),
      form.Number("Amount"),
      Submit("Add"),
    ]),
    Table(Pages("all", p), [
      Column("Number", i -> i.Number, sort = "Number", width = 120),
      Column("Total", i -> Money(i.Total), width = 140),
    ], height = 330, label = "All invoices"),
  ])
end
```

In an app, the use line names the dependency: `use deps/www-celestial/ceres/src/web {Stack, Table}`, the same rule.

## cesia.toml

`cesia new shop` makes a project: a `cesia.toml`, `src/main.ce`, a `.gitignore`, `std/`, a copy of Cesia's libraries for
this project, and `cesia.lock`, which keeps their fingerprints. `cesia.toml` says what the project is:

```toml
[project]
name = "shop"
cesia = "1.0"     # the oldest Cesia it needs
src = ["src"]     # the folders of its code: the default

[tasks.run]
file = "src/main.ce"

[tasks.serve]
file = "src/server.ce"
allow = ["read=data", "net=:8080"]
```

### Tasks

A task is a program with its permissions, which the chapter [Permissions](permissions.md) explains. `cesia do` lists the tasks,
and `cesia do serve` runs one and shows the exact command, so you can type it yourself:

```bash
cesia do
cesia do serve
```

The root of a project is the folder of the nearest `cesia.toml` above the program. Without one, it is the folder of the file
that runs.

## Code from other projects

Any project with a `cesia.toml` can give its packages to others, as a [dependency](glossary.md#dependency) of theirs:
there is no registry, no central server of packages as PyPI is for Python or npm for Node. As with Go's modules, a
dependency is a git repository and a *tag*, a name given to one commit, as `v1.2.0`. A `[deps]` table names the
repository, a tag, and the packages you take:

```toml
[deps.geometry]
from = "github.com/someone/geometry"
version = "v1.2.0"
take = ["src/shapes"]
```

Its code then writes `use deps/someone/geometry/src/shapes`, and names it `shapes`.

### cesia pkg

`cesia pkg add` writes that table for you, and fetches the code. `cesia pkg install` makes `std/` and `deps/` what
`cesia.toml` and `cesia.lock` say, for instance after a clone:

```bash
cesia pkg add github.com/someone/geometry@v1.2.0 src/shapes
cesia pkg install
cesia pkg
```

- git fetches each tag once, into a cache: another project that takes it from the same address needs no network. The
  cache knows each repository by its whole address, so two that end in the same folders, as
  `https://github.com/someone/geometry` and `file:///tmp/x/someone/geometry`, are two.
- `from` is fetched over an encrypted connection, `https://` or `ssh://` (`git@host:`), or from this machine with
  `file://`: a plain `http://` or `git://` is refused, since anyone on the way could change the code it brings.
- A project fetched is taken as plain files and folders: one that holds a link, its `cesia.toml` too, is refused before
  a byte of it is copied, since a link could bring into `deps/` any file of yours.
- A package brings its `.ce` files, without its tests, and its JavaScript modules, the `.js` files beside them that
  `js.Call` names for a page compiled to WebAssembly; a folder of `.js` files alone, as Ceres's `web`, is taken too.
- A project that has no tag yet is taken at a commit: `version` is then the whole hash of the commit, 40 hexadecimal
  digits, as `cesia pkg add github.com/someone/geometry@3f9c…` writes it. A commit never moves, as a tag can; git
  fetches that commit alone. Two projects that ask for the same one at a commit must ask for the same commit: a commit
  comes in no order, so there is no highest one to take.
- When a repository, a tag, a commit or a package isn't there, `cesia pkg` says so, and what there is:
  `github.com/someone/geometry has no tag v1.3.0; its tags: v1.0.0, v1.1.0, v1.2.0.`, or `... has no tag 1.2.0, but it
  has v1.2.0: write that.`, or `... v1.2.0 has no package "src/shape": it has src/shapes, src/units.`. git never asks
  for a password: a repository that is private, or not there, is an error at once.
- A [native package](native.md#using-one) brings its engine too, the one of this Cesia, from the package's release.
- `cesia.lock`, the [lock file](glossary.md#lock-file), keeps the commit of each tag and a fingerprint of each file. The code in `std/` and `deps/` is read only: Cesia
  checks each file the first time it reads it, so a change by hand stops the program.
- To change someone's package, fork it, then let `cesia pkg move` point the project at your fork.
- `cesia run`, `cesia do` and `cesia test` never use the network.
- Copying the code a project depends on into the project, here `std/` and `deps/`, is called *vendoring*: the program
  runs on exactly that code, and a release of a dependency changes nothing until `cesia pkg update` asks for it.

### What a dependency may do

Permissions belong to the program, not to a package: a dependency's code runs with every permission the command line
gives, as in Python, Node or Go. Read the code you take, or keep its program's `--allow` narrow, as the next chapter
shows.

## Next

Your programs have parts, and can use the parts of others. The next chapter, [Annotations](annotations.md), puts labels on
the definitions of those parts, which a program reads to find its commands, its routes and its services.
