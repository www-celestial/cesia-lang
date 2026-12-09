# Packages

Dans ce chapitre, vous découpez un programme en dossiers, vous utilisez les bibliothèques livrées avec Cesia, et vous
prenez du code à d'autres projets. Vous découvrez aussi `cesia.toml`, le fichier qui décrit un projet : son nom, ses
tâches, et ce qu'il utilise.

## use

[use] fait venir un [package](glossary.md#package), un module de code, dans un fichier. Son nom dans le code est la
dernière partie de son chemin, suivie d'un point :

```cesia
use std/encode
encode.Hex("hi") -->
encode.Base64("hi") -->
```

### as

`as` donne un autre nom au package, ce qui aide quand deux packages auraient le même nom, ou quand un nom est long :

```cesia
use std/set as sets
s = sets.Of([3, 1, 3, 2])
sets.Items(s) -->
sets.Has(2, s) -->
```

### D'où vient le code

La première partie du chemin dit d'où vient le code :

| Un use | Prend |
|---|---|
| `use std/csv` | ce qui est livré avec Cesia : ses bibliothèques et les modules du binaire |
| `use src/geometry` | un dossier de votre projet, depuis sa racine |
| `use deps/someone/project/src/x` | un dossier d'un autre projet, depuis la racine de ce projet |

Un use ne prend ni `./`, ni `../`, ni guillemets. La référence liste tout ce qui est sous `std/` : [std/sys],
[std/json], [std/http], [std/sql] et les autres.

## Un package est un dossier

Un package est l'ensemble des fichiers `.ce` d'un dossier, comme en Go. Il n'y a pas de ligne `package`, ni d'import
d'un seul fichier. Voici un projet avec deux packages à lui :

```text
shop/
  cesia.toml
  src/
    main.ce
    prices/
      tax.ce
      round.ce
```

Les deux fichiers de `src/prices/` sont un seul package. Les voici, l'un après l'autre : `tax.ce` appelle `cents`, un
nom en minuscules de `round.ce`, sans `use`.

```cesia
(* src/prices/tax.ce *)
WithTax(price) = cents(price * 1.2)

(* src/prices/round.ce *)
use std/math
cents(x) = math.Round(x * 100) / 100

WithTax(10.25) -->
```

`src/main.ce` écrit `use src/prices`, et appelle `prices.WithTax(10.25)`.

- Un nom avec une majuscule, `WithTax`, est public : les autres packages l'atteignent sous la forme `prices.WithTax`. Un
  nom avec une minuscule, `cents`, reste dans son dossier.
- Un sous-dossier est un autre package : `src/prices/old/` s'utilise par `use src/prices/old`, et s'appelle `old` dans
  le code.

![Les dossiers du projet shop à côté du use qui nomme chaque package : use src/prices pour src/prices/, dont tax.ce et round.ce font un seul package, nommé prices dans le code ; use src/prices/old, nommé old ; use std/csv, nommé csv, la copie du projet ou sinon celle de Cesia ; use deps/someone/geometry/src/shapes, nommé shapes. use std/io est un module du binaire, sans dossier.](../../book/images/packages-tree.svg)

### Pas de nom sans use

Aucun nom n'est vu par tous les fichiers : un fichier voit les noms de son package, les noms des packages qu'il utilise,
et les mots du langage. Afficher, c'est [io.Print], de `std/io` ; [list.Map] est dans `std/list`, [text.Split] dans
`std/text`, [result.Ok] dans `std/result`. Un nom écrit sans son package dit de quel use il a besoin :

```cesia fails
Print(1)
```

Un package peut donc donner à une fonction le même nom qu'un autre package : [set.Has] demande si un set (un ensemble de
valeurs, chacune une seule fois) contient un élément, et [dict.Has] si un dictionnaire contient une clé. Dans un
fichier, aucune variable, aucun paramètre, aucune fonction ni aucun pattern ne prend le nom d'un package que le fichier
utilise : avec `use std/text`, `text = "hi"` cacherait `std/text`, et c'est donc refusé au chargement du fichier. Donnez
un autre nom à la variable, comme `s` ou `line`.

### Les noms privés

Vu de l'extérieur, un nom privé n'est pas un nom du package, et le message le dit :

```cesia fails
use std/encode
encode.hexDigit
```

