# Annotations

Une annotation est une étiquette écrite au-dessus d'une définition, comme `@Command("greet")` au-dessus d'une fonction,
que le programme lit ensuite : un outil trouve ses commandes, un framework web ses routes, un conteneur ses services, et
personne n'en tient la liste à la main. Dans ce chapitre, vous en utilisez une, vous écrivez la vôtre de bout en bout pour
un petit outil en ligne de commande, vous mettez des étiquettes sur des valeurs, des structs, des champs et des
paramètres, vous remplacez une fonction au chargement, et vous donnez des services aux fonctions qui les demandent.

## En utiliser une

[std/inject] déclare deux annotations : `@Service` marque une valeur comme un service, et `@Maker` marque une fonction
qui en fabrique un à partir d'autres services. [inject.Of] les trouve toutes et fabrique chacun une fois :

```cesia
use std/inject {Maker, Named, Service}

@Service
Rate = 0.2

@Maker
NewTax(rate) = price -> price * rate

tax = inject.Of()!.Services["tax"]
tax(150) -->
```

L'étiquette se place sur la ligne au-dessus de la définition. Elle n'y change rien : `Rate` vaut toujours `0.2`, et
`NewTax` reste une fonction qu'on peut appeler. Ce que l'étiquette ajoute, c'est une note que le programme peut
consulter. Ici `inject.Of` la consulte, voit que `NewTax` fabrique `tax` (un fabricant, ou *maker*, s'appelle `New` suivi
du nom de ce qu'il fabrique, comme Go nomme ses constructeurs) et que son paramètre `rate` demande le service `rate`, et
l'appelle une fois.

Une annotation est un nom public comme un autre : `use std/inject {Service}` l'importe, comme une fonction, puis
l'étiquette s'écrit `@Service`. Sans les accolades, elle s'écrit avec son package, `@inject.Service`.

## En créer une : un outil en ligne de commande

Un outil qui a des commandes, comme `git` a `commit` et `log`, a besoin de la liste de ses commandes. Avec une
annotation, chaque commande dit qu'elle en est une, là où elle est écrite.

### La déclarer

`annotation` en déclare une. C'est un struct : ses champs portent ce que dit une étiquette, ici le nom de la commande et
son aide. `on [defn]` dit où elle peut aller, ici au-dessus d'une fonction. À l'intérieur, `Collect` dit quoi faire de
chaque étiquette :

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

`label` est la valeur de l'étiquette, telle que `Command("greet", Help = "Says hello.")` la fabrique, et `f` la fonction
en dessous.

### Étiqueter les commandes

```cesia
@Command("greet", Help = "Says hello.")
greet(args) = "hello $(args[1])"

@Command("count", Help = "Counts its arguments.")
count(args) = "$(value.Len(args)) arguments"
```

L'argument principal se passe par position, les autres par nom, avec une majuscule comme tout champ : `Help = ...`.

### Lire la liste

[program.Collected] donne ce que `Collect` a fait de chaque étiquette de `Command`, dans l'ordre où le programme les a
chargées. L'outil choisit la commande que nomme son premier argument, ou affiche l'aide :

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

La dernière ligne de l'outil lui passe les arguments de sa ligne de commande :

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

Une nouvelle commande, c'est une fonction étiquetée de plus, dans ce fichier ou dans n'importe quel package que l'outil
utilise : la liste suit.

### Ce qui s'exécute, et quand

![Les parties d'une annotation dans le temps : au chargement, les use d'abord, puis tool.ce, chaque @Command(...) est noté et rien ne s'exécute, sauf un Wrap, qui remplace là sa fonction ; main s'exécute ; le premier program.Collected(Command) appelle Collect une fois par étiquette, hors ligne, dans l'ordre de chargement, et garde la liste ; l'outil appelle c.Run(["Ada"]), que Cesia n'appelle jamais lui-même ; le programme se termine.](../../book/images/annotations-timeline-fr.svg)

- **Au chargement**, Cesia note chaque étiquette et la vérifie : un nom qui n'est pas une annotation, une place que sa
  déclaration n'autorise pas, la même étiquette deux fois, chacun arrête le programme à la ligne de l'étiquette (voir
  [Erreurs au chargement](#erreurs-au-chargement)). Rien de l'annotation ne s'exécute, sauf son `Wrap` : un programme
  qui ne demande rien ne paie rien de plus. Un plugin livré avec Cesia, `cesia_docs.cmxs`, lit les étiquettes : s'il ne
  se charge pas, le programme s'arrête à une étiquette plutôt que d'exécuter une fonction sans son `Wrap`.
- **À la première question**, `program.Collected(Command)` fabrique la valeur de chaque étiquette et appelle `Collect`
  dessus, une fois, puis garde la liste : une deuxième question donne aussitôt la même liste.
- **`Collect` s'exécute hors ligne** : ni fichier, ni réseau, ni processus, ni environnement, et au plus 10 000 000 pas.
  Ce qu'il fabrique est le même sur toutes les machines, et un démarrage ne peut pas y rester bloqué. Il décrit ; le
  programme agit.
- **Cesia n'appelle jamais `Run`.** C'est une valeur de la liste ; l'outil l'appelle quand il le décide.

## Les parties d'une annotation

```text
annotation Name on [defn, value, struct, field, param] many
  (** Its documentation. *)
  Field Type = default          (as the fields of a struct)

  defn Collect(label, of, at)   (optional: what program.Collected gives for each label)
  defn Wrap(label, f)           (optional: what replaces the function under it, at load)
end
```

| Partie | Dit |
|---|---|
| `on [...]` | où vont ses étiquettes : `defn` une fonction, `value` une valeur du haut d'un fichier, `struct`, `field` un champ d'un struct, `param` un paramètre d'une fonction du haut d'un fichier |
| `many` | qu'une définition peut la porter plusieurs fois ; sans lui, deux fois est refusé |
| les champs | ce que porte une étiquette, avec leurs types et leurs valeurs par défaut, comme ceux d'un struct |
| `Collect(label, of)` | ce que `program.Collected` donne pour chaque étiquette : `of` est la définition, le struct d'un champ, la fonction d'un paramètre ; un troisième paramètre, s'il en a un, reçoit la fiche de l'étiquette (ci-dessous) |
| `Wrap(label, f)` | la fonction qui remplace `f`, au chargement (voir [Envelopper une fonction](#envelopper-une-fonction)) |

Sans `Collect`, `program.Collected` donne la **fiche** de chaque étiquette : `Name` le nom de la définition, `Kind` sa
place (`defn`, `value`, `struct`, `field`, `param`), `Part` le champ ou le paramètre, `Of` la définition elle-même,
`Value` l'étiquette, `Annotation`, `Package`, `File` et `Line`.

## Des étiquettes à d'autres places

Une annotation peut aller sur plusieurs sortes de places. `Tag` va partout, et `many` permet à une définition de la porter
deux fois :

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

L'étiquette d'un champ se place sur la ligne au-dessus du champ ; celle d'un paramètre se place devant son nom, sur sa
ligne. [program.Notes] donne les étiquettes d'une fonction ou d'un struct, celles de ses paramètres et de ses champs
comprises, et [program.Params] ses paramètres, ou les champs d'un struct, avec leurs types et s'ils ont une valeur par
défaut :

```cesia
[[n.Kind, n.Value.Word] for n in program.Notes(move)] -->
[[p.Name, p.Default] for p in program.Params(move)] -->
[[p.Name, p.Type] for p in program.Params(Point)] -->
```

## Envelopper une fonction

`Wrap` donne la fonction qui prend la place de celle qui est sous l'étiquette, au chargement, avant que quoi que ce soit
l'appelle : un appel direct passe aussi par elle. C'est le décorateur de Python. Ici `Clamped` garde un résultat entre
deux bornes :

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

Les étiquettes enveloppent de la plus proche de la définition vers le haut : `score` est bornée, puis doublée, comme
Python applique ses décorateurs. Un `Collect` au-dessus d'un `Wrap` reçoit la fonction enveloppée. Une enveloppe coûte
à chaque appel un appel de plus, et à tout programme qui la charge l'appel de `Wrap`, au chargement : quand seuls
certains appelants veulent ce comportement, `Collect` peut donner la fonction enveloppée dans sa liste
(`Run: clamped(f)`) et laisser les appels directs tels quels. Un `Wrap` remplace une fonction : une étiquette de lui
ailleurs arrête le programme à l'étiquette (voir [Erreurs au chargement](#erreurs-au-chargement)), car une enveloppe
oubliée, une vérification de droits ou d'entrée, changerait sans un mot ce que fait le programme.

## Les services

[std/inject] donne les services d'un programme aux fonctions qui les demandent par le nom de leurs paramètres. Un
service est fabriqué une fois, au démarrage ; une fonction qui demande `tax` reçoit le service `tax`. `@Named` donne à
un paramètre le service d'un autre nom :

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

- [inject.Of] fabrique le **conteneur** : chaque service, chaque fabricant appelé une fois après les services qu'il
  demande, tous les problèmes à la fois dans son `Err` (un nom que rien ne donne, avec le nom proche ; deux fournisseurs
  d'un même nom ; un cycle de fabricants).
- [inject.Bind] y lit une fois les services d'une fonction : `Args`, qu'un framework passe à son propre appel, comme
  `welcome(user, args[1], args[2])` ; [inject.Call] le fait pour un outil ou un test.
- `replace` remplace un service, comme un test le remplace par une imitation. Un conteneur est une valeur : deux
  conteneurs ne partagent rien.

```cesia
inject.Of(replace = {Tax: price -> 0})!.Services["tax"](150) -->
inject.Of(replace = {Rate: 0.5})!.Services["tax"](150) -->
```

## Erreurs au chargement

Cesia vérifie chaque étiquette quand il charge le fichier, et `cesia check` aussi, sans rien exécuter. Chaque erreur est
à la ligne de l'étiquette.

Un nom qui n'est pas une annotation :

```cesia fails
struct Plain
  (** A struct, not an annotation. *)
  X Int = 0
end

@Plain(1)
f() = 1
```

Une place que sa déclaration n'autorise pas :

```cesia fails
use std/inject {Service}

@Service
struct Settings
  (** What the program reads at its start. *)
  Port Int = 8080
end
```

La même étiquette deux fois, sans `many` :

```cesia fails
use std/inject {Service}

@Service
@Service
Port = 8080
```

Des parenthèses sans arguments : une étiquette sans arguments s'écrit sans elles, d'une seule façon.

```cesia fails
use std/inject {Service}

@Service()
Port = 8080
```

Un nom importé par les accolades, écrit avec son package :

```cesia fails
use std/inject {Service}

@inject.Service
Port = 8080
```

Un paramètre d'une lambda : seule une fonction du haut d'un fichier a des paramètres qu'un programme peut lister.

```cesia fails
use std/inject {Named}

send = (@Named("smtp") mail) -> mail
```

Une étiquette d'une annotation qui a un `Wrap`, ailleurs qu'au-dessus d'une fonction :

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

Ce que `Collect` ne doit pas faire, comme lire un fichier : il s'arrête au premier `program.Collected`, même avec
`--allow read`.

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

## À côté de Java et de Python

Le même outil en Java, avec Spring : l'annotation se déclare par `@interface`, et le framework trouve les méthodes
étiquetées en parcourant les classes du programme à son démarrage, par réflexion.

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

En Python, un décorateur est une fonction qui s'exécute quand le module est importé, et range la commande dans une
liste qui appartient au module de l'outil, que tout fichier qui a une commande doit importer :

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
| Déclarée par | `@interface`, `@Target` pour les places | n'importe quelle fonction | `annotation ... on [...]` : un struct, ses places |
| Ce qu'elle fait | la boucle du framework, ailleurs | le corps du décorateur, à l'import | `Collect`, dans l'annotation |
| S'exécute | au démarrage, en parcourant les classes | quand le fichier est importé | au premier `program.Collected`, hors ligne |
| Trouve les étiquettes par | le parcours du class path, la réflexion | la liste que remplit le décorateur | les packages du programme lui-même, notés au chargement |
| Une mauvaise place | une erreur de compilation (`@Target`) | rien | une erreur au chargement, à l'étiquette |

Les attributs de Rust sont les plus proches : `#[derive(Debug)]` au-dessus d'un struct est vérifié par le compilateur et
inerte sauf si une macro le lit. Go n'a pas d'annotations : un outil comme google/wire écrit les appels que ferait un
conteneur. Les routes de FastAPI sont des décorateurs, `@app.get("/hello")`, et son `Depends` donne leurs valeurs aux
paramètres d'une fonction, comme [std/inject] le fait par nom.

## La suite

Vous savez étiqueter des définitions, et lire les étiquettes. Le chapitre suivant, [Permissions](permissions.md), dit ce
qu'un programme a le droit de toucher hors de lui-même, et combien de ressources il peut utiliser.
