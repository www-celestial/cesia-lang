# Annotations

An annotation is a label written above a definition, as `@Command("greet")` above a function, that the program reads
later: a tool finds its commands, a web framework its routes, a container its services, and nobody keeps a list of them
by hand. In this chapter you use one, write your own from start to end for a small command-line tool, put labels on
values, structs, fields and parameters, replace a function at load, and give services to the functions that ask for
them.

## Use one

[std/inject] declares two annotations: `@Service` marks a value as a service, and `@Maker` marks a function that makes
one from other services. [inject.Of] finds them all and makes each once:

```cesia
use std/inject {Maker, Named, Service}

@Service
Rate = 0.2

@Maker
NewTax(rate) = price -> price * rate

tax = inject.Of()!.Services["tax"]
tax(150) -->
```

The label goes on the line above the definition. It changes nothing in it: `Rate` is still `0.2`, and `NewTax` is still a
function you can call. What the label adds is a note that the program can ask about. Here `inject.Of` asks, finds that
`NewTax` makes `tax` (a maker is named `New` and the name of what it makes, as Go names its constructors) and that its
parameter `rate` asks for the service `rate`, and calls it once.

An annotation is a public name like any other: `use std/inject {Service}` brings it in, as for a function, and then the
label is written `@Service`. Without the braces it is written with its package, `@inject.Service`.

## Create one: a command-line tool

A tool with commands, as `git` has `commit` and `log`, needs a list of its commands. With an annotation, each command says
it is one where it is written.

### Declare it

`annotation` declares one. It is a struct: its fields hold what a label says, here the name of the command and its
help. `on [defn]` says where it may go, here above a function. Inside it, `Collect` says what to make of each label:

```cesia
use std/program
use std/text
use std/value

annotation Command on [defn]
  (** A command of the tool: its name, its help, and the function under it. *)
  Name Text
  Help Text = ""

  defn Collect(label, f)
    {Name: label.Name, Help: label.Help, Run: f}
  end
end
```

`label` is the label's value, as `Command("greet", Help = "Says hello.")` makes it, and `f` the function under it.

### Label the commands

```cesia
@Command("greet", Help = "Says hello.")
greet(args) = "hello $(args[1])"

@Command("count", Help = "Counts its arguments.")
count(args) = "$(value.Len(args)) arguments"
```

The main argument goes by position, the others by name, with a capital as every field: `Help = ...`.

### Read the list

[program.Collected] gives what `Collect` made for each label of `Command`, in the order the program loaded them. The tool
picks the command its first argument names, or prints the help:

```cesia
defn tool(args)
  commands = program.Collected(Command)
  if value.Len(args) == 0
    return text.Join("\n", ["$(c.Name): $(c.Help)" for c in commands])
  end
  for c in commands
    if c.Name == args[1]
      return c.Run([a for a in args[2..value.Len(args)]])
    end
  end
  "no command $(args[1])"
end

tool(["greet", "Ada"]) -->
tool(["count", "a", "b"]) -->
tool([]) -->
```

The last line of the tool gives it the arguments of its command line:

```cesia norun
use std/io
use std/sys
io.Print(tool(sys.Args))
```

```text
$ cesia run tool.ce greet Ada
hello Ada
$ cesia run tool.ce
greet: Says hello.
count: Counts its arguments.
```

A new command is one more labelled function, in this file or in any package the tool uses: the list follows.

### What runs, and when

![The parts of an annotation over time: at load, the uses first, then tool.ce, each @Command(...) is noted and nothing of it runs, but a Wrap, which replaces its function there; main runs; the first program.Collected(Command) calls Collect once per label, offline, in the order of load, and keeps the list; the tool calls c.Run(["Ada"]), which Cesia never calls itself; the program ends.](images/annotations-timeline.svg)

- **At load**, Cesia notes each label and checks it: a name that is no annotation, a place its declaration doesn't allow,
  the same label twice, each stops the program at the label's line (see [Errors at load](#errors-at-load)). Nothing of
  the annotation runs but its `Wrap`: a program that never asks pays nothing more. A plugin that comes with Cesia,
  `cesia_docs.cmxs`, reads the labels: if it doesn't load, the program stops at a label rather than run a function
  without its `Wrap`.
- **At the first question**, `program.Collected(Command)` makes each label's value and calls `Collect` on it, once, and
  keeps the list: a second question gives the same list at once.
- **`Collect` runs offline**: no file, no network, no process, no environment, and at most 10,000,000 steps. What it makes
  is the same on every machine, and a start can't hang on it. It describes; the program acts.