## Les noms un par un

Un use peut lister, entre accolades après son chemin, des noms de son package que le fichier écrit ensuite seuls, sans
le package ni son point. Voici les shapes (les formes qu'une valeur venue de l'extérieur doit avoir) de [std/check], la
struct `Date` de [std/date], et `Ok` et `Err` de [std/result], dans un fichier qui lit une facture envoyée de
l'extérieur :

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

Chaque nom des accolades est du [syntax sugar](glossary.md#syntax-sugar) (une écriture plus courte d'une autre) pour
son nom qualifié, comme `a..b` l'est pour `list.Range(a, b)` : `Record(...)` est `check.Record(...)`, `Ok(i)` est
`result.Ok(i)`, et `Day()`, importé avec `as`, est `check.Date()`. Le même fichier, écrit avec ses packages :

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

![Deux colonnes : à gauche, ce que le fichier écrit, use std/check {Date as Day, Int, Record, Text}, puis Record(...), Day() et check.Read(...) ; à droite, ce que Cesia lit, use std/check, puis check.Record(...), check.Date() et check.Read(...), une flèche de chaque ligne vers sa jumelle. En dessous : les vérifications, le compilateur et le JIT reçoivent la colonne de droite, le même programme.](../../book/images/packages-braces-fr.svg)

Quand Cesia lit un fichier, il écrit chaque nom importé sous la forme de son nom qualifié, et rien d'autre ne change :
les vérifications, le compilateur et le JIT reçoivent le programme de la seconde forme, si bien qu'un nom importé ne
coûte rien quand le programme tourne. [cesia.SameTree], qui dit si deux sources sont un même programme, le confirme :

```cesia
use std/cesia
cesia.SameTree("use std/date {Date}\nd = Date(2026, 12, 31)", "use std/date\nd = date.Date(2026, 12, 31)")! -->
```

### Ce qu'un nom importé peut être

Tout ce qui est public dans son package, partout où va son nom qualifié : une fonction appelée ou passée comme valeur,
une valeur, une struct avec ses méthodes statiques, une interface, un pattern (le motif d'un `match`, `Ok(i) ->`
ci-dessus), un type (`d Date`), le code d'un texte. Les noms que les accolades ne listent pas gardent leur package :
`check.Read` ci-dessus, et `date.FormatDate`. Un use garde son nom pour le package, `check`, et peut toujours en prendre
un autre avec `as` avant ses accolades : `use std/text as str {Upper}` donne `Upper` et `str.Lower`.

Dans un type, `Int`, `Float`, `Number`, `Bool`, `Text`, `Array`, `Dict` et `Function` restent les sortes de valeurs,
même si le fichier importe un `Text` et un `Int` de [std/check] : dans `defn read(body) Text`, `Text` est un texte. Une
valeur et un type ne se trouvent jamais au même endroit du code, si bien qu'aucun lecteur ne prend l'un pour l'autre.

### Un autre nom avec as

`B as C` importe `B` sous le nom `C`. Deux packages donnent un nom que le fichier veut prendre aux deux, ici `Date`, la
struct de [std/date] et la shape d'un jour de [std/check] : `as` donne à l'un d'eux un autre nom, et rien n'est choisi
en silence. Un nom importé avec `as` n'a que son nouveau nom dans le fichier : `Day()` est `check.Date()`, et `Date` est
`date.Date`.

`as` nomme aussi une chose pour ce qu'elle est dans le fichier : le formulaire de Ceres a une `View`, qui seule se lirait
comme n'importe quelle vue ; `use src/form {View as Form}` l'appelle un formulaire.

### Une seule écriture par nom

Dans un fichier, un nom s'écrit d'une seule façon. Listé dans les accolades, il s'écrit seul, et sa forme qualifiée est
refusée au chargement du fichier ; absent des accolades, il s'écrit avec son package. Aucun fichier ne mélange donc
`Text` et `check.Text` :

```cesia fails
check.Text(1, 20)
```

Un nom que le package n'a pas est refusé au use, avec le nom le plus proche qu'il a :

```cesia fails
use std/json {Parses}
```

Les autres règles, chacune refusée au chargement du fichier, avec le message que Cesia donne :

| Le fichier | Le message |
|---|---|
| `use src/shapes {point}` | `The field or method "point" is private to the package that declares it.` |
| `use src/shapes {Point as p}` | `An imported name starts with a capital: Point as P, not p.` |
| `use src/shapes {Point}` et `use src/geo {Point}` | `"Point" already names src/shapes.Point, at line 1.` et `Give one of them another name with as.` |
| `use src/shapes {Point}`, puis `Point = 3`, ou un paramètre, une fonction, une struct ou un pattern nommé `Point` | `Point is imported from src/shapes at line 1: choose another name here.` |
| `use src/shapes {Point}` dans un fichier, et `Point = 3` dans un autre fichier de son package | le même message, au `Point` des accolades |
| `use src/shapes {Point as P}`, puis `Point(1, 2)` | `Name "Point" doesn't exist.` |
| une ligne de code, puis `use src/shapes {Point}` | `A use that names what it imports comes before the code of the file.` |
| `use src/shapes {*}` | `Expected a name, found *.` |

Les accolades viennent avant la première ligne de code, comme les imports en Go, en Java et en Haskell : un lecteur
trouve tous les noms du fichier en haut. Un use sans accolades reste libre de venir plus loin, comme avant.

### Pourquoi pas de {*}

Un use ne peut pas prendre tous les noms de son package. Un nom public ajouté un jour à un package, disons un `Badge`
dans le `web` de Ceres, rencontrerait le `Badge` d'un fichier qui a tout pris de `web`, et ce fichier, qui se chargeait
la veille, ne se chargerait plus : un changement qui ne devrait nuire à personne casserait du code qui marche. Les guides
de style d'autres langages le refusent pour la même raison, et parce qu'un lecteur ne peut pas dire d'où vient un nom :
les [code review comments](https://go.dev/wiki/CodeReviewComments#import-dot) de Go, la
[PEP 8](https://peps.python.org/pep-0008/#imports) de Python et le
[style Java de Google](https://google.github.io/styleguide/javaguide.html#s3.3.1-wildcard-imports).

### Quand importer un nom

- Importez ce que le fichier écrit souvent et ce qui se lit clairement seul : les composants d'une page (`Stack`,
  `Table`), les structs (`Date`, `Invoice`), les shapes (`Record`, `Text`), `Ok` et `Err`.
- Gardez le package sur les verbes et les noms courts et génériques : `list.Map`, `io.Print`, `text.Split`,
  `check.Read`. `Map(f, xs)` seul cacherait que c'est celui des listes.

`cesia check` avertit d'un nom que les accolades listent et que le fichier ne lit jamais. `cesia fmt` trie les noms des
accolades par le nom que chacun prend à son package, garde chaque `as`, et coupe une liste de plus de 120 colonnes, les
lignes qui suivent le use décalées de deux espaces ; il ne fait jamais passer un nom des accolades à sa forme qualifiée.
Dans Cemacs, Tab propose les noms des packages avec leur package et la première ligne de leur documentation, et en
accepter un l'ajoute aux accolades de son use, ou écrit le use : voir [Éditeurs](editors.md).

### Une page de Ceres, avant et après

La page des factures de l'exemple de Ceres, avant : `web.` 25 fois, `form.` 7 fois.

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

Après : les composants nommés une fois, en haut ; les verbes et les noms génériques gardent leur package. `form.Number`
reste, puisqu'un `Number` seul se lit comme la sorte des nombres, et `View` devient `Form` :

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

Dans une app, la ligne du use nomme la dépendance : `use deps/www-celestial/ceres/src/web {Stack, Table}`, la même règle.

## cesia.toml

`cesia new shop` crée un projet : un `cesia.toml`, `src/main.ce`, un `.gitignore`, `std/`, une copie des bibliothèques
de Cesia pour ce projet, et `cesia.lock`, qui garde leurs fingerprints (les empreintes de leurs fichiers, qui changent si
un seul octet change). `cesia.toml` dit ce qu'est le projet :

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

### Tâches

Une tâche est un programme avec ses permissions, que le chapitre [Permissions](permissions.md) explique. `cesia do`
liste les tâches, et `cesia do serve` en lance une et montre la commande exacte : vous pouvez donc la taper vous-même :

```bash
cesia do
cesia do serve
```

La racine d'un projet est le dossier du `cesia.toml` le plus proche au-dessus du programme. S'il n'y en a pas, c'est le
dossier du fichier qui tourne.

## Du code d'autres projets

Tout projet qui a un `cesia.toml` peut donner ses packages à d'autres, comme [dépendance](glossary.md#dependency) de ces
projets : il n'y a pas de registry, pas de serveur central de packages comme PyPI pour Python ou npm pour Node. Comme
avec les modules de Go, une dépendance est un dépôt git et un *tag*, un nom donné à un commit (un état enregistré du
dépôt), comme `v1.2.0`. Une table `[deps]` nomme le dépôt, un tag, et les packages que vous prenez :

```toml
[deps.geometry]
from = "github.com/someone/geometry"
version = "v1.2.0"
take = ["src/shapes"]
```

Le code du projet écrit alors `use deps/someone/geometry/src/shapes`, et l'appelle `shapes`.

### cesia pkg

`cesia pkg add` écrit cette table pour vous, et va chercher le code. `cesia pkg install` met dans `std/` et `deps/` ce
que disent `cesia.toml` et `cesia.lock`, par exemple après un clone (une copie d'un dépôt git) :

```bash
cesia pkg add github.com/someone/geometry@v1.2.0 src/shapes
cesia pkg install
cesia pkg
```

- git va chercher chaque tag une seule fois, dans un cache (un dossier qui garde ce qui a déjà été téléchargé) : un autre
  projet qui le prend n'a pas besoin du réseau.
- Un package apporte ses fichiers `.ce`, sans ses tests, et ses modules JavaScript, les fichiers `.js` à côté d'eux que
  `js.Call` nomme pour une page compilée en WebAssembly ; un dossier de fichiers `.js` seuls, comme `web` de Ceres, se
  prend aussi.
- Un projet qui n'a pas encore de tag se prend à un commit : `version` est alors le hash entier du commit, 40 chiffres
  hexadécimaux, comme `cesia pkg add github.com/someone/geometry@3f9c…` l'écrit. Un commit ne bouge jamais, comme un tag
  le peut ; git va chercher ce seul commit. Deux projets qui demandent le même à un commit doivent demander le même
  commit : des commits ne viennent dans aucun ordre, il n'y a donc pas de plus haut à prendre.
- Quand un dépôt, un tag, un commit ou un package n'est pas là, `cesia pkg` le dit, et dit ce qu'il y a :
  `github.com/someone/geometry has no tag v1.3.0; its tags: v1.0.0, v1.1.0, v1.2.0.`, ou `... has no tag 1.2.0, but it
  has v1.2.0: write that.`, ou `... v1.2.0 has no package "src/shape": it has src/shapes, src/units.`. git ne demande
  jamais de mot de passe : un dépôt privé, ou absent, est une erreur tout de suite.
- Un [package natif](native.md#en-utiliser-un) apporte aussi son moteur, celui de ce Cesia, depuis la release du package.
- `cesia.lock`, le [lock file](glossary.md#lock-file), garde le commit de chaque tag et un fingerprint de chaque fichier.
  Le code dans `std/` et `deps/` est en lecture seule : Cesia vérifie chaque fichier la première fois qu'il le lit, et un
  changement fait à la main arrête donc le programme.
- Pour changer le package de quelqu'un, faites-en un fork (votre propre copie de son dépôt), puis laissez
  `cesia pkg move` diriger le projet vers votre fork.
- `cesia run`, `cesia do` et `cesia test` n'utilisent jamais le réseau.
- Copier dans le projet le code dont il dépend, ici `std/` et `deps/`, s'appelle le *vendoring* : le programme tourne
  exactement sur ce code, et une release d'une dépendance (une nouvelle version publiée) ne change rien tant que
  `cesia pkg update` ne la demande pas.

### Ce qu'une dépendance a le droit de faire

Les permissions appartiennent au programme, pas à un package : le code d'une dépendance tourne avec toutes les
permissions que donne la ligne de commande, comme en Python, en Node ou en Go. Lisez le code que vous prenez, ou gardez
étroit le `--allow` de son programme, comme le montre le chapitre suivant.

## La suite

Vos programmes ont des parties, et peuvent utiliser les parties des autres. Le chapitre suivant,
[Annotations](annotations.md), met des étiquettes sur les définitions de ces parties, qu'un programme lit pour trouver ses
commandes, ses routes et ses services.