- **`Run` is never called by Cesia.** It is a value in the list; the tool calls it when it chooses.

## The parts of an annotation

```text
annotation Name on [defn, value, struct, field, param] many
  (** Its documentation. *)
  Field Type = default          (as the fields of a struct)

  defn Collect(label, of, at)   (optional: what program.Collected gives for each label)
  defn Wrap(label, f)           (optional: what replaces the function under it, at load)
end
```

| Part | Says |
|---|---|
| `on [...]` | where its labels go: `defn` a function, `value` a value of the top of a file, `struct`, `field` a field of a struct, `param` a parameter of a function of the top of a file |
| `many` | that one definition may have it several times; without it, twice is refused |
| the fields | what a label holds, with their types and defaults, as a struct's |
| `Collect(label, of)` | what `program.Collected` gives for each label: `of` is the definition, the struct of a field, the function of a parameter; a third parameter, if it has one, gets the label's entry (below) |
| `Wrap(label, f)` | the function that replaces `f`, at load (see [Wrap a function](#wrap-a-function)) |

Without `Collect`, `program.Collected` gives each label's **entry**: `Name` the definition's name, `Kind` its place
(`defn`, `value`, `struct`, `field`, `param`), `Part` the field or the parameter, `Of` the definition itself, `Value`
the label, `Annotation`, `Package`, `File` and `Line`.

## Labels in other places

One annotation can go on several kinds of places. `Tag` goes everywhere, and `many` lets a definition have it twice:

```cesia
annotation Tag on [defn, value, struct, field, param] many
  (** A word on anything. *)
  Word Text
end

@Tag("hot")
Limit = 10

@Tag("shape")
struct Point
  (** A point of the plane. *)
  @Tag("across")
  X Int = 0
  Y Int = 0
end

@Tag("motion")
@Tag("pure")
defn move(p, @Tag("step") dx = 1)
  (** p moved along X. *)
  Point(p.X + dx, p.Y)
end

[[e.Name, e.Kind, e.Part, e.Value.Word] for e in program.Collected(Tag)] -->
program.Collected(Tag)[1].Of -->
```

A label of a field goes on the line above the field; a label of a parameter goes before its name, on its line.
[program.Notes] gives the labels on one function or struct, its parameters and fields included, and [program.Params]
its parameters, or a struct's fields, with their types and whether they have a default:

```cesia
[[n.Kind, n.Value.Word] for n in program.Notes(move)] -->
[[p.Name, p.Default] for p in program.Params(move)] -->
[[p.Name, p.Type] for p in program.Params(Point)] -->
```

## Wrap a function

`Wrap` gives the function that takes the place of the one under the label, at load, before anything calls it: a direct
call goes through it too. This is Python's decorator. Here `Clamped` keeps a result between two bounds:

```cesia
annotation Clamped on [defn]
  (** Keeps the result of the function under it between Low and High. *)
  Low = 0
  High = 100

  defn Wrap(label, f)
    defn clamped(x)
      y = f(x)
      if y < label.Low label.Low else if y > label.High label.High else y end
    end
    clamped
  end
end

annotation Doubled on [defn]
  (** Doubles the result of the function under it. *)
  defn Wrap(label, f)
    x -> 2 * f(x)
  end
end

@Doubled
@Clamped(High = 10)
score(answers) = value.Len(answers) * 4

score([1, 2]) -->
score([1, 2, 3, 4, 5]) -->
```

Labels wrap from the nearest to the definition up: `score` is clamped, then doubled, as Python applies its decorators. A
`Collect` above a `Wrap` gets the wrapped function. A wrapper costs every call one more call, and every program that
loads it the call to `Wrap`, at load: when only some callers want the behaviour, `Collect` can give the wrapped function
in its list (`Run: clamped(f)`) and leave the direct calls plain. A `Wrap` replaces a function: a label of it anywhere
else stops the program at the label (see [Errors at load](#errors-at-load)), since a wrapper left out, a check of rights
or of input, would change what the program does without a word.

## Services

[std/inject] gives a program's services to the functions that ask for them by the names of their parameters. A service
is made once, at the start; a function that asks for `tax` gets the service `tax`. `@Named` gives a parameter the
service of another name:

```cesia
@Service(Name = "mail")
defn send(to)
  (** Sends a mail, here as a text. *)
  "mail to $(to)"
end

defn welcome(user, @Named("mail") post, tax)
  (** Welcomes a user: its first parameter is its own, the next ones are services. *)
  "$(post(user)), tax $(tax(100))"
end

c = inject.Of()!
inject.Call(inject.Bind(c, welcome)!, "ada") -->
inject.Bind(c, welcome)!.Args[2](100) -->
```

- [inject.Of] makes the **container**: every service, each maker run once after the services it asks, every problem at
  once in its `Err` (a name that nothing gives, with the near one; two providers of one name; a cycle of makers).
- [inject.Bind] reads a function's services from it once: `Args`, which a framework passes at its own call, as
  `welcome(user, args[1], args[2])`; [inject.Call] does it for a tool or a test.
- `replace` swaps a service, as a test swaps one for a fake. A container is a value: two of them share nothing.

```cesia
inject.Of(replace = {Tax: price -> 0})!.Services["tax"](150) -->
inject.Of(replace = {Rate: 0.5})!.Services["tax"](150) -->
```

## Errors at load

Cesia checks each label when it loads the file, and `cesia check` does too, without running anything. Each error is at
the label's line.

A name that is no annotation:

```cesia fails
struct Plain
  (** A struct, not an annotation. *)
  X Int = 0
end

@Plain(1)
f() = 1
```

A place that its declaration doesn't allow:

```cesia fails
use std/inject {Service}

@Service
struct Settings
  (** What the program reads at its start. *)
  Port Int = 8080
end
```

The same label twice, without `many`:

```cesia fails
use std/inject {Service}

@Service
@Service
Port = 8080
```

Parentheses without arguments: a label without arguments is written without them, one way.

```cesia fails
use std/inject {Service}

@Service()
Port = 8080
```

A name imported by the braces, written with its package:

```cesia fails
use std/inject {Service}

@inject.Service
Port = 8080
```

A parameter of a lambda: only a function of the top of a file has parameters that a program can list.

```cesia fails
use std/inject {Named}

send = (@Named("smtp") mail) -> mail
```

A label of an annotation with a `Wrap`, not above a function:

```cesia fails
annotation Checked on [defn, value]
  (** Pays nothing for a negative amount. *)
  defn Wrap(label, f)
    (x) -> if x < 0 0 else f(x) end
  end
end

@Checked
pay = (x) -> x * 2
```

What `Collect` must not do, as read a file: it stops at the first `program.Collected`, even with `--allow read`.

```cesia fails allow=read
use std/program
use std/sys

annotation Reads on [defn]
  (** Reads a file when collected. *)
  Path Text

  defn Collect(label, f)
    sys.Read(label.Path)
  end
end

@Reads("notes.txt")
f() = 1

program.Collected(Reads)
```

## Beside Java and Python

The same tool in Java, with Spring: the annotation is declared by `@interface`, and the framework finds the labelled
methods by scanning the classes of the program at its start, through reflection.

```java
@Target(ElementType.METHOD)
@Retention(RetentionPolicy.RUNTIME)
public @interface Command {
    String value();
    String help() default "";
}

@Component
public class Commands {
    @Command(value = "greet", help = "Says hello.")
    public String greet(List<String> args) { return "hello " + args.get(0); }
}
// The framework: for each bean, for each method, if method.isAnnotationPresent(Command.class) ...
```

In Python, a decorator is a function that runs when the module is imported, and keeps the command in a list that the
tool's module owns, which every file with a command must import:

```python
commands = {}

def command(name, help=""):
    def register(f):
        commands[name] = (help, f)
        return f
    return register

@command("greet", help="Says hello.")
def greet(args):
    return "hello " + args[0]
```

| | Java, Spring | Python | Cesia |
|---|---|---|---|
| Declared by | `@interface`, `@Target` for the places | any function | `annotation ... on [...]`: a struct, its places |
| What it does | the framework's loop, elsewhere | the decorator's body, at import | `Collect`, inside the annotation |
| Runs | at the start, scanning the classes | when the file is imported | at the first `program.Collected`, offline |
| Finds the labels by | scanning the class path, reflection | the list the decorator fills | the program's own packages, noted at load |
| A wrong place | a compile error (`@Target`) | nothing | an error at load, at the label |

Rust's attributes are the closest: `#[derive(Debug)]` above a struct is checked by the compiler and inert unless a macro
reads it. Go has no annotations: a tool such as google/wire writes the calls a container would make. FastAPI's routes are
decorators, `@app.get("/hello")`, and its `Depends` gives a function's parameters their values, as [std/inject] does by
name.

## Next

You can label definitions, and read the labels. The next chapter, [Permissions](permissions.md), says what a program
may touch outside itself, and how much it may use.
