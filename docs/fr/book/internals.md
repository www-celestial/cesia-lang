# Comment Cesia fonctionne

Dans ce chapitre, vous regardez à l'intérieur de Cesia : ce qui se passe entre le texte d'un programme et ce qu'il
affiche, comment ses valeurs sont rangées en mémoire, comment le JIT fabrique du code machine, comment les fibers (des
fonctions qui tournent côte à côte dans un même programme) se relaient, et comment un serveur se sert de chaque cœur.
Rien de tout cela n'est nécessaire pour écrire des programmes. Ce chapitre vous dit pourquoi un programme est rapide ou
lent, sur quoi repose une garantie, et quels mots chercher pour en apprendre plus. Chaque partie nomme le fichier du
dépôt où se trouve le code, sous `src/`, et les [Références](references.md) donnent les articles.

Chaque nombre de cette page dit comment il a été mesuré, sur une seule machine : un Intel Core i7-4720HQ de 2015, à
2,6 GHz, 4 cœurs et 8 cœurs logiques, Linux, OCaml 5.5, le build `release` (le binaire compilé comme pour une release) ;
les autres viennent de `bench/RESULTS.md`, dans le dépôt, avec leur date.

## Le chemin d'un programme

Cesia est un interpréteur écrit en OCaml, avec un JIT pour ce qui devient hot, le code qui tourne souvent. Un
*interpréteur* exécute un programme à partir d'une forme de celui-ci gardée en mémoire, sans fabriquer d'abord un
fichier de code machine ; un *JIT*, un just-in-time compiler (un compilateur « juste à temps »), fabrique du code
machine pour des parties du programme pendant qu'il tourne. Un programme passe par ces étapes, chacune un module de
`src/lib/` :

| Étape | Ce qu'elle produit | Fichier |
|---|---|---|
| Le lexer | les tokens : les noms, les nombres, les textes, les opérateurs, les fins de ligne | `lexer.ml` |
| Le parser | le syntax tree : un nœud par expression | `parser.ml` |
| Le resolver | chaque nom relié à sa place : une variable de la fonction, une variable capturée, un nom du fichier ou d'un package (une bibliothèque que le fichier importe) | `resolve.ml` |
| L'inférence | un type pour chaque variable et chaque nœud d'une version d'une fonction | `infer.ml` |
| Le compilateur | des closures OCaml, une par nœud, qui exécutent le programme | `compile.ml` |
| Le JIT | du code machine pour les fonctions et les boucles hot | `src/jit/`, chargé au besoin |

Les étapes se font par fichier, quand le programme en a besoin pour la première fois, et par fonction, quand elle est
appelée pour la première fois : une fonction qui ne tourne jamais n'est jamais compilée. `cesia check` fait les trois
premières étapes et ses propres vérifications des appels et des types (`check.ml`), et n'exécute jamais le programme.

![Le chemin de total = price * (1 + tax) dans Cesia : par fichier, quand le programme en a besoin, le lexer fait ses tokens, le parser son arbre de syntaxe et le resolver lie chaque nom à sa place ; par fonction, à son premier appel, l'inférence donne les types et le compilateur des closures OCaml ; quand elle devient chaude, le JIT l'écrit pour MIR, qui fait le code machine ; une garde qui échoue revient à l'interpréteur.](../../book/images/internals-path.svg)

## Lire : le lexer et le parser

Le *lexer* découpe le texte en *tokens*, les mots du langage : `count`, `=`, `42`, `"a text"`. Il lit l'UTF-8 et refuse
un fichier qui n'en est pas. Un texte qui contient un `$` devient ses morceaux : le texte simple, et les tokens de chaque
bout de code, que le parser lit comme un appel de [text.Str].

Le *parser* change les tokens en un *syntax tree* (un arbre syntaxique) : un arbre dont les nœuds sont les expressions
et les statements (les instructions) du programme, chacun avec sa ligne et sa colonne. Pour `total = price * (1 + tax)` :

```text
Assign total
└── Bin *
    ├── Name price
    └── Bin +
        ├── Int 1
        └── Name tax
```

Le parser est écrit à la main : c'est un parser à *recursive descent* (descente récursive), une fonction par règle de la
grammaire, chacune appelant les autres, de sorte que l'imbrication des appels suit l'imbrication du code. Chaque niveau
d'opérateurs a sa fonction, du moins prioritaire au plus prioritaire : `then`, `or`, `and`, `not`, les comparaisons,
`..`, `+` et `-`, `*` et `/`, le `-` unaire, `^`, et les appels, les index et les champs. Cet ordre est la *précédence*
des opérateurs : `1 + 2 * 3` se lit `1 + (2 * 3)` parce que `*` est lu à un niveau plus profond. Une fin de ligne
termine un statement, sauf entre `( )` et `{ }` ; entre `[ ]`, elle commence une nouvelle ligne de la matrice.

Une erreur de syntaxe arrête le chargement avec son fichier, sa ligne et sa colonne, et la plupart des messages disent
quoi écrire à la place. Du code imbriqué plus profondément que la limite `nesting`, 600 par défaut, est refusé ici,
avant que rien ne tourne : le parser s'appelle lui-même une fois par niveau, et une limite empêche un fichier hostile de
faire déborder sa stack (la pile de ses appels en cours).

## Les noms : le resolver

Le *resolver* parcourt l'arbre une fois et décide ce que veut dire chaque nom. Cesia a un *lexical scope* (une portée
lexicale) : les noms que voit un morceau de code sont ceux qui sont écrits autour de lui dans le texte, pas ceux de qui
l'appelle. Un nom est l'un de ceux-ci :

- une *variable locale* : un paramètre, ou un nom qui reçoit une valeur dans la fonction. Elle reçoit un slot, une place
  numérotée dans la frame de la fonction, l'ensemble des places de ses variables pendant un appel ;
- une *variable capturée* : un nom d'une fonction englobante, utilisé par une fonction écrite à l'intérieur de celle-ci ;
- un nom du fichier, ou d'un autre fichier du même package ;
- un nom d'un package que le fichier utilise, comme `list.Map`.

Le resolver vérifie aussi la *definite assignment* (l'affectation certaine) : un nom lu avant qu'une valeur ne l'atteigne
est une erreur au chargement, `"x" has no value yet.`, et non une surprise à l'exécution. Cela coûte la même chose pour
chaque instruction quel que soit le nombre de variables : une branche, comme chaque côté d'un `if`, note les variables
auxquelles elle donne une valeur, et les reprend une fois qu'elle a fini, et là où deux branches se rejoignent, seul ce
qu'elles ont affecté est comparé. Copier plutôt l'ensemble de toutes les variables à chaque branche faisait qu'une
fonction de 4 000 variables, ou un script d'autant, prenait de 120 à 190 ms à résoudre, contre 6 à 7 ms maintenant.

Le resolver marque les appels en *tail position* (en position terminale) : un appel dont le résultat est le résultat
même de la fonction, sans rien à faire après lui. Une fonction qui s'appelle elle-même à cette place tourne comme une
boucle, donc sa profondeur ne grandit pas.

```cesia
defn countdown(n)
  if n == 0
    return "done"
  end
  countdown(n - 1)
end
countdown(100000) --> "done"
```

L'appel à `countdown` est en tail position, donc 100 000 appels tournent dans une seule frame, sous la limite de
profondeur de 10 000. Les arguments nommés et les valeurs par défaut laissées de côté tournent aussi en boucle : la frame
refait les valeurs par défaut à chaque tour. La boucle reste dans la version de la fonction où son premier appel est
entré : un appel qui laisse de côté un paramètre que cet appel donnait, ou qui en donne un qu'il laissait, peut entrer
dans une frame de plus, la version pour ces arguments, et tourne en boucle là.

### Closures

Une fonction écrite dans une autre est une *closure* : une fonction avec les variables qu'elle a capturées là où elle a
été écrite. Cesia fait des *flat closures* (des closures plates) : quand la fonction intérieure est créée, les valeurs
des variables qu'elle capture y sont copiées, dans un petit array (un tableau de valeurs). Une closure voit donc les
valeurs que ses variables avaient quand elle a été créée :

```cesia
n = 10
f = () -> n
n = 20
f() --> 10
```

C'est ce que la [value semantics](#les-valeurs-en-mémoire) donne pour toute valeur, et cela permet d'envoyer une closure à une
autre fiber sans rien partager.

## Les types : inférence et versions

Cesia a des *dynamic types*, un typage dynamique : une variable peut tenir un entier à un moment et un texte à un autre,
et une opération vérifie les sortes de ses opérandes quand elle s'exécute. Vérifier coûte du temps à chaque opération,
donc Cesia prouve, là où il le peut, qu'une vérification ne peut pas échouer, et la retire.

Une fonction reçoit une *version* pour chaque combinaison des types de ses arguments qu'elle rencontre : `area(2, 3)` et
`area(2.0, 3.0)` appellent deux versions de `area`, une pour deux entiers et une pour deux floats (des nombres à
virgule). On appelle cela la *specialization*, ou la *customization* dans le langage Self, où elle est née. Pour chaque
version, l'*inférence* donne un type à chaque variable et à chaque nœud, parmi cinq : pas encore de type, un entier, un
float, un array de floats, ou « n'importe quoi ». L'inférence est une *dataflow analysis* (une analyse du flot des
données) : elle suit les valeurs à travers le code jusqu'à ce que les types ne changent plus. Deux types qui se
rencontrent, comme un `if` qui donne un entier d'un côté et un float de l'autre, deviennent « n'importe quoi ». Un type
que donne l'inférence est prouvé, jamais deviné : dans une version pour des entiers, `a + b` additionne deux entiers
machine avec un test d'overflow (le dépassement de la taille d'un entier), et rien d'autre.

Une fonction a au plus 8 versions ; au-delà, une *version générique*, typée « n'importe quoi » partout, prend les autres
appels. `--no-spec` exécute chaque fonction dans sa version générique seulement, ce dont les tests se servent pour
vérifier que les deux donnent les mêmes résultats. Un type écrit dans le code, comme `n Int`, est vérifié quand une
valeur arrive, et ne sert jamais à rendre le code plus rapide : un programme sans types tourne aussi vite qu'un
programme typé, par choix de l'auteur de Cesia.

Une version est inférée à son premier appel, ou avant, quand un appelant a besoin du type de ce qu'elle rend. Le
resolver note, pour chaque fonction, si une valeur qu'elle rend peut être un nombre, comme son code le montre : un
littéral, une variable, un calcul, un index ou un appel le peuvent ; un texte, une liste, un dictionnaire, une struct, un
résultat, un Bool ou une comparaison ne le peuvent pas, et l'appel d'une fonction qui ne rend aucun nombre n'en rend pas
non plus. L'appel d'une fonction qui ne rend aucun nombre est « n'importe quoi » pour son appelant, ce que l'inférer
trouverait, donc l'appelant ne l'infère pas : elle est inférée quand elle tourne, ou quand une fonction qui l'appelle est
compilée, ce qui demande les places de ses paramètres. Avant le 2026-11-19, un appelant inférait chaque fonction que son
code appelle, que l'appel tourne ou non, et chaque fonction que celles-ci appellent : un premier [plot.Svg] d'une ligne
inférait 140 versions de [std/plot] et lisait leur corps dans le [cache](#le-cache-des-packages-chargés), ses graphiques
3D et ses animations parmi elles, pour les 65 qu'il compile et exécute ; maintenant 110, qui coûtent 0,8 ms au lieu de
1,1, et 99 corps au lieu de 120. Les types sont les mêmes, donc le code qui tourne est le même.

## L'exécution : des closures comme code

Le compilateur change le syntax tree en *closures* : des fonctions OCaml créées une fois par nœud, chacune appelant
celles de ses enfants. `a + b` devient une fonction qui exécute la fonction de `a`, la fonction de `b`, et additionne.
Exécuter une closure est bien plus rapide que de parcourir l'arbre à nouveau à chaque pas, parce que le travail de
regarder le nœud est fait une fois, quand la closure est créée. C'est la *closure compilation*, une vieille technique
d'interpréteurs, des années 1980.

Une version fait trois sortes de closures, selon ce qu'elles donnent : une valeur, un entier unboxed ou un float
unboxed. Un nombre *boxed* est rangé dans son propre bloc de mémoire, derrière un pointeur, avec un tag qui dit sa
sorte ; un nombre *unboxed* est le nombre machine nu, dans un registre ou un slot. Une version pour des floats garde ses
floats unboxed, donc `x * y + z` n'alloue rien.

Une fonction qui tourne garde ses variables dans une *frame* : une suite de slots sur une stack. Cesia a trois stacks
par fiber, une de valeurs, une d'entiers et une de floats, donc un nombre unboxed n'a jamais besoin d'être boxed pour
être rangé. Les stacks commencent à 4 096 slots pour le programme principal et à 8 pour une fiber, et doublent quand
elles sont pleines.

Un texte fait par [string interpolation](glossary.md#string-interpolation) (l'insertion de valeurs dans un texte, avec le signe dollar)
à partir d'un mot et d'un entier, comme `"key$k"`, est écrit d'un seul morceau : le mot, puis les chiffres, dans
un buffer (une zone de mémoire où l'on écrit avant de copier) que garde l'interpréteur, et le texte en est copié une
fois. Fait en trois étapes, les chiffres, un texte de ceux-ci, puis un texte des deux, il demandait trois allocations et
trois copies ; une copie est le minimum en OCaml sans ses fonctions unsafe (celles qui ne vérifient pas leurs accès), que
le cœur de Cesia n'utilise jamais : un buffer ne devient un texte que par une copie. `bench/maps.ce` fabrique un million
de ces clés : 277 ms avant, 253 après, 1 830 millions d'instructions avant, 1 643 millions après (les compteurs du
processeur, un seul run de chacun, c'est-à-dire une exécution). Un entier montré seul, comme `"$k"` ou [io.Print], est fait de la même
façon.

### Pas et checkpoints

Le programme compte des *pas* (steps) : un appel en est un, un tour de boucle en est un, et une native (une fonction de
la bibliothèque standard écrite en OCaml) qui construit une liste de `n` valeurs compte environ `n / 16`. De temps en temps, à un
*checkpoint*, un arrêt prévu pour ses vérifications, l'interpréteur regarde les limites :

- au moins tous les 10 000 pas, sous la limite de profondeur par défaut : la limite `steps`, et la profondeur des appels ;
- tous les 1 000 000 pas, un *checkpoint complet* : la sortie est vidée, la limite de mémoire vérifiée, un fichier
  modifié rechargé sous `--watch`, et les autres fibers ont leur tour (voir [Fibers](#les-fibers-et-le-scheduler)).

Sous `--watch`, un checkpoint complet vient tous les 100 000 pas, pour qu'un fichier modifié prenne effet dans les
100 ms. Compter, c'est une soustraction et un test à chaque appel et à chaque tour de boucle ; la profondeur des appels
n'est comptée qu'à un checkpoint, chaque frame une fois, donc un appel ne coûte rien de plus pour la limite de
profondeur. Une limite est exacte malgré tout : les pas entre deux checkpoints sont bornés par ce qu'il reste avant la
limite.

### Des caches à chaque site

Une lecture de champ, comme `p.X`, trouve la place de `X` dans la struct (une valeur à champs nommés) ou dans la map (un
dictionnaire de clés et de valeurs). Chaque endroit du code qui lit un champ, chaque site, garde la dernière *forme*
(shape) qu'il a rencontrée et la place du champ dans celle-ci : c'est un *monomorphic inline cache*, un cache placé dans
le code, pour une seule forme. Quand la valeur suivante a la même forme, comme presque toujours dans une boucle, la
lecture est une comparaison et un chargement. Une forme est décrite dans [Les valeurs en mémoire](#les-valeurs-en-mémoire).

Le même cache sert [dict.Get], [dict.Has] et [dict.GetOr] quand leur clé est écrite dans le code, comme
`dict.Has("Done", out)` : l'appel garde les clés de la dernière map rencontrée et la place de la clé parmi elles, comme
le Smalltalk-80 de Deutsch et Schiffman gardait la dernière classe à chaque appel (POPL 1984), ou la marque qu'elle n'y
est pas, qui tient pour des clés faites entières, celles d'un littéral, d'une native ou de JSON, qu'aucune map ne fait
grandir sur place et que toute map qui les porte porte toutes. Une map d'autres clés, une map profonde ou une valeur qui
n'est pas une map va à la native, comme avant. La native calculait le hash de la clé et la cherchait à chaque appel, et
faisait un tableau de ses arguments et une option pour sa réponse : dans une boucle, `dict.Has` prenait 567 instructions
et 396 cycles du processeur par appel, 212 et 66 désormais.

Une condition qui est un test de std/value, comme `if value.IsMissing(x)`, exécute le test en ligne (inline, sans appel
de fonction) : les natives de std/value gardent leur test par native (`Native.tests`), donc l'interpréteur exécute la
fonction même que la native exécute, sans appel, sans tableau d'arguments et sans booléen entre les deux, et ce que dit
un test n'est écrit qu'une fois. `==` et `!=` entre deux textes les comparent là où deux nombres sont comparés, sans le
chemin lent qui compare aussi une liste case par case.

### Une requête de Centauri, comptée

Centauri, un framework de Cesia, répond à ses requêtes par sa porte, sa session, ses limites et son log. Son
`bench/micro.ce` y répond dans le processus, sans le réseau ; un cas à la fois, une copie instrumentée de l'interpréteur
a compté ce que fait une requête, et un profiler (un outil qui relève où un programme passe son temps), qui
échantillonne le processus et remonte ses frames par leurs *frame pointers* (les pointeurs de frame, qu'OCaml 5 garde
quand il est construit avec `+fp`) a donné où va son temps. Le `/hello` public fait 30 frames, dont 23 appels d'une
fonction connue et 7 appels à travers une valeur, 89 lectures de champ, toutes trouvées dans leur cache, 78 appels de
natives (24 de `value.IsMissing`, 9 de `value.Len`, 6 de `dict.Has`, 4 de `dict.Get`), 6 maps écrites en littéraux, de 7
à 19 champs, et 3 textes faits de morceaux, et aucune closure. Les closures de l'interpréteur prenaient 54 % de son
temps, réparties sur toutes leurs sortes, les lectures de champ 7 % ; les natives 40 %, dont `metrics.Add` 4,4 %, et
`dict.Has`, `Get` et `GetOr` 5,9 % ensemble ; le collector 5 %. Sous charge, derrière [http.Serve], chaque requête
exécutait aussi son handler dans une fiber dont les stacks grandissaient quatre fois ([Ce qu'il sert](#ce-quil-sert)),
et cherchait deux fois une fin de ligne dans chaque ligne des headers de sa réponse.

Ce qui a changé, chaque changement mesuré seul, en instructions de l'espace utilisateur par requête, que donnent les
compteurs du processeur (`perf_event_open`) et que les autres travaux de la machine ne déplacent pas, le cas exécuté
20 000 fois moins le même programme qui ne l'exécute pas :

| Changement | `/hello` public | Une chose par son id, connecté |
|---|---:|---:|
| le binaire de main d'avant | 82 700 | 117 700 |
| une réservation de mémoire ne fait pas de division ([La mémoire](#la-mémoire-et-le-garbage-collector)) | −2 100 | −600 |
| `dict.Get`, `Has` et `GetOr` d'une clé écrite dans le code, par un cache | −5 800 | −7 700 |
| `metrics.Add` retrouve sa série par son nom et ses labels | −5 800 | −5 700 |
| `==` et `!=` entre deux textes en ligne | −2 800 | −3 400 |
| les tests de std/value en ligne dans une condition | −4 100 | −2 200 |
| désormais | **62 700** | **96 400** |

Une requête de [std/http] seul, le même `/hello` sans rien autour, prend 14 500 au lieu de 19 000 ; une page de 20
choses par Centauri 508 800 au lieu de 535 500, car la requête de Cepheus y domine. Les mots qu'une requête fait pour le
collector sont passés de 1 415 à 1 008 pour la publique et de 2 288 à 1 675 pour celle d'un utilisateur connecté (les
compteurs d'OCaml, `OCAMLRUNPARAM=v=0x400`).

```cesia allow=read,write
use std/plot

cases = ["std/http alone", "Centauri, public", "Centauri, signed in"]
counted = plot.Bars(cases, [[19.0, 82.7, 117.7], [14.5, 62.7, 96.4]], label = ["before", "now"],
  color = ["#999999", "#3a5ad9"])
request = plot.Of([counted], title = "A request in the process: thousands of instructions", x = "request",
  y = "thousands of instructions", size = [640, 360])
plot.Save(request, "internals-request.svg") -->
```

L'interpréteur prend encore plus de la moitié d'une requête, à aucun endroit en particulier. Dans une boucle, `if r.B ==
2` prend 83 instructions de plus que `if k > 0`, un appel d'une fonction connue 111 de plus et un appel à travers une
valeur 252 de plus : chaque nœud de l'arbre est une closure, un appel d'OCaml par un pointeur, et une requête en exécute
quelques milliers. Le code machine ne prendrait cette part que là où il appelle OCaml moins souvent qu'il ne calcule
([Ce qui reste dans l'interpréteur](#ce-qui-reste-dans-linterpréteur)) : le code de Centauri appelle une native toutes
les deux à quatre opérations.

## Les valeurs en mémoire

Chaque valeur de Cesia est une valeur d'un seul type OCaml, `Types.t` dans `src/lib/types.mli`, une *tagged union* (une
union étiquetée) : un mot de mémoire qui est soit une petite constante, soit un pointeur vers un bloc dont l'en-tête dit
de quel cas il s'agit.

| Valeur | En mémoire |
|---|---|
| `missing`, `true`, `false` | une constante dans le mot lui-même : aucune allocation |
| un entier | 63 bits, dans le mot lui-même : OCaml garde un bit pour distinguer les nombres des pointeurs |
| un float | 64 bits d'IEEE 754, dans un bloc à lui ; unboxed dans une version typée et dans un array de floats |
| un texte | ses octets, en UTF-8, dans un bloc qui ne change jamais |
| une liste, une matrice, un array | une taille par dimension et une seule zone de cellules, colonne par colonne : des floats, des entiers ou des valeurs |
| une struct | sa *forme*, les noms de ses champs, partagée par toutes les structs de son espèce, et une zone de ses valeurs : leurs doubles (les floats nus) tant que toutes sont des floats, comme les garde un array de floats, sinon les valeurs |
| une map | voir [Maps : une hash table, puis un hash trie](#maps--une-hash-table-puis-un-hash-trie) |
| une fonction | son code, et les valeurs qu'elle a capturées |
| une tâche, un channel (une file de valeurs entre fibers), une connexion | un *handle* : une sorte et un numéro, que le système suit |

Un entier qui grandit au-delà de 63 bits est une erreur, ni un wraparound silencieux (un passage aux nombres négatifs),
ni un nombre plus grand et plus lent : le message dit d'utiliser un float.

```cesia fails
4611686018427387903 + 1
```

### Value semantics et copy-on-write

Les valeurs de Cesia ont une *value semantics* (une sémantique de valeur) : donner un second nom à une valeur, ou la
passer à une fonction, agit comme une copie, et un changement par un nom ne se voit jamais par l'autre.

```cesia
xs = [1, 2, 3]
ys = xs
ys[1] = 10
xs --> [1, 2, 3]
ys --> [10, 2, 3]
```

Copier une liste à chaque affectation serait lent, donc Cesia ne copie que quand il le faut, ce qu'on appelle le
*copy-on-write* (la copie à l'écriture). Une liste, une struct ou une map porte un bit, *owned* (possédée) : vrai tant
qu'un seul endroit la tient. Une écriture dans une valeur owned la change sur place ; un second nom efface le bit, et une
écriture plus tard copie d'abord la valeur, puis possède la copie. Dans la boucle ci-dessous, `xs` est owned tout du
long, donc chacune des 1 000 écritures change la liste sur place :

```cesia
use std/list
xs = list.Fill(0, 1000)
for k in 1..1000
  xs[k] = k * k
end
xs[1000] --> 1000000
```

Le bit n'est jamais remis une fois effacé : une valeur qui a été partagée est copiée à sa prochaine écriture même si
l'autre nom a disparu. Cela coûte une copie, jamais un résultat faux. Une liste faite par [list.Append] garde des
cellules libres après la dernière, en nombre doublé quand il n'y en a plus, donc une boucle d'ajouts coûte un temps
constant par élément en moyenne : un temps constant *amortized* (amorti, en moyenne sur une longue suite d'opérations).

## Maps : une hash table, puis un hash trie

Une map, que Cesia appelle un dictionnaire, prend n'importe quel nombre ou texte comme clé. C'est une
[persistent data structure](glossary.md#persistent-data-structure) (une structure de données persistante) :
[dict.Put] donne une nouvelle map et laisse l'ancienne telle qu'elle était, et les deux partagent la plus grande partie
de leur mémoire. Son stockage, dans `src/lib/trie.ml`, a trois variantes, et un programme n'en voit aucune : les mêmes
clés, valeurs, ordre, `==` et erreurs dans chacune.

**Jusqu'à 32 clés, un bloc.** Les clés sont rangées dans l'ordre où elles sont arrivées, à côté de leurs hashes (le
nombre calculé à partir de chaque clé), et les valeurs dans un second array. Les maps faites à un même endroit du code
partagent leur array de clés, comme les structs d'une même espèce partagent leur forme : `{X: 1, Y: 2}` dans une boucle
fait beaucoup de maps avec un seul array de clés. Une lecture de champ met alors en cache la place de sa clé, comme pour
une struct. Ce partage est l'idée des *hidden classes* (des classes cachées), venue de Self, où on les appelait maps, et
de V8.

Les valeurs d'une telle map, et les champs d'une struct, ont une [storage strategy](glossary.md#storage-strategy) à eux
(une façon de ranger les cellules qui dépend de ce qu'elles tiennent) : tant que toutes sont des floats, elles sont
gardées comme des doubles nus, comme un array de floats garde ses cellules ; une valeur d'une autre sorte écrite dans
l'une d'elles change cette zone en un array de valeurs, une fois. Un entier reste un entier : `{X: 1}` garde un `Int`,
contrairement à une liste de nombres, qui garde ses entiers comme des floats. Une map de quatre floats prend ainsi
11 mots de mémoire, la map, sa zone et quatre doubles, contre 25 quand chaque float était une valeur à lui : une valeur
float, c'est deux blocs d'OCaml, le cas de la valeur et le double boxed vers lequel il pointe (Leroy, 1992, dit pourquoi
OCaml met un float dans une box hors d'un array de floats ou d'un record de floats). Le prix est dans l'interpréteur :
lire `p.X` dans une telle map fabrique une valeur float, 4 mots, là où la lecture prenait celle qui était rangée ; dans
un calcul, comme `p.X + 1.0`, l'interpréteur lit le double sans en fabriquer une. L'interpréteur seul exécute
`bench/structs.ce` 8 % plus lentement à cause de cela, 595 ms contre 550 (5 runs chacun, en alternance) ; le code
machine, qui lit et écrit les doubles eux-mêmes, l'exécute en environ 50 ms, comme le montre
[Ce qu'il produit](#ce-quil-produit).

```text
{X: 1.0, Y: 2.0, Vx: 1.0, Vy: 0.5}
before: map 4 words -> values 5 words -> 4 floats of 4 words each      25 words, 6 blocks
now:    map 4 words -> store 2 words  -> 4 doubles, 5 words           11 words, 3 blocks
```

**Au-delà de 32 clés, tant qu'un seul nom tient la map, une hash table**, une table où le hash d'une clé dit où la
chercher. Une map *owned*, le bit du [copy-on-write](#value-semantics-et-copy-on-write), garde ses clés dans une
*insertion-ordered hash table* (une hash table qui garde l'ordre d'insertion), la disposition du `dict` de Python depuis
la 3.6, d'après un design de Raymond Hettinger. Les entrées sont rangées dans des arrays dans l'ordre où elles sont
arrivées, les clés dans l'un et les valeurs dans un autre ; les valeurs sont des entiers machine nus dans un array
d'entiers tant que toutes sont des entiers, une *storage strategy* comme en ont les listes de Cesia (Bolz, Diekmann et
Tratt, 2013), et une valeur d'une autre sorte change cet array en un array de valeurs, une fois. À côté des entrées, un
*index* de slots, une puissance de deux au moins deux fois plus grande que le nombre d'entrées, chacun vide ou tenant le
hash d'une entrée et son numéro. Une clé se trouve par *linear probing* (le sondage linéaire) : à partir du slot que
désigne son hash, les slots l'un après l'autre jusqu'à la clé, comparée d'abord par le hash du slot, ou jusqu'à un slot
vide. À cette demi-charge, une clé présente prend 1,5 slot en moyenne et une clé absente 2,5 (Knuth, *The Art of
Computer Programming*, vol. 3, 6.4), le tout dans une ou deux cache lines de l'index (les petits blocs de mémoire que le
processeur charge d'un coup dans ses caches), là où le trie ci-dessous suit quatre ou cinq nœuds. L'ordre des clés ne
coûte rien : c'est l'ordre des entrées.

```text
a map of 4 keys, its index of 8 slots
slots     [  -  | h2 #2 |  -  | h0 #0 | h3 #3 |  -  | h1 #1 |  -  ]    each empty, or a hash and an entry's number
entries   #0 "apple" -> 3   #1 "pear" -> 9   #2 "fig" -> 1   #3 "kiwi" -> 4    in the order they came
```

Une écriture met une nouvelle clé à la fin des entrées et dans le premier slot vide à partir de son hash : sur place, en
un temps constant en moyenne. Quand les entrées sont pleines, les deux arrays doublent et les slots sont replacés à
partir de leurs hashes : un temps constant *amortized* par clé.

**Une fois qu'une map est partagée puis écrite, un hash array mapped trie**, un HAMT. Une écriture qui doit garder
l'ancienne map, comme [dict.Put] sur n'importe quelle map, ou une écriture dans une map que tient un autre nom, change
d'abord la table en trie, sur place et pour de bon, avec les mêmes clés, valeurs et ordre : les écritures suivantes ne
copient alors qu'un chemin, comme ci-dessous. Il est construit en une passe : le hash de chaque entrée, ses six morceaux
de 5 bits pris dans l'ordre inverse, est trié par trois passes d'un *radix sort*, un tri qui range les nombres morceau
par morceau (ici par 10 bits à la fois, en comptant), pour que les clés de chaque nœud du trie soient côte à côte, et
chaque nœud est fait une seule fois, à sa taille. Cela coûte environ 0,11 s pour un million de clés quand elles tiennent
dans les caches du processeur, et 0,25 s au-delà (109 et 245 ns par clé, à 100 000 et 1 000 000 de clés), une fois par
map ; un programme qui garde les anciennes versions d'une grande map le paie à son premier [dict.Put], puis chaque Put
coûte un chemin. Un *hash* est un nombre calculé à partir d'une clé, le même pour la même clé ; un *trie* est un arbre
où chaque niveau est choisi par un morceau de la clé. Dans un HAMT, chaque niveau prend 5 bits du hash de la clé, donc
un nœud a jusqu'à 32 places, gardées compactes par un *bitmap* de 32 bits qui dit quelles places sont prises : la place
d'une clé dans les arrays du nœud est le nombre de bits à 1 sous le sien, compté par quelques opérations sur le mot.
Cesia utilise 30 bits de hash, donc une clé est au plus à 6 niveaux de profondeur.

Les nœuds de Cesia sont ceux de *CHAMP*, le compressed hash-array mapped prefix tree de Steindorfer et Vinju, 2015. Un
nœud a deux bitmaps. Le premier marque les clés tenues dans le nœud lui-même, inline (sur place), chacune à côté de son
hash et de sa valeur : les clés dont aucune autre clé sous le nœud ne partage les 5 bits de ce niveau. Le second marque
les places que plusieurs clés partagent, chacune tenant pour elles un nœud du niveau suivant. Une clé ne descend donc
d'un niveau que quand une autre clé partage ses bits, et aucun nœud ne tient jamais une clé seule en dessous de lui :
quand une clé est retirée et n'en laisse qu'une à côté d'elle, celle-ci remonte dans son parent. Une lecture suit un
chemin depuis la racine, environ $\log_{32} n$ niveaux, ce qui s'écrit $O(\log_{32} n)$ : 3 pour 30 000 clés, 4 pour un
million. Une écriture ne copie que les nœuds de ce chemin, et de chacun seulement l'array qu'elle change, en partageant
le reste avec l'ancienne map : c'est le *structural sharing* (le partage de structure).

```text
a map of 100,000 keys
root: 32 places, each a node, by bits 1-5 of the hash
└── place 17: a node of 32 places, by bits 6-10
    └── place 4: a node of about 98 keys under 32 places
        ├── "apple" -> 3, "pear" -> 9, ...      the keys alone at their place, inline
        └── place 12: a node of the 3 keys that share it
```

![Une map m de 100 000 clés, puis dict.Put de la clé City : la nouvelle map copie les trois nœuds sur le chemin de la clé, la racine, le nœud de la place 17 et celui de la place 4, qui reçoit City inline, et partage le reste avec m, comme le nœud de la place 12 ; m ne change pas.](../../book/images/maps-trie-put.svg)

Quand plus rien d'autre ne tient une map devenue un trie, son bit owned permet à une écriture de changer ses propres
nœuds sur place : chaque nœud porte la marque de la map qui l'a fait, et ses arrays gardent de la place pour quelques
clés de plus, doublée quand ils se remplissent, jusqu'à 32. Une écriture dans une map partagée fait des nœuds sans
marque, que personne ne change sur place.

Avant CHAMP, les maps profondes de Cesia finissaient en blocs de 8 clés au plus, chacun fait avec de la place pour 8 quel
que soit son contenu : à 500 000 clés, un niveau de blocs d'une ou deux clés chacun, à cinq niveaux de profondeur, et un
heap (la mémoire où vivent les blocs alloués) de 16 millions de mots, 128 MB, là où celui de CHAMP en prend 7,7 millions,
avec un cinquième de l'allocation (`bench/maps.ce`, les compteurs du garbage collector d'OCaml, la partie qui libère la
mémoire que plus rien n'utilise).

Chaque clé du trie porte son rang dans l'ordre d'insertion, donc [dict.Keys] donne les clés dans l'ordre où elles sont
arrivées, à toute taille.

**Pourquoi la table d'abord.** Le benchmark (le programme de mesure) `bench/maps.ce`, 500 000 clés de texte écrites puis
lues, prenait 815 ms dans le trie et 275 ms dans la table, 258 depuis que ses clés sont faites en une copie (11 runs de
chaque langage, en alternance, [Vitesse](speed.md#le-calcul)) : une lecture du trie suivait quatre ou cinq nœuds, chacun
un cache miss (une donnée absente des caches du processeur, qu'il faut aller chercher en mémoire) dès que la map les
dépasse, 18,7 misses du dernier niveau de cache par opération contre 4,3 pour Go et 3,7 pour Python (comptés par les
compteurs du processeur lui-même) ; et chaque nœud, chaque clé et chaque entier boxed était copié hors du jeune heap
d'OCaml et marqué de nouveau à chaque cycle majeur de son collector. La table tient une clé dans une entrée et sa valeur
entière dans un array d'entiers que le collector parcourt sans rien suivre. Une map est partagée puis écrite bien moins
souvent qu'elle n'est construite ou lue, et quand elle l'est, elle devient, une fois, le trie dont la persistance a
besoin.

Trois détails comptent pour la sûreté et pour les nombres :

- **Le hash prend un seed**, un nombre aléatoire tiré une fois par run. Sans lui, quelqu'un qui connaît la fonction de
  hash pourrait envoyer à un serveur des clés qui partagent toutes un même hash, et chaque lecture les parcourrait
  toutes : une attaque par *hash flooding* (on inonde la table de clés de même hash), un denial of service (un déni de
  service : le serveur ne répond plus).
- **Les clés dont les 30 bits de hash sont tous égaux** vont dans un arbre binaire équilibré, trié par clé, donc même des
  clés choisies pour entrer en collision coûtent $O(\log n)$, jamais $O(n)$. Dans la table, des clés qui tombent ensemble
  font de longues suites de slots pleins : une nouvelle clé dont le probe (la suite des slots qu'elle parcourt) dépasse
  128 slots change la map en trie, qu'aucun choix de clés ne rend plus profond. Des clés aléatoires n'en approchent pas :
  dans une simulation de notre table à sa charge, le plus long probe d'une insertion était de 45 slots en dix runs d'un
  million de clés aléatoires, et de 51 en deux runs de quatre millions.
- **`1` et `1.0` sont une seule clé**, puisque ce sont des nombres égaux : le hash d'un nombre se calcule à partir de sa
  valeur.

```cesia
m = {1: "one"}
m[1.0] --> "one"
```

## Le JIT

Le JIT de Cesia est dans `src/jit/`. C'est un *method JIT* qui compile aussi des *loop regions* (des régions de
boucle) : il fait du code machine pour toute une version d'une fonction, ou pour l'une de ses boucles, plutôt que pour un
seul chemin à travers le programme, comme le fait un *tracing JIT*. Il n'est pas chargé au démarrage : c'est un plugin
(un module chargé à part, seulement quand il sert), `cesia_jit.cmxs`, chargé une fois, à la première unité qui devient
hot, donc un programme qui ne devient jamais hot ne le paie jamais.

### Quand le code devient hot

- Une version d'une fonction, quoi qu'elle donne, après 1 000 appels ; une qui donne une autre valeur qu'un nombre,
  tant qu'aucune boucle hot ni version de nombres n'a chargé le JIT, après 16 000 (plus bas, *Les versions qui donnent
  des valeurs*). Le haut d'un fichier, une cell ou du code tapé à un prompt n'en est jamais une : une fois qu'il a
  tourné, ses variables sont copiées de sa frame (la place de ses variables sur la pile) vers son module, où les autres
  fichiers, les fonctions définies ensuite et les variables d'une session les lisent, et du code machine de lui tout
  entier les garderait dans des registres, écrites dans la frame seulement à un checkpoint : sous `CESIA_JIT=always`,
  qui le faisait dès son premier lancement, le module recevait les nombres du dernier checkpoint. Ses boucles ont leur
  propre code machine, qui les réécrit quand elles finissent.
- Une boucle, au deuxième checkpoint rencontré à l'intérieur : après 10 000 à 20 000 tours d'une boucle qui tourne
  seule. Une boucle qui tourne souvent mais brièvement, comme dans une fonction appelée pour chaque requête, devient
  hot une fois que ses runs font 100 000 pas en tout.

`CESIA_JIT=always` compile chaque candidat à son premier appel ou à son premier run, et fait son niveau 2 (plus bas,
*Ce que coûte sa fabrication*) dès que ce premier run finit, ce dont les tests se servent pour comparer l'interpréteur
et les deux niveaux sur toute la suite. `CESIA_JIT_SHOW=1` affiche
chaque unité compilée, ou pourquoi le JIT ne s'est pas chargé.

### Ce qu'il produit

Le JIT change une unité hot en sa propre *intermediate representation*, une IR (une forme du programme entre la
source et le code machine) : des basic blocks (des suites d'instructions où l'on n'entre que par le début et d'où l'on
ne sort que par la fin) d'instructions typées sur des registres virtuels, de trois sortes, entier, float et valeur. Il
écrit l'IR sous forme de texte pour [MIR](references.md#le-jit), un petit compilateur de Vladimir Makarov, écrit en C et
copié dans `src/sys/mir/`, qui fait le code machine. Les entiers sont rangés doublés dans les registres, `2n` pour `n`,
pour que le flag d'overflow du processeur lui-même (le bit d'état qu'il lève quand un calcul déborde) signale sans aucun
coût l'overflow à 63 bits des entiers de Cesia.

**Un seul point de rencontre par boucle.** L'exécution du code machine d'une boucle peut partir vers l'interpréteur et
revenir : à un checkpoint complet, quand le collector doit faire de la place, ou après un pas qu'un guard (un test du
code machine qui vérifie un pari) a laissé à l'interpréteur en échouant. Chacun de ces retours revient *avant* la boucle,
là où le même test de son compteur et le même pas y mènent, jamais dans son corps : l'entrée à la tête d'une boucle de
Fink et Qian, 2003. MIR travaille en *SSA form* (static single assignment), où chaque variable est affectée une seule
fois et où un *phi*, une fusion de ses versions, se tient à chaque bloc où des chemins se rejoignent ; sortir de la SSA
form met une copie sur chaque chemin qui entre dans un tel bloc (Boissinot et ses coauteurs, 2009). Quand l'exécution
revenait dans le corps, chaque variable de la boucle s'y rejoignait, à chaque tour, et MIR, qui en garde la plupart dans
des slots de la stack, copiait chacune d'un slot à un autre : environ 60 instructions par tour de `dyn` et de `structs`.
Désormais, seul ce que la boucle change se rejoint au début de son corps : `dyn` tourne en 1 340 millions d'instructions
au lieu de 1 919, et en 114 ms au lieu de 184 ; `structs` en 1 220 millions au lieu de 1 500, en 187 ms au lieu de 225
(11 runs chacun, en alternance, à côté du binaire de la branche main).

**Un nombre reste un nombre d'un tour à l'autre.** Dans `dyn`, `total` vient d'un appel à travers une valeur, donc
l'inférence ne peut pas lui donner de type, et avant, chaque tour mettait son float dans une nouvelle valeur boxed et l'en
sortait à son usage suivant. Une variable de la boucle que la frame tient comme float ou comme entier quand la boucle est
compilée, et que la boucle lit avant de l'affecter dans un tour, ou n'affecte qu'avec de l'arithmétique, reçoit désormais
un registre de float ou d'entier pour toute l'exécution : le code machine vérifie sa sorte une fois, à l'entrée, chaque
affectation donne cette sorte ou fait un bail (rend la main à l'interpréteur), et la box n'est faite qu'une fois, quand
l'exécution réécrit ses variables pour l'interpréteur. C'est l'*unboxing* (sortir un nombre de sa box) par spéculation,
la façon dont HotSpot et LuaJIT gardent l'accumulateur d'une boucle dans un registre. Avec lui, un registre lu après les
appels de la write barrier (le code qu'OCaml exécute à chaque écriture d'un pointeur dans un bloc, pour tenir son garbage
collector au courant) était gardé par MIR dans un slot de la stack pendant toute la boucle ; l'exécution réécrit donc
maintenant ses nombres avant ces appels : `total` vit dans un registre, et un tour de `dyn` coûte 64 instructions et
18 cycles du processeur, contre 126 et 34 avant cette partie et la suivante (les compteurs du processeur, le coût d'un
tour de plus, mesuré comme la différence entre 10 et 20 millions de tours).

**Une variable d'un module dans un registre.** Une variable d'un fichier que lit l'une de ses fonctions vit dans le
module du fichier, où la fonction la trouve, et c'est aussi le cas d'un nom que du code tapé à un prompt a reçu, auquel
du code tapé ensuite donne une nouvelle valeur en place. L'interpréteur écrit le module à chaque affectation, et une
boucle qui affectait une telle variable restait dans l'interpréteur : `n = n + 1` sur 10^6 tours en haut d'un fichier
prenait 21,7 ms, contre 8,9 quand aucune fonction ne lit `n`, et la même boucle tapée une deuxième fois à un prompt 26,8
ms, contre 3,6 la première fois. Désormais une boucle du haut d'un fichier garde chaque variable d'un module qu'elle
affecte, la variable de son `for` aussi quand c'en est une, dans un registre de la sorte que la variable tient quand la
boucle est compilée, un entier ou un float. Avant chaque exécution, le moteur lit la variable dans le slot du registre,
et après chaque exécution qui a réécrit ses variables, il la réécrit dans son module : à la fin de la boucle ; à chaque
checkpoint, où une autre fiber, un stop ou les variables d'une session peuvent la regarder ; à un guard qui a échoué et
à une instruction laissée à l'interpréteur, qui repartent de là ; et à une erreur, pour que la variable tienne ce que
l'interpréteur aurait laissé. C'est la *register promotion* (la promotion d'une variable en mémoire dans un registre),
comme Lu et Cooper (1997) l'ont faite pour les scalaires du C, un chargement avant la boucle et un rangement après, pour
une variable que rien d'autre dans la boucle ne peut atteindre, et comme Lo, Chow et leurs coauteurs (1998) placent ces
chargements et ces rangements là où on en a besoin, et seulement là. Ici, ce qui peut atteindre la variable, c'est une
fonction que la boucle appelle : une fonction inlinée lit le registre, et une fonction appelée, qui lirait le module,
laisse la boucle à l'interpréteur, comme le fait une affectation d'une autre sorte, un Float donné à un Int.

Mesuré le 2026-11-24, profil `release`, 21 lancements de chacun en alternance avec le binaire de la branche main, du
début du processus à sa fin, ou le temps du lancement lui-même pour du code tapé à un prompt ; les médianes et leurs
intervalles à 95 %, en ms :

| Boucle | Avant | Maintenant |
|---|---:|---:|
| `n = n + 1`, 10^6 tours en haut d'un fichier, `n` lu par une fonction | 21,7 (21,3–25,8) | 8,4 (8,1–8,8) |
| la même, `n` lu par aucune fonction | 8,9 (8,1–9,5) | 8,6 (8,3–9,5) |
| la même sur 10^7 tours, `n` lu par une fonction | 161,9 (158,5–168,4) | 17,3 (16,7–18,3) |
| la boucle de 10^6 tours tapée une deuxième fois à un prompt | 26,8 (26,4–27,3) | 2,96 (2,89–3,05) |
| une branche laissée à l'interpréteur tous les 4 tours, 10^6 tours | 47,7 (47,2–48,9) | 47,8 (47,2–48,7) |
| un appel non inliné lit `n`, 3 × 10^5 tours | 83,1 (80,8–84,3) | 82,2 (80,8–83,0) |

Là où elle ne gagne rien, elle ne perd rien non plus : une boucle dont l'instruction laissée à l'interpréteur tourne tous
les quelques tours retourne à l'interpréteur pour de bon, comme plus bas, et une boucle dont l'appel lit la variable y
reste, toutes deux aussi rapides qu'avant. À côté des géants, la même boucle sur une variable globale, le processus
entier : 10^6 tours prennent 7,8 ms, Python 3.14 114, Node 26 43,6, Lua 5.5 23,1 et LuaJIT 3,2 ; 10^7 tours 16,9,
Python 982, Node 49,3, Lua 206 et LuaJIT 11,4. LuaJIT gagne : il démarre en une milliseconde environ, là où Cesia charge
son JIT à la première boucle hot, et un tour coûte ensuite à chacun environ une nanoseconde. Les tests lancent ces
boucles avec le JIT éteint, hot et always, et comparent : une autre fiber qui lit les variables à chaque checkpoint, un
stop au milieu de la boucle, une erreur et un overflow, un guard qui échoue dans une boucle de la boucle, la variable d'un
`for`, un slider changé, et une fonction inlinée qui les lit ; le fuzzer fait de telles boucles au hasard.

**Une valeur est marquée partagée une seule fois.** Une liste ou une map lue d'une liste dans une variable est tenue deux
fois, donc elle doit perdre son bit *owned* ([copy-on-write](#value-semantics-et-copy-on-write)) avant que rien ne
puisse l'écrire sur place. Le code machine n'écrit sur place aucune variable de ce genre, donc il efface maintenant le
bit une seule fois, quand l'exécution réécrit la variable, au lieu de le faire à chaque lecture ; une valeur dont le code
sait que c'est un nombre n'a besoin d'aucune marque.

**Des bornes prouvées.** `math.Mod(i, 4)` par une constante positive est entre 0 et 3, donc `math.Mod(i, 4) + 1` ne peut
pas faire d'overflow : l'addition se fait sans test. C'est la *range analysis* (l'analyse des intervalles de valeurs),
dans sa plus petite forme, sur les bornes des registres d'entiers. Les tests du programme prouvent aussi des bornes, dans
chaque branche d'un `if` qui compare un paramètre à une constante, quand la fonction n'affecte jamais ce paramètre : à
partir du `else` de `if n < 2`, `n` vaut au moins 2, donc `n - 1` et `n - 2` se font sans test. Une borne peut ne tenir
que d'un côté : `n >= 2` ne dit rien de la taille de `n`, et pourtant `n - 1` ne peut pas faire d'overflow, puisqu'il
descend depuis au moins 2 et ne peut pas monter. Les tests qui gardent les branches sont la façon dont ABCD (Bodík, Gupta
et Sarkar, 2000) prouve ses bornes, comme des contraintes qui tiennent le long de chaque arête du programme.

**Une feuille à l'appel.** `fib` est un arbre d'appels, et la moitié de ses 30 millions d'appels sont des feuilles,
`fib(0)` et `fib(1)`, qui ne font que rendre leur argument ; chacune payait un appel entier, la sauvegarde et la
restauration de cinq registres comprises. Quand le corps d'une fonction appelée commence par un test de ses paramètres
qui donne l'un d'eux ou une constante, comme `if n < 2 then n`, le JIT fait ce test à l'appel, sur les arguments :

```text
fib(n - 1)        before: a call, whatever n - 1 is
                  after:  if n - 1 < 2, and its frame is under the limit of depth, and the fuel has a step left:
                              one step counted, the result is n - 1, no call
                          else the call, as before
```

Quand le test échoue, ou quand la frame atteint la limite de profondeur ou que le fuel (les pas qu'il reste à faire avant
le prochain checkpoint) est épuisé, l'appel est fait, et la fonction appelée fait ce qu'elle a toujours fait à son
entrée, donc les limites de profondeur et de pas, et les traces, restent celles de l'interpréteur. C'est le *partial
inlining* (Zhao et Amaral, 2005) : la partie d'une fonction qui rend la main tôt est copiée dans ses appelants, le reste
reste un appel. Un appel de `fib` coûte 18,8 instructions et 5,5 cycles au lieu de 26,4 et 7,2 (les compteurs du
processeur, le coût d'un appel de plus, mesuré comme la différence entre `fib(30)` et `fib(35)`), contre 14,5 et 5,9 pour
Go.

**Une map qui n'est jamais faite.** Dans `structs`, chaque tour lit une map dans une liste, calcule avec ses champs, et
écrit une nouvelle map au même endroit :

```text
p = ps[i]
vy = p.Vy - 9.81 * dt
ps[i] = {X: p.X + p.Vx * dt, Y: p.Y + vy * dt, Vx: p.Vx, Vy: vy}
```

`p` ne sert que pour ses champs, donc le code machine ne la fabrique jamais : quand il lit `ps[i]`, il vérifie que la map
qui s'y trouve a ces clés et une zone de floats, et charge ses quatre doubles dans des registres, qui tiennent lieu de
`p`. C'est le *scalar replacement* (Stadler, Würthinger et Mössenböck, 2014) : une valeur remplacée par ses morceaux. Si
l'exécution doit rendre la main à l'interpréteur, la map est faite à ce moment-là, à partir de ces registres, et
seulement alors : c'est l'*allocation sinking* (une allocation repoussée jusqu'à l'endroit où elle sert), comme le fait
LuaJIT sur ses traces (Pall, 2012). Et la nouvelle map réécrite a les mêmes clés, toutes des floats : quand la map
qu'elle remplace est owned, rien d'autre ne peut la voir, donc ses quatre doubles sont écrits sur place, dans la zone de
l'ancienne map, ce que la value semantics permet ; c'est la réutilisation d'une valeur unique dont Lorenzen, Leijen et
Swierstra (2023) font la règle des programmes fonctionnels *fully in-place* (entièrement sur place). Un tour n'alloue
alors rien et n'appelle aucune write barrier ; quand la map qui est là ne peut pas les prendre, l'interpréteur fait cette
écriture-là et la boucle continue en code machine. Une struct reçoit la même chose, comme
`ps[i] = Particle(x, y, vx, vy, p.M)` dans `bench/real/particles.ce`. Les valeurs d'une map qui sont toutes des floats
sont des doubles dans sa zone ([Maps](#maps--une-hash-table-puis-un-hash-trie)), donc un champ est un seul chargement et la
vérification de sa sorte disparaît aussi : un tour de `structs` coûte 60 instructions et 24 cycles, contre 235 et 122
avant, mesurés de la même façon.

**Des listes d'entiers par index.** Une liste dont toutes les cellules sont des entiers les garde dans une zone
d'entiers, comme le dit la partie Les valeurs en mémoire. Une boucle lit et écrit une telle liste par index comme elle le
fait d'un array de floats : un chargement, la vérification de l'index, et l'entier de la cellule, sans box (sans bloc de
mémoire à part), comme un produit sparse lit les lignes de chaque colonne. Dans
`for q in colptr[j]..colptr[j + 1] - 1`, l'instruction `i = rowidx[q]` est un chargement depuis la liste d'entiers, son
index prouvé à l'intérieur avant la boucle, et `y[i] = y[i] + vals[q] * xj` vérifie `i` une seule fois, pour la lecture
et l'écriture de `y`.

L'index lu dans la liste est celui du programme, donc il est vérifié à chaque tour : un index hors de `y` est l'erreur de
l'interpréteur, à la même ligne. Un index vérifié dans un bloc n'y est pas vérifié de nouveau, comme `y[i]` lu puis
écrit.

**Des vérifications avant la boucle.** Un index qui bouge avec le compteur de la boucle, comme `x[j]` ou `colptr[j + 1]`
dans `for j in 1..n`, est dans son array à chaque tour quand il y est au premier et au dernier tour. Le JIT fait donc deux
copies d'une boucle : une *copie rapide*, sans vérification d'un tel index, et la copie vérifiée qu'il avait. Avant la
boucle, quelques tests décident laquelle tourne. Dans le produit sparse ci-dessus, ils sont faits une seule fois, avant
`for j in 1..n` : `j` part de 1, au moins 1, et `n` et `n + 1`, le `j` et le `j + 1` du dernier tour, valent au plus les
tailles de `x` et de `colptr`. Quand ils tiennent, la copie rapide tourne, sans vérification de `x[j]`, `colptr[j]` et
`colptr[j + 1]` ; quand l'un échoue, la copie vérifiée tourne, qui donne l'erreur de l'interpréteur à l'index hors de
l'array, à sa ligne.

C'est le *loop versioning* (les versions d'une boucle), que Midkiff, Moreira et Snir (1998) ont fait pour les
vérifications des arrays de Java. La boucle intérieure est la plus intérieure : sa copie rapide vérifie aussi, avant de
commencer, que le fuel (les pas qu'il reste à faire) couvre tous ses pas, si bien qu'elle ne teste jamais le fuel à un
tour, et `rowidx[q]` et `vals[q]` n'ont besoin d'aucune vérification non plus. Seul `y[i]` est vérifié à chaque tour,
puisque `i` vient de la liste. Un index `j + k` est lu au registre du compteur lui-même, `k` cellules plus loin, si bien
que la copie rapide ne garde pas de registre à lui, pour un `k` proche de 0. La boucle autour garde ses pas comptés à
chaque tour, puisque les pas de ses boucles intérieures ne sont pas connus avant qu'elle commence. Quand l'exécution
sort à l'intérieur, à un checkpoint complet ou pour le collecteur, elle revient dans la copie vérifiée, qui a fait
chaque vérification, et le tour suivant de la boucle autour repasse par les tests : une exécution ne revient donc jamais
au milieu d'une copie rapide, dont elle n'aurait pas fait les tests. La boucle intérieure de la copie rapide est faite
encore une fois, sa copie rapide seulement : quand ses propres tests échouent, l'exécution continue dans celle de la
copie vérifiée.

Une copie d'une boucle coûte du temps de compilation à MIR, donc elle n'est faite que là où elle rapporte : pour une
boucle la plus intérieure, et pour une boucle dont les boucles intérieures sont des boucles `for` les plus intérieures
qui n'allouent rien. L'unité d'un produit sparse a alors 499 lignes de MIR au lieu de 453, et reçoit son niveau 2 un
appel plus tard. Mesuré le 2026-11-13, profil `release`, 21 lancements alternés avec le binaire de main, chaque lancement
faisant 14 produits de la matrice de Poisson 2-D de 300 × 300 points (448 800 non-zéros), les médianes et leurs
intervalles à 95 %, en ns par non-zéro :

| Produit | Avant | Maintenant |
|---|---:|---:|
| le premier, au niveau 1, compilation comprise | 5,01 (4,92–5,31) | 5,05 (4,82–5,37) |
| les cinq premiers, additionnés | 26,5 (23,4–28,3) | 27,3 (23,6–27,8) |
| chacun au niveau 2, à partir du 8e | 3,75 (3,73–3,78) | 2,79 (2,75–2,85) |

Un produit prend alors 1,25 ms. Un histogramme de 10^6 clés tirées d'une liste d'entiers, déjà une boucle la plus
intérieure, prend 2,28 ns par clé au lieu de 2,31, et une permutation de 10^6 floats, `y[k] = x[p[k]]`, 11,7 ns par
élément dans les deux cas : elle attend la mémoire, une cellule à 63 KB de la précédente.

Ce qui garde la sécurité : une copie rapide ne lit ou n'écrit sans vérification qu'une cellule que les tests d'avant ont
prouvée dans son array à chaque tour, le premier et le dernier tour calculés avec leur dépassement vérifié ; un array
garde sa taille tant que dure une exécution, sa taille et sa zone vérifiées à chaque entrée. Une ligne lue dans la liste
est vérifiée à chaque tour, si bien qu'une mauvaise ligne est l'erreur de l'interpréteur, jamais une écriture hors de
`y`. Un `k` de 2^20 cellules ou plus reçoit un registre ou sa vérification, pour que les octets que `k` ajoute à une
adresse soient exacts. Les tests font tourner chaque boucle de ce genre avec le JIT éteint, hot et toujours, avec un
index hors de l'array, un float dans la liste, la liste écrite pendant que les boucles tournent, et le dépassement de
`colptr[j + 1] - 1` et de `j + k`, et le fuzzer fait des produits sparse dont le dernier appel casse une liste de l'une
de ces façons.

**Un guard à l'intérieur d'un if.** Un guard qui échouait renvoyait l'exécution à l'interpréteur avant l'instruction de
la boucle qui le contenait, et seulement tant que rien de cette instruction ne s'était vu : une écriture dans un array, ou
un pas, l'empêchait. Maintenant, chaque instruction d'une branche d'un if à l'intérieur de la boucle est un point à elle,
d'où l'interpréteur peut repartir : il fait tourner le reste de cette branche, puis le reste de chaque bloc autour, puis
les instructions de la boucle d'après. Et un pas ou un appel avant le guard ne l'empêche plus : l'exécution repart avec
le fuel qu'elle avait au début de l'instruction, si bien que l'interpréteur compte de nouveau ces pas, comme si le code
natif ne les avait jamais faits. C'est la *deoptimization* (le retour du code optimisé vers l'interpréteur) à
l'instruction, comme HotSpot la fait au bytecode (Hölzle, Chambers et Ungar, 1992, qui l'ont nommée).

**Ce qu'il ne sait pas faire, il le laisse.** Une instruction dans une branche d'un if que le JIT ne sait pas faire, comme
`return failed(...)` ou `io.Print`, ne laisse plus toute la boucle à l'interpréteur : l'exécution retourne à
l'interpréteur avant elle, l'interpréteur la fait, et la boucle revient au code machine à son tour suivant. De telles
instructions sont *cold* (froides) : elles tournent rarement, comme les chemins d'erreur et la fin d'une boucle. La
boucle est alors refaite avec celles qui donnent une valeur à une variable, et les instructions qui les suivent dans
leur branche, hors de ce que regarde le JIT, pour qu'une variable à laquelle elles seules donnent une valeur, comme un
tampon refait quand il est plein, reste un array de la boucle. Une instruction qui n'en donne à aucune, comme
`buf[used + 1] = t` après cette branche, est alors essayée de nouveau, puisque ce qui l'avait tenue dehors n'était
peut-être que le fait que le tampon n'était pas encore un array de la boucle. Un appel d'une petite fonction dont le
corps donne un texte à un endroit et un nombre à un autre est fait de la même façon : inliné (son corps mis à la place
de l'appel), son chemin des nombres en code machine, et son chemin du texte un retour à l'interpréteur, qui refait
l'appel.

Une instruction cold qui tourne à presque chaque tour coûte plus qu'elle ne rapporte : chaque tour quitte le code
machine et y revient, environ 450 ns, ce que le code natif gagne sur 8 à 20 pas d'une boucle de floats. Donc dès qu'une
boucle est retournée 64 fois à l'interpréteur pour des instructions cold, et que son code machine a fait en moyenne
moins de 12 pas pour chacune, son code s'en va et la boucle est à l'interpréteur pour de bon, jamais plus lente que
l'interpréteur. Mesuré le 2026-11-14 sur une boucle de 10^6 tours dont la branche laissée à l'interpréteur tourne tous
les e tours, le meilleur de 5, en ms :

| e | Avant | Maintenant | Interpréteur seul |
|---:|---:|---:|---:|
| 1 | 1 011 | 75 | 75 |
| 4 | 136 | 31 | 31 |
| 8 | 60 | 25 | 25 |
| 16 | 28 | 28 | 21 |
| 64 | 8,2 | 8,1 | 17 |

`stats.MonteCarlo` rassemblait d'abord ses tirages un par un avec `x = f()` sous `if k > 1`, que le code natif ne savait
pas appeler : 10^6 tirages prenaient 539 ms (la médiane de 21 lancements), contre environ 120 en interprété. Cette boucle
tourne maintenant en code machine de bout en bout, `f` et son tirage compris (ci-dessous) : 8,9 ms.

**Les tests et les sortes.** `(fa > 0.0) == (fb > 0.0)` compare deux tests ; `value.IsNumber(x)`, `value.IsText(x)` et
les autres tests de sorte regardent l'étiquette du bloc de la valeur, ou n'ont besoin d'aucun test quand le JIT connaît la
sorte ; et une petite fonction qui est un seul test, comme `isFinite(x) = value.IsNumber(x) and x - x == 0.0`, est faite
sur place, un test comme un autre.

**Les tirages.** `random.Float()` est fait sur place, comme l'est `math.Sqrt(x)` : le pas de SplitMix64 (Steele, Lea et
Flood, 2014), les mêmes instructions que celles de l'interpréteur, sur le même état, si bien que les mêmes floats
viennent dans le même ordre quel que soit celui qui les tire. L'état fait 64 bits, gardés comme les bits de l'unique
cellule d'un array de floats que l'interpréteur et le code machine lisent et écrivent tous deux. Un tirage change
quelque chose que le programme voit, comme le fait une écriture dans un array : aucun guard après lui ne peut renvoyer son
instruction à l'interpréteur, qui tirerait de nouveau, et seuls le propre code de l'unité et les corps qu'elle inline
tirent, pour qu'aucun appel d'une autre fonction compilée n'en cache un. La seule mémoire qu'écrit un tirage, ce sont les
8 octets de cette cellule, dans un array que std/random garde pour lui et ne donne jamais à un programme. Une boucle de
10^6 appels de `f()`, où `f = () -> random.Float()`, prend 7,3 ms au lieu de 65 (les médianes de 21 lancements,
2026-11-14).

**De petits arrays de floats.** Un array d'au plus 15 floats qu'une boucle refait à chaque tour, comme l'état d'une
équation, `y = y + h * f(t, y)`, n'est jamais fait tant que dure l'exécution : ses cellules sont dans des places de la
frame, dans une partie de la pile des floats, et chaque opération cellule par cellule devient quelques instructions sur
ces places, les opérations d'une même instruction fusionnées, sans array entre elles. Dans
`k2 = f(t + c2 * s, y + (s * a21) * k1)`, l'argument est fait cellule par cellule, `y[j] + (s * a21) * k1[j]` pour
chacune des 3 cellules, dans 3 places ; et `f`, ici `lorenz(t, y) = [sigma * (y[2] - y[1]), ...]`, est inlinée : les
3 cellules de son littéral vont dans les places de `k2`.

Chaque opération compte ses pas comme le font les natives de l'interpréteur, un pour un array de moins de 16 cellules,
et les mêmes cellules, dans le même ordre, donnent les mêmes floats : une somme additionne à partir de 0.0, chaque
cellule à son tour, comme celle de l'interpréteur. Quand l'exécution finit, ou retourne à l'interpréteur, chaque
variable de ce genre à laquelle elle a donné une valeur redevient un array, de la même forme ; une fonction qui donne un
array d'une autre taille retourne à l'interpréteur. C'est le *scalar replacement* des arrays, comme pour les maps
ci-dessus, et la fusion des opérations sur les arrays que faisaient les compilateurs d'APL (Abrams, 1970).

Il compile les nombres et les boucles sur eux, les arrays de floats, d'entiers et de valeurs lus et écrits par index, les
petits arrays de floats faits et travaillés cellule par cellule, les appels entre versions compilées, la récursion, dans
une boucle les champs des maps et des structs et les nouvelles qu'elle y fait, et les appels d'une fonction tenue dans
une variable, comme le montre la partie suivante.

Une division ou un modulo d'entiers par une puissance de deux, comme `math.Mod(i, 4)`, devient un décalage ou un masque
de bits : une instruction de division coûte des dizaines de cycles, un masque un seul. Les résultats sont ceux de la
floored division (la division arrondie vers le bas), que donnent le `Div` et le `Mod` de Cesia, pour les nombres négatifs
aussi : `math.Mod(-7, 4)` vaut 1 dans les deux.

### Ce que coûte sa fabrication

Le code machine prend du temps à faire, qu'un run paie avant de gagner quoi que ce soit. MIR passe 6 à 7 µs sur chaque
ligne du texte que lui donne le JIT, à son niveau 2, où il travaille en SSA form, numérote les valeurs, sort d'une boucle
ce qu'elle ne change pas et alloue les registres (mesuré sur une copie de MIR avec une horloge sur chacune de ses passes :
faire la SSA form prend un quart du temps, allouer les registres un sixième, la liveness des valeurs, savoir où chacune
sert encore, un dixième). Son niveau 1 fait du code en 40 % de temps en moins, et `matmul` tourne alors moitié plus
longtemps : le JIT se sert donc des deux, l'un après l'autre (ci-dessous), et donne moins de lignes à MIR :

- Les chemins qu'une exécution prend quand il se passe quelque chose de rare, une vérification qui échoue, une limite,
  une erreur, écrivent ce dont l'interpréteur a besoin pour continuer, et faisaient les quatre cinquièmes des lignes de
  `fib`. Les stubs (les petits bouts de code de ces chemins) de ceux qui ne reviennent jamais finissent désormais dans un
  bloc que leur fonction partage, un pour une erreur, un pour une frame au-delà de la limite de profondeur, un pour un
  appel qui remonte après que sa fonction appelée s'est arrêtée : chaque stub met ses propres valeurs dans quelques
  registres et y saute.
- La frame la plus extérieure d'une version, celle qu'appelle l'interpréteur, appelle une copie imbriquée de la version
  au lieu d'en contenir le code inline : elle tourne une fois par appel venu de l'interpréteur, et la copie imbriquée
  fait le travail. Cela a aussi corrigé une boucle qui appelait sa propre fonction : MIR refusait l'appel, et son erreur
  éteignait le JIT pour le reste du programme.
- Les vérifications des arrays d'une exécution, et ses constantes, sont écrites une fois pour son début et ses reprises,
  et non deux fois.
- La base de la frame d'une fonction appelée dont le code est inline est écrite à partir de la base de la fonction
  elle-même et d'une constante, donc aucun registre ne la tient à travers un appel.

L'unité de `fib` est passée de 1 200 lignes et 7,4 ms de compilation à 700 lignes et 3,4 ms ; les deux unités de
`matmul`, de 1 310 lignes à 1 090, et de 10,4 ms à 8,4. Un stub qui revient dans sa boucle, celui qui prend un nouveau
quantum de fuel, reste inline : sous forme d'appel, il faisait garder par MIR chaque float de la boucle en mémoire à
chaque tour, autour d'un appel qu'il ne fait presque jamais. Ce qui reste du coût fixe, à côté du démarrage du processus
(2,6 ms) : charger le plugin, 0,65 ms, et la compilation de MIR, 3 à 4 ms par unité.

**Deux niveaux.** MIR fait du code à des niveaux : le niveau 2, celui ci-dessus, et le niveau 1, qui saute les passes en
SSA form et prend de 30 à 60 % de temps en moins, d'autant plus que l'unité est grande, pour un code qui tourne jusqu'à
moitié plus longtemps, comme celui de `matmul`. Chacun convient à une exécution : une exécution courte ne devrait payer
que la compilation la plus rapide, une longue devrait faire tourner le code le plus rapide. Le code machine d'une unité
est donc fait d'abord au niveau 1, et son niveau 2 vient plus tard, depuis un autre cœur :

- **Le niveau 1 d'abord.** Chaque unité est faite au niveau 1, sur le domaine principal, comme avant. L'unité de
  `ode.Solve` avec les équations de Lorenz, 3 612 lignes de MIR, prend 18 ms au niveau 1 au lieu de 42 au niveau 2 (MIR
  seul).
- **Hot au niveau 1.** Chaque exécution de l'unité ajoute les pas qu'elle a faits, que l'exécution compte de toute façon
  pour ses checkpoints. Dès qu'ils atteignent 1 000 pas pour chaque ligne du texte de l'unité, celle-ci reçoit son
  niveau 2. Un pas de code machine prend de 3,8 à 5,3 ns sur le pas de Lorenz et le produit sparse, et MIR prend de 5 à
  6,5 µs par ligne au niveau 1 : de 1 000 à 1 700 pas par ligne, si bien qu'une unité reçoit son niveau 2 dès qu'elle a
  tourné à peu près aussi longtemps que son niveau 1 a pris à faire. La taille de l'unité est dans le seuil, comme V8
  demande à une fonction plus de ticks de son budget avant TurboFan que son bytecode est grand : un code plus grand coûte
  plus à faire, donc il doit d'abord tourner plus longtemps. Des seuils de 2 000 et 4 000 pas par ligne étaient plus
  lents ou à égalité sur chaque programme ci-dessous.
- **Dans un autre domaine.** Un domaine OCaml (un fil d'exécution qui tourne en parallèle sur un autre cœur) fait le
  niveau 2 à partir du même texte, dans un contexte de MIR à lui, sans le verrou du domaine, si bien que le domaine
  principal et ses collectes continuent. Un seul niveau 2 est fait à la fois ; une unité devenue hot entre-temps
  redemande à son exécution suivante.
- **Pris à un point sûr.** Avant chaque exécution du code machine de n'importe quelle unité, le domaine principal regarde
  si un niveau 2 est fait, et le met dans son unité. À ce moment, aucun code machine ne tourne nulle part : il ne rappelle
  jamais OCaml, et un programme tourne sur un seul domaine. Les deux niveaux viennent du même texte, si bien que la frame,
  qui est celle de l'interpréteur, et chaque point où une exécution repart, après un quantum de pas, une collecte ou un
  bail, veulent dire la même chose dans les deux : l'échange est une adresse écrite, et une fiber arrêtée entre deux
  quanta du niveau 1 continue dans le niveau 2. HotSpot et V8 installent le nouveau code au prochain appel d'une méthode,
  et remplacent une frame qui tourne par l'*on-stack replacement* (le remplacement sur la pile) au retour en arrière
  d'une boucle, qui traduit la frame de la disposition d'un compilateur à celle de l'autre ; ici, rien n'a besoin d'être
  traduit.
- **Libéré.** Chaque unité a son propre contexte de MIR, si bien que son code peut partir seul : celui du niveau 1 à
  l'échange, et celui d'une unité dès que rien ne la tient plus, par un finaliser du collecteur, comme quand sa boucle
  est refaite pour de nouvelles valeurs. Un contexte coûte environ 0,13 ms à faire et 120 KB, ce que paie un programme
  d'une centaine de petites unités, chacune hot juste avant sa fin : 147 ms au lieu de 139, et 39 MB au lieu de 27
  (`units.ce` ci-dessous).
- **Sûr.** L'autre domaine ne lit que le texte de l'unité, que seul le propre générateur de Cesia écrit, et deux cellules
  atomiques ; il ne touche jamais l'unité, que le domaine principal tient jusqu'à ce qu'il prenne son niveau 2, si bien
  qu'aucune unité ne meurt pendant que son niveau 2 est fait. L'état de MIR est propre à un contexte : les deux tables que
  ses contextes partagent ne sont écrites que par le premier, avant qu'aucun autre domaine ne démarre. Les pages de code
  ne sont jamais à la fois écrivables et exécutables, et le niveau 2 d'une unité est écrit dans des pages à lui pendant
  que son niveau 1 tourne. Les tests font du code sur deux domaines à la fois, libèrent des contextes pendant que le code
  de l'autre domaine tourne, échangent les niveaux sous quatre fibers qui se relaient dans une unité, et vérifient que
  les unités qui meurent ne laissent aucun contexte derrière elles.
- **`CESIA_JIT=always`** fait le niveau 2 à la fin de la première exécution d'une unité et l'attend, si bien que les
  tests et le fuzzer font tourner l'interpréteur, le niveau 1 et le niveau 2 aux mêmes points à chaque lancement.

Mesuré le 2026-11-13, profil `release`, sur la machine de *Ce qu'il gagne*, plus bas : chaque programme 11 fois, alterné
avec le binaire d'avant, qui ne faisait que le niveau 2, du début du processus à sa fin ; le lancement le plus court,
puis la médiane, en ms :

| Programme | Avant | Deux niveaux |
|---|---:|---:|
| Lorenz sur [0, 100] et [0, 50] | 83,0 ; 85,7 | 66,2 ; 67,8 |
| Lorenz sur [0, 2 000] | 255,1 ; 263,3 | 252,6 ; 261,5 |
| `structs` | 51,3 ; 56,1 | 40,0 ; 41,2 |
| `real/particles` | 53,8 ; 53,8 | 48,3 ; 48,7 |
| `optimize.Root`, 22 000 zéros | 71,2 ; 72,4 | 67,8 ; 68,5 |
| `matmul` | 44,6 ; 46,2 | 44,4 ; 45,0 |
| `dyn` | 59,5 ; 61,0 | 60,1 ; 61,4 |
| `units.ce`, 100 petites unités | 138,8 ; 139,8 | 146,8 ; 148,2 |
| `io.Print(1)`, le démarrage | 2,5 ; 2,7 | 2,5 ; 2,8 |

`fib`, `mandel`, `nd`, `nd-2d` et le produit sparse sont à 3 % près à leur plus court, tout comme `real/csv` et
`real/json`, qui passent leur temps hors du code machine. Les exécutions courtes gagnent ce que le niveau 1 économise sur
la compilation ; les longues gardent la vitesse du niveau 2, et gagnent aussi sa compilation, faite sur un autre cœur.
`dyn` perd une milliseconde : sa boucle fait tourner son niveau 1 jusqu'à ce que son niveau 2 arrive.

Là où les géants font plus : HotSpot a cinq niveaux, l'interpréteur, C1 avec et sans profils, et C2, qui compile avec ce
que les profils ont vu ; V8 en a quatre, Ignition, Sparkplug, Maglev et TurboFan. Leurs niveaux du haut spéculent sur
les types et les branches que les niveaux du bas ont vus, et peuvent être plusieurs fois plus rapides qu'eux ; les deux
niveaux de Cesia sont le même texte, mieux fait, au plus moitié plus rapide l'un que l'autre, puisque sa spéculation
est déjà dans le texte, venue de la frame de l'interpréteur. Ils compilent sur plusieurs threads, à partir de files de
méthodes, et jettent le code des méthodes devenues froides ; Cesia fait un seul niveau 2 à la fois, et garde le code
d'une unité aussi longtemps que l'unité vit. La machine virtuelle Jalapeño d'Arnold et d'autres (2000) recompile une
méthode quand le temps qu'elle doit faire gagner dépasse le temps de la compiler, en s'attendant à ce qu'une méthode
tourne encore aussi longtemps qu'elle a tourné. La règle de Cesia est plus simple, puisque le niveau 2 est fait sur un
autre cœur : une unité doit seulement avoir tourné aussi longtemps que son niveau 1 a pris à faire, ce qui empêche les
unités qui s'arrêtent vite de prendre l'unique niveau 2 en cours.

### Paris, guards et bails

Là où l'inférence ne peut pas prouver un type, le JIT *spécule* : il regarde les valeurs de la frame quand il compile, le
*type feedback* (ce que les valeurs déjà vues disent de leurs types), et parie qu'elles gardent leur sorte, que `p` reste
un `Particle` et `p.X` un float. Chaque pari est un *guard*, un test dans le code machine. Quand un guard échoue, le code
machine s'arrête avant le statement où il a échoué, chaque variable remise dans son slot comme l'interpréteur la veut, et
l'interpréteur continue à partir de ce statement : c'est un *bail*, que d'autres JIT appellent *deoptimization*. La
boucle retrouve son code machine à son tour suivant. La réponse est la même, un peu plus tard.

Entrer dans du code machine au milieu d'une boucle qui tourne déjà, à un checkpoint, s'appelle l'*on-stack
replacement* ; Cesia le fait pour les boucles, en mettant le compteur et la borne d'un `for` dans leurs slots.

### Les appels à travers une valeur

Un appel d'une fonction tenue dans une variable, comme `f(total, x)` où `f` vient d'une liste de fonctions, peut
atteindre une fonction différente à chaque fois. L'interpréteur note, à chaque appel de ce genre, les fonctions qu'il a
atteintes, quatre au plus. Le JIT parie sur elles : le code machine compare la fonction à la première, puis à la
deuxième, et appelle celle qui correspond comme il appelle une fonction nommée dans le code, ou copie son corps sur
place, ce qui s'appelle l'*inlining* ; une fonction qu'il n'a pas vue fait un bail, comme un guard qui échoue. C'est un
*polymorphic inline cache* (un inline cache pour plusieurs formes), l'idée de Hölzle, Chambers et Ungar (1991), dont V8
et HotSpot se servent pour la même sorte d'appel. Un appel qui a atteint cinq fonctions ou plus est *megamorphic* (il a
trop de formes pour un cache) : le JIT le laisse à l'interpréteur, tout comme un appel d'une fonction qui a capturé des
variables. Une fonction qui prend ou donne d'autres valeurs que des nombres, comme un petit array de floats ou un texte
sur un chemin d'erreur, est inlinée quand elle est petite, sans boucle : son corps est fait sur place, et ce qu'il ne
sait pas faire retourne à l'interpréteur, qui fait l'appel.

Le test porte sur le *code* de la fonction, pas sur la fonction : chaque fonction a l'identité de son code, la sienne.
Quand le prompt (la ligne où l'on tape du code à côté du programme) ou une cell d'une session (un morceau d'un notebook,
un cahier de calcul, que fait tourner un processus Cesia à part) définit de nouveau une fonction avec le même code, la
nouvelle prend l'identité du code de l'ancienne, et le code machine d'une boucle qui appelait l'ancienne à travers une
valeur lance la nouvelle tout de suite, refait ni par le JIT ni par MIR. Le même code veut dire : le même nom, le même
texte sur les mêmes lignes du même fichier, pour qu'une erreur s'affiche pareil ; le même arbre, chaque nom lié à la
même variable ou à la même fonction ; et rien dont le sens dépend du module qui la définit, qui est un autre à chaque
lancement d'une cell : pas de struct nommée, ni de champ, de méthode ou de clé privés lus par leur nom, et les mêmes
packages utilisés sans interface déclarée dans la cell, puisqu'une méthode trouvée à travers une interface est cherchée
depuis là. Une fonction qui appelle une autre fonction de sa cell, ou elle-même, lit un nom de ce nouveau module : elle
est refaite, comme la première fois ; les boucles de la fonction elle-même aussi, qui appartiennent à la fonction et non à
son code. La cell de résolution d'un notebook de Lorenz, `lorenz` définie de nouveau puis `ode.Solve` sur [0, 50], prend
2,2 ms au lieu de 53 à 64 ms, le temps de refaire la boucle d'ode avec une fonction de plus à son appel de `f`, et de
22,7 ms pour de bon une fois que cet appel en avait rencontré cinq (médianes de 21 lancements, 2026-11-18). Une fonction
définie de nouveau au même endroit, la même ou changée, prend la place de l'ancienne parmi les quatre dont un appel se
souvient.

Une boucle dont le code machine est jeté, comme quand une variable qu'il a prise pour une constante tient un autre
nombre, le refait, et après huit codes jetés reste à l'interpréteur pour de bon, pour qu'un code qui échoue sans cesse ne
soit pas refait encore et encore. Deux sortes de codes jetés ne comptent pas : celui dont les lancements ont fait autant
de pas que sa fabrication en a coûté, qui s'est remboursé ; et celui qui a pris une variable d'une cell que la session a
relancée, que la session a oubliée et qui ne tiendra plus jamais de nombre, comme le fait une modification de la cell des
paramètres de ce notebook. Chacune de ces modifications refait la boucle d'ode, 43 ms au lieu de 22,7 interprétée, et les
lancements d'après reprennent 2,2 ms.

Un nombre donné à une variable d'un module *en place*, comme [cells.Set] donne celui d'un slider, laisse la variable où
elle est. Le code machine lit une telle variable dans un slot : avant chaque lancement, le moteur y écrit la valeur de la
variable, vérifiée de la sorte de nombre que prend le code, un Int ou un Float, et le code la charge dans un registre
quand il commence, partout où l'unité la lit, dans la boucle, dans une fonction inlinée dedans ou dans une fonction
qu'elle appelle. Il le fait pour les variables des modules que lance une session, les seules qu'une session peut changer
en place, dès leur premier code ; et pour toute autre variable une fois qu'elle a *bougé* sous le code machine, comme une
que le code du haut d'un fichier donne de nouveau : le code qui a pris son nombre pour une constante est jeté une fois,
comme plus haut, et la variable est marquée. Chaque nouveau nombre de cette sorte fait alors tourner le même code : un pas
du slider de `rho` dans le notebook de Lorenz, `rho` donné puis `ode.Solve` sur [0, 50] relancé, prend 2,6 ms au lieu de
24, quand chaque pas refaisait la boucle d'ode, 40 à 70 ms, jusqu'à ce que la boucle reste interprétée pour de bon
(médianes de 21 pas, 2026-11-18). Une variable d'un autre module reste une constante du code jusqu'à ce qu'elle bouge,
comme les 38 coefficients du pas d'ode : rien n'est lu à chaque lancement qui n'a pas besoin de l'être. Un nombre de
l'autre sorte, un Int là où le code a pris un Float, jette le code, comme une constante changée. Les marques tiennent au
plus 4 096 variables, puis repartent de zéro, ce qui coûte un code refait une fois. Un fuzzer de sessions,
`tests/jit/slider-fuzz.ce`, bouge des sliders au hasard parmi des modifications de cells et vérifie que chaque réponse est
celle de l'interpréteur.

Rien de cela ne fait tourner du code avec une mauvaise valeur : l'identité d'un code est un nombre que donne la session,
jamais un hash (une empreinte calculée) que deux codes pourraient partager ; la session compare les deux arbres entiers
avant de donner celle de l'ancien ; les nombres qu'un code a pris sont vérifiés avant chacun de ses lancements, comme pour
tout code ; et la session garde la dernière fonction d'au plus 1 024 noms, si bien qu'une session qui définit des
fonctions pendant des heures n'en garde pas plus. Un fuzzer de sessions (un programme qui essaie des cas au hasard),
`tests/jit/twins-fuzz.ce`, définit de nouveau des fonctions au hasard, les mêmes ou changées, et vérifie que chaque
réponse est celle de l'interpréteur.

Un appel sans argument, comme `f()` dans les tirages un par un de `stats.MonteCarlo`, est fait de la même façon :
l'interpréteur note les fonctions qu'il atteint, comme il le fait pour un à trois arguments, et une fonction sans
paramètre infère ses variables et son résultat, comme le fait une fonction appelée avec des arguments typés, si bien
qu'on sait que `() -> 0.25` donne un float. Un tel appel prenait 37 ns, toujours dans l'interpréteur ; il prend 2,2 ns,
comme `f(k)`, et 4,1 ns quand `f` tire au hasard, `() -> random.Float()` (les médianes de 21 lancements, 2026-11-14).

```text
f(total, x)                      in machine code
├── f is (a, b) -> a + b ?       total + x, unboxed, inline
├── f is (a, b) -> a * 0.5 + b ? total * 0.5 + x, inline
└── else                         back to the interpreter, before the statement
```

### Les appels avec des defaults et des arguments nommés

Un paramètre peut avoir un *default* (une valeur par défaut), comme `defn f(x, step = 1)`, et un appel peut l'omettre,
`f(i)`, le donner, `f(i, 2)`, ou le nommer, `f(i, step = 2)`, les noms dans n'importe quel ordre. L'interpréteur lie un
tel appel une fois, quand il le compile : chaque argument va à son paramètre, par sa place ou par son nom, et les
arguments sont faits dans l'ordre des paramètres, quel que soit l'ordre où ils sont écrits, si bien que la première
erreur est toujours la même. Un paramètre omis a le type *pas encore de type* dans les types de la version : la version
est celle de ces types, et elle fait le default dans son propre frame, après le pas de l'appel, comme un frame de Python
fait ses defaults quand il commence.

Le code machine laissait à l'interpréteur tout appel d'une fonction qui a un default, et tout appel qui nomme un
argument, et la boucle autour d'un tel appel restait interprétée : 10^7 appels de `f(i)` prenaient 321,6 ms, contre
27,3 pour une fonction sans default. Il lie maintenant l'appel comme l'interpréteur et appelle la même version.
Inliné, le corps de la fonction appelée fait sur place, le default est fait après le pas de son frame, dans le registre
du paramètre. Appelé, l'appelant passe un nombre quelconque dans ce registre, et l'entrée de la fonction appelée fait
le default après son pas, comme elle le faisait déjà pour un appel venu de l'interpréteur. Un test de feuille qui lit
un default, comme `if n < lim` avec `lim = 3`, est fait à l'appel quand le default est un littéral, qui ne coûte alors
rien avant le pas (l'*inlining* partiel de [Ce qu'il produit](#ce-quil-produit)). Un *self tail call* (l'appel d'une
fonction à elle-même en toute dernière position, qui boucle au lieu d'empiler un frame) vers une autre version, comme
`count(n - 1, acc + 1)` dans le frame que `count(50)` a fait avec `acc = 0`, est un appel, dans un frame à lui, comme
celui de l'interpréteur, là où il mettait fin au code machine de toute la fonction : l'interpréteur faisait alors le
frame du dessus de chaque `count(50)`.

Mesuré le 2026-11-25, profil `release`, 21 lancements de chacun en alternance avec le binaire de main, du début du
processus à sa fin ; les médianes et leurs intervalles à 95 %, en ms :

| Appel dans une boucle, 10^7 fois | Avant | Maintenant |
|---|---:|---:|
| `f(i)`, `step` laissé à son default | 321,6 (320,6–324,3) | 27,0 (27,0–27,3) |
| `f(i, 2)` | 284,4 (283,3–285,6) | 27,3 (26,9–27,7) |
| `f(i, step = 2)` | 283,0 (282,0–285,3) | 27,1 (27,0–27,3) |
| `f(i, 1)`, une fonction sans default | 27,3 (27,1–27,8) | 27,4 (27,1–28,8) |
| `count(50)` 20 000 fois, un self tail call vers la version qui donne `acc` | 16,4 (16,2–16,6) | 10,5 (10,5–10,7) |

V8 faisait passer un appel qui a moins d'arguments que de paramètres par un *arguments adaptor frame* (un frame
d'adaptation des arguments), mis entre les deux, qui remplissait ceux qui manquent avec `undefined`, jusqu'en 2021, où
il a retiré ce frame et gagné jusqu'à 40 % sur de tels appels (Gomes, 2021). À côté des géants, 10^7 appels de `f(i)`,
`step` omis, prennent 26,7 ms, contre Python 3.14 1 017, Node 26 59,2, Lua 5.5 280, où `step = step or 1` tient lieu de
default, et LuaJIT 2.1 11,4 ; donné, 26,9, contre 980, 59,8, 272 et 11,4 ; nommé, `f(i, step = 2)`, 27,1, contre Python
1 142, Node 63,6 avec un objet pour les noms, Lua 1 675 avec une table, et LuaJIT 11,4 (tout le processus, médianes de
21 lancements en alternance). LuaJIT gagne : il démarre en une milliseconde environ et fait tout de suite de la boucle
du code machine, là où Cesia démarre en 4 et charge son JIT à la première boucle hot ; un tour coûte ensuite 1,7 ns à
Cesia et 1 à LuaJIT.

Ce qui reste interprété : un default qui n'est pas un nombre, comme un texte ou une liste ; un appel à travers une
valeur d'une fonction qui a des defaults ; un self tail call qui omet un argument ; et une récursion dont deux versions
s'appellent l'une l'autre, comme `fib(n, lim = 2)` qui appelle `fib(n - 2, lim)`, la version de `lim` omis appelant
celle de `lim` donné, qui appelle la première : l'inférence ne suit pas un cycle entre versions, donc elle leur donne le
type n'importe quoi, et elles tournent dans l'interpréteur, qui met alors chaque entier dans une boîte.

### Les appels de natives

Une native, une fonction de `std/` écrite en OCaml, comme `math.Abs` ou `text.ByteLength`, est déjà du code machine.
Jusqu'au 2026-11-26 le code machine ne l'appelait jamais, pour que rien ne collecte pendant une exécution, et une boucle
avec une instruction qui en appelait une restait dans l'interpréteur ; le code machine l'appelle maintenant à travers
OCaml quand ça paie ([Le code machine qui appelle OCaml](#le-code-machine-qui-appelle-ocaml)). Le JIT en fait certaines
lui-même, sur place : celles de libm, comme `math.Sqrt`, `math.Log10` à `math.Atanh` et `math.Hypot`, les angles en
degrés, `math.SinDegrees`, `math.CosDegrees` et `math.TanDegrees`, réduits par `fmod` et `round` de libm comme
l'interpréteur les réduit, et `math.Abs`, `math.Div`, `math.Mod`, `list.Max` et `list.Min` de deux nombres,
`value.Len` d'un array, `random.Float`, et quelques-unes sur de petits arrays de floats. `math.Cbrt` est la racine cubique propre à
Cesia, correctly rounded (le float le plus proche de la vraie racine), et pas une fonction de libm : une boucle qui
l'appelle reste dans l'interpréteur, et un array la prend en un seul appel. L'appel des autres par l'interpréteur
prenait 28 à 36 ns. Un *sampling profiler* (un outil qui arrête le programme à intervalles
réguliers et note où il en est), ici `gdb` qui arrête le processus toutes les 10 ms et lit sa pile, 300 fois, sur
3 × 10^8 appels de `math.Abs(i)`, a dit où :

```text
math.Abs(i) in a loop, 31 ns a turn, interpreted    share of the samples
├── the turn of the loop, its sum and its store     26 %
├── the result looked for among the arguments       15 %   Array.memq
├── the argument boxed, an Int made of i            13 %
├── math.Abs itself, its Int made                   11 %
├── the wrapper of the native                       10 %
├── the call's closure, its site written             8 %
├── calls of closures of unknown arity               8 %   caml_apply2
└── the result unboxed                               6 %
```

Soit : le tour de la boucle, sa somme et son écriture, 26 % ; la recherche du résultat parmi les arguments
(`Array.memq`), 15 % ; l'argument mis dans une boîte, un `Int` fait de `i`, 13 % ; `math.Abs` lui-même et son `Int`,
11 % ; le wrapper de la native, 10 % ; la closure de l'appel, qui écrit son site, 8 % ; les appels de closures dont le
nombre d'arguments n'est pas connu d'avance (`caml_apply2`), 8 % ; le résultat sorti de sa boîte, 6 %.

La recherche du résultat parmi les arguments sert à une native qui rend l'un d'eux, comme `dict.GetOr` rend le
default qu'on lui a donné : l'appel ne partage pas ses arguments, pour que mesurer une variable la laisse *owned*, et un
résultat trouvé parmi eux doit être partagé avant d'avoir un second nom, sinon une écriture par l'un changerait l'autre
([copy-on-write](#value-semantics-et-copy-on-write)). Seule une liste, une struct ou une map *owned* a quelque chose à
partager : un nombre, un texte ou une valeur déjà partagée saute maintenant la recherche, un test du *tag* du résultat
(l'étiquette qui dit sa sorte). Une native sans argument, comme `sys.Now`, ne fait plus son array vide par un map des
arguments. Et le code machine fait lui-même `math.Abs` d'un entier, un entier négatif changé de signe avec son overflow
vérifié, pour que le plus petit entier soit l'erreur de l'interpréteur à l'appel ; une boucle qui l'appelait restait
interprétée.

Une erreur du système qu'une native laisse sortir, un `Sys_error` d'OCaml ou une erreur de Unix, au lieu de donner un
`Err`, finissait le programme avec une ligne qui ne nommait aucun endroit, ou avec une erreur interne, et arrêtait
toutes les fibers. C'est maintenant un panic du genre io à l'appel de la native, qui arrête sa fiber seule, comme tout
panic : un filet de sécurité, puisque chaque native de `std/` essayée donne déjà un `Err`, le dossier courant supprimé
compris. Installer un *handler* d'exceptions d'OCaml (le code qui rattrape une exception) pousse deux mots sur la pile,
l'adresse du handler et le handler d'avant, et le retirer les enlève (Sivaramakrishnan et d'autres, 2021) ; un handler
dans le *wrapper* (l'enveloppe) de chaque native gardait aussi le contexte et la native pendant l'appel, neuf
instructions de plus : avec lui, 10^7 appels de `text.ByteLength` prenaient 274,7 ms au lieu de 269,8, et de `sys.Now`
437,0 au lieu de 422,9, 0,5 et 1,4 ns par appel, et l'écart sur `text.Slice` restait dans le bruit de ses allocations.
Donc aucun handler n'est installé à un appel : l'erreur monte, comme un panic, jusqu'à ce qui rattrape déjà les panics,
l'exécution du programme, de chaque fiber et de chaque test, qui en fait le panic qu'elle est, au site que l'appel de la
native a écrit avant de la lancer. Cela ne coûte rien tant que rien n'est levé.

Mesuré le 2026-11-25, profil `release`, 21 lancements de chacun en alternance avec le binaire de main, tout le
processus ; les médianes et leurs intervalles à 95 %, en ms :

| Boucle de 10^7 appels | Avant | Maintenant |
|---|---:|---:|
| `math.Abs(i)`, maintenant du code machine | 302,1 (300,2–305,4) | 20,2 (20,1–20,6) |
| `text.ByteLength(s)` | 322,7 (319,5–324,4) | 269,8 (267,8–273,4) |
| `sys.Now()` | 517,6 (515,7–520,5) | 422,9 (420,9–424,2) |
| `text.ByteLength(text.Slice(2, 4, s))`, deux appels | 1 250,4 (1 247,5–1 262,8) | 1 098,5 (1 097,0–1 106,9) |

CPython 3.11 appelle une fonction intégrée écrite en C, comme `len()`, directement depuis l'instruction de l'appel, que
son interpréteur adaptatif spécialise pour elle une fois qu'il l'y a vue, sans la convention générale d'un appel :
jusqu'à 20 % plus vite (PEP 659, et les notes de Python 3.11). À côté d'eux, 10^7 appels de la valeur absolue d'un
entier prennent 19,8 ms dans Cesia, maintenant du code machine, contre Python 730, Node 83,3, Lua 192 et LuaJIT 11,4 ;
de la longueur d'un texte, 268, contre Python 641, Node 50,6, où la longueur est une propriété et pas un appel, Lua 239
et LuaJIT 11,4 ; de `math.Sqrt`, que le code machine de Cesia fait lui-même, 49,2, contre 763, 53,2, 205 et 11,4.
L'interpréteur de Lua appelle `string.len` en 24 ns par tour, contre 27 pour Cesia : son appel passe les arguments sur
sa pile, là où celui de Cesia fait un array et les met dans des boîtes, comme une native les prend. Node et LuaJIT font
de tels appels du code machine ; Cesia ne le fait sur place que pour les natives que son JIT connaît, et appelle les
autres à travers OCaml ([Le code machine qui appelle OCaml](#le-code-machine-qui-appelle-ocaml)).

### Les versions qui donnent des valeurs

Jusqu'au 25 novembre 2026, une version n'était du code machine entière que si l'inférence prouvait que son résultat est
un nombre. Un test qui boucle et donne un Bool, comme `isPrime(k)`, une recherche qui donne un indice ou `missing`, une
récursion qui fait des maps, restaient interprétés, et une boucle qui en appelait une aussi, car le code machine
n'appelle que du code machine : autour de `if isPrime(k)`, `for k in 1..300000` tournait dans l'interpréteur, et chaque
appel d'`isPrime` entrait dans le code machine pour son `while` et en sortait. Maintenant une version est candidate quoi
qu'elle donne :

- Ses variables sans type sont des valeurs dans des registres, comme ses paramètres et son résultat. Une valeur est
  marquée partagée là où l'interpréteur la marque ([copy-on-write](#value-semantics-et-copy-on-write)) : quand une
  variable en prend une qu'une autre variable, un champ ou une case tient, quand un `return` en donne une, et quand un
  appel en passe une à un paramètre que la fonction appelée garde, comme un paramètre qu'elle rend. Le code machine
  n'avait pas cette dernière marque, pour les appels qu'il inlinait aussi : après `q = same(p)`, avec `same(p) = p`,
  `q.X = 5.0` changeait aussi `p`, dans le code machine seulement, un bug du JIT que `tests/jit/value-results.ce`
  vérifie maintenant dans les trois modes.
- Une valeur prise comme condition est testée comme `true` ou `false` ; toute autre est l'erreur de l'interpréteur à la
  condition, avec son message : le code natif met la valeur dans un slot de la frame et donne le code de l'erreur, et le
  test de l'interpréteur lui-même fait le message. Une valeur comparée à `missing`, `true` ou `false` est une
  comparaison de deux mots.
- L'appel d'une telle version par une boucle est un appel du code natif au code natif une fois que cette version se
  lower (se traduit en IR), avec les versions qu'elle appelle. Un *dry lowering* (une traduction faite pour voir, puis
  jetée) en décide avant que l'appel n'y engage son unité, pour qu'un appel que le code machine ne sait pas faire, dans
  une branche que la boucle prend rarement, reste une instruction laissée à l'interpréteur. Une version dont le corps
  appelle une native que le JIT ne fait pas, ou tient un texte fait de morceaux, un `match`, un `?`, un `in`, une
  compréhension ou une fonction littérale, est refusée tout de suite, avant que les versions qu'elle appelle ne soient
  traduites pour rien. Une version rencontrée de nouveau pendant son propre dry lowering, comme deux versions d'une
  fonction qui s'appellent l'une l'autre (`betaQuantile(a, b, t, up)` de `std/stats` appelle
  `betaQuantile(b, a, t, 0.0)`, la version de l'autre ordre des types), est vérifiée par la traduction en cours, qui la
  tient alors : traduite de nouveau dans une unité à elle, elle rencontrait l'autre de nouveau, et ainsi de suite jusqu'à
  ce que la mémoire soit épuisée (`tests/jit/whole-cycle.ce`).

Le difficile est la mémoire. Le code natif n'appelle OCaml que comme le dit la partie suivante, donc rien d'autre ne
collecte pendant qu'il tourne : chaque
tour d'une boucle *réserve* les mots qu'il va faire, et quand le minor heap (le petit tas où vont les nouveaux blocs) en
manque, l'exécution sort, l'allocation de l'interpréteur collecte, et l'exécution revient. Une frame imbriquée, la frame
d'un appel que fait le code natif, ne peut pas sortir, car les registres de son appelant seraient perdus. Une frame
imbriquée à court de place *s'arrête* donc : l'appel d'une boucle revient alors à l'interpréteur, qui fait cette
instruction, et la boucle continue en code machine à son tour suivant ; une version entière, appelée par l'interpréteur,
tourne une fois de plus après une collection, et quand elle est encore à court, l'interpréteur fait l'appel depuis son
début, avec les mêmes pas, puisque rien ne s'en est vu. Une version à court de place deux fois fait plus que ce que le
minor heap tient entre deux collections : ses appels sont ceux de l'interpréteur ensuite. Pour que ces arrêts soient
rares, une boucle dont les appels font des valeurs vérifie, à chaque tour, la place d'un huitième du minor heap en plus
de ses propres mots, 262 144 mots une fois le tas agrandi, pour qu'une collection arrive au début d'un tour, où
l'exécution peut sortir, plutôt qu'au fond d'une récursion. Et ce que le code natif fait après un appel vérifie sa place
à nouveau, juste après cet appel, dont les frames imbriquées ont pu prendre ce que le tour avait vérifié : le fuzzer (un
programme qui fabrique des programmes au hasard et compare les résultats) a trouvé ce cas, un arbre de maps fait par une
récursion au-delà du minor heap, qui écrivait en dessous.

Charger le JIT coûte environ une milliseconde. Un programme court qui appelle 1 500 fois une aide sur des textes,
qu'aucun JIT ne compile, prenait 4,0 ms, et 5,0 une fois que de telles versions devenaient natives à 1 000 appels ; une
version qui donne une valeur attend maintenant 16 000 appels tant que rien n'a chargé le JIT, et le programme prend 4,43
ms, contre 4,39 avec le binaire de main (médianes de 21 exécutions). Et entrer dans le code natif depuis l'interpréteur
coûtait environ 250 ns, surtout le travail du moteur lui-même avant et après une exécution, sur des tableaux qu'une
version entière laisse vides ; une telle unité s'en passe maintenant, et l'entrée coûte environ 85 ns (10^6 appels d'une
petite version qui en appelle une autre, depuis une boucle que l'interpréteur garde, contre l'interpréteur seul).

Mesuré le 26 novembre 2026, profil `release`, 21 exécutions de chacun alternées avec le binaire de main, du début du
processus à sa fin, pendant que d'autres travaux tournaient sur la machine (charge de 2,6 à 4,0) ; la médiane, puis
l'exécution la plus rapide et la plus lente, en ms :

| Programme | Avant | Maintenant | Interpréteur seul |
|---|---:|---:|---:|
| les nombres premiers sous 300 000, `isPrime(k)` un test qui boucle | 244,6 (233,6–321,5) | 159,0 (152,0–238,3) | 615,6 |
| 20 000 arbres de 127 maps faits par une récursion, depuis une boucle | 131,7 (124,3–142,5) | 49,9 (42,6–62,8) | 114,8 |
| la même récursion, 100 000 appels depuis une boucle que l'interpréteur garde | 283,1 (271,7–308,4) | 110,0 (103,2–134,2) | 286,0 |
| une recherche qui donne un entier ou `missing`, 200 000 appels | 189,8 (178,7–236,5) | 113,1 (110,6–193,6) | 769,5 |

Les programmes de `bench/` sont les mêmes qu'avant, dans le bruit : ils ne font pas de tels appels. À côté des géants,
les mêmes programmes, le processus entier : les nombres premiers prennent 159 ms, contre Python 3.14 1 061, Node 26 110,
Go 1.26 121, Lua 5.5 337 et LuaJIT 2.1 57 ; les arbres 49,9, contre Python 438, Node 80, Go 89, Lua 661 et LuaJIT 198.
Node, Go et LuaJIT gagnent les nombres premiers : la boucle est une division, `math.Mod(n, d)`, à chaque tour, que Go et
Cesia font sur 64 bits, Node sur 32 quand ses nombres y tiennent, et LuaJIT en floats ; Cesia vérifie aussi le
dépassement de chaque `d * d` et compte ses pas. Les arbres sont à Cesia : une map est quelques mots pris au minor heap
en déplaçant un pointeur, faite entière, donc sans write barrier (le travail que demande au collector l'écriture d'un
pointeur dans un vieux bloc), et une exécution ne collecte rien avant sa fin.

Ce qui garde encore une version dehors est dans [Ce qui reste dans l'interpréteur](#ce-qui-reste-dans-linterpréteur). Le
code d'un serveur en est le cas : le chemin d'une
requête de Centauri, sa porte, sa session et sa route, appelle des natives à chaque pas, `dict.GetOr`, `text.Contains`,
`sys.Now`, les fonctions de `std/http`, fait des textes et tient des closures (des fonctions qui gardent des variables
d'ailleurs), et aucune de ses versions ne se lower, avant comme maintenant : une requête publique prend 19,2 µs, comme
avec le binaire de main (médianes de 21 exécutions de 20 000 requêtes chacune, sans le réseau), et un serveur de
Centauri répond à 13 000 requêtes de `/hello` par seconde sur un cœur, à côté de 28 000 pour `std/http` seul et de 28
000 par cœur pour le `net/http` de Go. Le code machine appelle maintenant OCaml pour ses natives, et ses versions ne se
lowerent toujours pas : la fin de la partie suivante dit ce qui garde chacune dehors.

### Le code machine qui appelle OCaml

Jusqu'au 2026-11-26, le code machine n'appelait jamais OCaml : rien ne collectait pendant qu'il tournait, et une unité
qui appelait une native de `std/` restait dans l'interpréteur, comme la boucle autour de l'appel. Maintenant le code
machine appelle une native comme l'interpréteur le fait : avec ses arguments en valeurs, à son site, depuis sa frame.
L'appel passe par la colle C, `cesia_jit_native` dans `src/sys/jit.c`, qui exécute une fonction OCaml du JIT, et cette
fonction exécute la native.

**Quelles natives.** Celles de `std/` qui ne demandent aucune permission et n'attendent jamais. Une attente gare une
fiber par un effect d'OCaml (un effet : le mécanisme d'OCaml 5 qui suspend un calcul pour le reprendre plus tard), et un
effect ne peut pas traverser un appel de C vers OCaml : il lève `Effect.Unhandled` là où il est fait (le manuel d'OCaml,
*Effect handlers*, *Semantics*). Donc les natives de `std/fiber` sauf ses tables, de `std/websocket`, dont les sockets
rappellent, de `std/cells`, `std/debug` et `std/sqlite3`, `sys.Sleep`, celles qui demandent une permission (fichiers,
réseau, processus, C) et celles des packages, comme celles de Cepheus, qui peuvent attendre un serveur, restent à
l'interpréteur, et l'unité avec elles : `CESIA_JIT_SHOW=1` nomme la native. Une native qui rappelle Cesia, comme
`value.Len` appelle le `len` d'une struct, peut quand même atteindre une attente : sa fiber attend alors là où elle
est, en faisant tourner le scheduler (l'ordonnanceur, qui choisit la fiber suivante) comme le programme principal,
plutôt que de se garer.

**Comment le collector et le code machine s'accordent.** Le code machine garde des valeurs dans des registres, et MIR
les garde à travers un appel dans les registres que l'appel préserve, ou dans ses slots de pile, comme le dit la
convention d'appel de C sur la plateforme (System V sur Linux et macOS, le x64 de Microsoft sur Windows) : le
collector (le garbage collector, qui libère la mémoire que plus rien ne tient) ne regarde aucun d'eux. Les règles
d'OCaml pour le C disent pourquoi c'est important (le manuel d'OCaml, *Interfacing C with OCaml*, *Living in harmony
with the garbage collector*) : une collection déplace les valeurs du young heap (le tas des valeurs jeunes, où elles
naissent) et n'écrit leurs nouvelles adresses que là où elle les connaît, donc une fonction C déclare chaque valeur
qu'elle tient à travers une allocation ou un appel d'OCaml, ses paramètres avec `CAMLparam`, ses variables avec
`CAMLlocal`, un array d'entre elles avec `CAMLlocalN`. Le code machine suit la même règle. Autour de chaque appel qui
peut collecter, une native, un appel d'une autre fonction de son unité, qui peut en appeler une, et les chemins lents
de la place et de la pile plus bas, il écrit les valeurs dont il a besoin après l'appel dans un bloc de local roots
(des racines locales : les cellules que le collector lit et met à jour) sur sa propre pile, disposé comme ces macros
disposent les leurs (`caml/memory.h` : le bloc suivant, le nombre de tables, le nombre de valeurs, les tables), le lie
à la liste du domain (le domaine : un cœur d'OCaml 5 et son tas) pour l'appel seulement, et relit les valeurs depuis
lui après : le collector les y lit, les déplace, et écrit où elles sont allées. Quelles valeurs : celles qu'une analyse
de liveness (de vivacité : quelles valeurs seront encore lues) en arrière sur les blocs de l'IR dit lues après l'appel
(Aho, Lam, Sethi et Ullman, *Compilers*, 2e édition, 9.2.5), chaque variable, qu'un retour à l'interpréteur écrit dans
son slot, et les premiers champs des constantes. Chaque registre de valeur tient une valeur dès le début de sa
fonction, l'entier 0 avant tout le reste, pour que le collector ne lise jamais un mot égaré. L'optimiseur de MIR ne
recharge rien d'une copie périmée : un appel efface ce qu'il sait de la mémoire, et un bloc dont l'adresse s'échappe
n'est jamais supposé privé.

Les piles bougent aussi : celles d'une nouvelle fiber tiennent 8 entrées et celles du programme principal 256, donc
elles sont dans le young heap jusqu'à ce qu'elles grandissent, et une native qui rappelle peut les agrandir. Le code
machine relit leurs adresses après chaque tel appel, et la colle C lui donne les nouvelles, depuis le contexte.

**Les erreurs.** Une exception que lève du code OCaml saute le code C entre elle et l'OCaml qui l'a appelé (le manuel,
*Callbacks from C to OCaml*) : ici elle sauterait les frames du code machine, leurs liens jamais écrits et leur bloc de
racines laissé dans la liste. Donc la fonction du JIT rattrape chaque exception, et la colle C dit au code machine
qu'il a échoué : le code machine prend alors son chemin d'erreur, chaque frame écrivant son lien pour la trace en
revenant, et le moteur relève l'exception, depuis la frame où elle a été levée. Le message, la ligne et la trace sont
ceux de l'interpréteur (`tests/jit/natives-errors.ce` et `natives-deep.ce`, dans les trois modes).

**Les pas et la profondeur.** Avant l'appel, le fuel de l'interpréteur (le compte de pas qui reste avant le prochain
checkpoint) est mis à ce qu'il serait après les pas que l'exécution a faits, pour que la native compte ses propres
pas, et ceux de ce qu'elle rappelle, comme l'interpréteur le fait : une limite de pas tombe au même pas, au même site
(31 limites sur une boucle de `text.Repeat`, dans les trois modes) ; l'exécution continue après depuis ce qui reste. Le
lien de chaque frame est écrit avant l'appel, pour que les frames de l'interpréteur rappelées au-dessus comptent les
frames du code machine, comme la limite de profondeur le doit, et qu'une trace prise là les contienne. Au-delà de 64
natives appelées depuis le code machine à la fois, ce qu'elles rappellent tourne dans l'interpréteur : chaque niveau
garde les frames du code machine et de la colle sur la pile du système, 8 MB sur Linux et 1 MB sur Windows, là où les
frames de l'interpréteur sont celles d'OCaml, sur une pile qui grandit (`natives-deep.ce` descend de 40 000 niveaux à
travers `value.Len`).

**Jamais deux fois.** L'effet d'une native se voit, et l'interpréteur ne doit jamais la refaire : rien après une native
dans son instruction ne peut revenir à l'interpréteur, et un appel d'une fonction d'une unité qui appelle des natives
compte comme une. Une unité qui appelle des natives ne recommence donc jamais : là où ses piles sont courtes elle les
agrandit, et là où le young heap manque de place elle collecte, les deux par le même appel d'OCaml, ses valeurs
tenues.

**Ce que ça coûte.** Le chemin vers OCaml et retour est le prix : `caml_callback`, son changement de pile et son
handler (le gestionnaire d'exception qu'il installe), et le travail du moteur autour de la native. Il coûte environ
100 ns de plus que l'appel propre de l'interpréteur à la même native, mesuré sur cette machine : une boucle de 20
opérations de floats prend 27 ns par tour en code machine et 137 dans l'interpréteur, et 200 et 210 avec un appel de
`dict.Has` à chaque tour. Donc une unité n'est du code machine que si elle fait au moins 24 opérations pour chacun de
ses appels de natives ; sinon l'interpréteur la garde, et `CESIA_JIT_SHOW=1` dit combien il en a comptées. Une boucle
faite seulement de tels appels reste où elle était.

Mesuré de nouveau le 2026-11-27 avec les compteurs de cycles de l'espace utilisateur du processeur : un tour d'une
boucle de `k` multiplications et additions de floats et d'un appel de `value.Equal`, que le code machine fait à travers
OCaml, prend 96 + 18,5 `k` cycles dans l'interpréteur et 206 + 8,5 `k` en code machine, le meilleur de 3 runs pour
chaque `k` de 0, 4, 8, 16, 24, 32 et 48. Les deux se rejoignent à `k` = 11, que l'unité compte comme 25 opérations : 24
reste la règle. [json.Text] et [list.Concat] restent des appels à travers OCaml : les deux font une nouvelle valeur, que
le code machine ne sait pas faire seul, et leur propre travail, 1 800 et 1 400 instructions pour une map d'un champ et
des listes de 1 et 2, est ce que dépense une boucle qui les appelle, l'appel de l'interpréteur autour 170.

Mesuré le 2026-11-26, profil `release`, 21 exécutions de chacun en alternance avec le binaire de main, le processus
entier, pendant que d'autres travaux tournaient sur la machine (charge 6,3 à 9,4) ; la médiane, puis l'exécution la plus
rapide et la plus lente, en ms :

| Programme | Avant | Maintenant | Interpréteur seul |
|---|---:|---:|---:|
| 10^7 appels de `text.ByteLength`, 2 opérations par appel | 513,6 (354,7–642,8) | 526,8 (373,2–630,1) | 464,8 |
| 10^7 appels de `dict.Has` | 792,8 (554,5–1 122,5) | 792,3 (543,8–1 180,4) | 769,8 |
| 10^7 appels de `sys.Now` | 504,6 (403,5–648,9) | 498,5 (400,7–593,8) | 488,3 |
| 10^7 fois `text.ByteLength(text.Slice(2, 4, s))` | 2 167,8 (1 498,0–3 112,4) | 2 270,0 (1 528,8–3 082,2) | 2 111,8 |
| 10^6 tours de 20 opérations de floats et un `dict.Has` | 218,0 (157,9–329,8) | 220,6 (158,6–347,0) | 210,1 |
| 10^6 tours de 60 opérations de floats et un `dict.Has` | 490,9 (358,4–589,0) | 243,0 (173,6–332,9) | 490,0 |

Les cinq premiers restent dans l'interpréteur, avant comme maintenant : ce qui les sépare est dans le bruit de la
machine. Le dernier est maintenant du code machine, deux fois plus rapide. Node et LuaJIT font les appels de leurs
fonctions intégrées dans leur code machine, et Go compile sa bibliothèque avec le programme : chez aucun d'eux un tel
appel ne passe d'un runtime (le système qui exécute le programme) à un autre, comme celui de Cesia passe du code
machine que fait MIR à OCaml.

**Centauri.** Son chemin de requête, la route publique, une chose par son id et une page, n'a pas encore de code
machine : une requête publique prend 20,5 µs, comme avec le binaire de main, une chose par son id 35,5 contre 36,0,
une page 135,2 contre 135,7 (médianes de 21 exécutions de 2 000 requêtes chacune, sans le réseau, charge 6,5 à 8,6), et
sous charge un serveur répond à 12 715 requêtes de `/hello` par seconde, contre 12 285, sur 0,95 cœur, à côté de 27 516
pour `std/http` seul et de 92 869 pour le `net/http` de Go sur 3,18 cœurs (21 mesures de 2 s chacune, 256 connexions
gardées, charge 4,1 à 8,7). Les natives étaient la première chose qui gardait ses versions hot dehors ;
maintenant chacune s'arrête à la chose suivante que le JIT ne fait pas (`CESIA_JIT_SHOW=1`, sur `bench/micro.ce` de
Centauri) :

| Ce qui la garde dehors | Versions et boucles |
|---|---:|
| une closure : le handler d'une route, comme `r -> {Text: "Hello"}` | 18 |
| une lecture de champ, ou un calcul sur une valeur sans type, dans une version entière : pas de frame sur laquelle parier | 7 |
| un texte fait de morceaux, `"$x"` | 6 |
| une instruction que le JIT ne fait pas, comme une écriture dans un champ | 5 |
| un `match` | 4 |
| une fonction littérale | 4 |
| trop peu d'opérations pour ses appels de natives | 4 |
| un `if` qui donne une valeur, ou une autre forme d'expression qu'il ne fait pas | 3 |
| une native d'un package, celles de Cepheus | 3 |
| une cellule d'une liste qui n'est pas une variable de sa frame, comme `parts[2]` d'une liste reçue | 2 |
| un `in` | 2 |
| une comprehension (une liste faite par `[f(x) for x in xs]`) | 2 |
| le plus grand ou le plus petit de deux valeurs qui ne sont pas des nombres | 2 |
| une native qui attend, de `std/fiber` | 1 |
| un `?` | 1 |
| une map vide, `{}` | 1 |
| un appel d'une fonction tenue dans un champ | 1 |
| une variable qu'une closure partage | 1 |

Avant, le premier refus de 32 d'entre elles était une native. La partie suivante dit ce qui les compile maintenant :
[Les versions entières sans pari](#les-versions-entières-sans-pari).

### Les versions entières sans pari

Une boucle reçoit son code machine au milieu d'une exécution : la frame tient alors les valeurs que lisent ses paris, et
un pari qui échoue revient à l'interpréteur avant l'instruction où il est. Une version entière reçoit son code machine
au début d'un appel, sans frame à regarder, et l'interpréteur ne reprend aucune fonction en son milieu : jusqu'au
2026-11-26, une lecture de champ, un test ou un calcul de valeurs sans type, ou un texte fait de morceaux gardaient
dehors toute la version. De telles versions sont l'essentiel du code d'un serveur : les handlers de ses routes et ce
qu'ils appellent. Maintenant chacune de ces opérations a un fast path (un chemin rapide) en code machine, qui ne demande
aucun pari, et un slow path (un chemin lent), qui est l'opération même de l'interpréteur, appelée à travers OCaml comme
une native ([Le code machine qui appelle OCaml](#le-code-machine-qui-appelle-ocaml)) : les mêmes roots pour le
collector, la même erreur au même site, les mêmes pas.

**Les champs.** Une lecture de champ passe par un inline cache (un cache posé dans le code, au site même de la lecture ;
Deutsch et Schiffman, POPL 1984 ; Hölzle, Chambers et Ungar, ECOOP 1991) : une constante de l'unité tient les clés de la
map, ou la shape (la forme) de la struct, dans laquelle le champ a été lu la dernière fois, et la place du champ là. Le
code machine compare le premier mot de la valeur à celui du cache, vérifie que ses valeurs sont dans un store de
valeurs qui a cette place, et la lit : dix lectures de mémoire et quatre tests. Tout le reste, une map d'autres clés,
une struct d'une autre shape, une map de floats, une map profonde, une autre sorte de valeur, appelle la lecture de
l'interpréteur (`Compile.field_slow`), dont la valeur ou l'erreur est celle de l'interpréteur, et qui remplit le cache
avec ce qu'elle a trouvé. La place d'un champ ne dépend que des clés ou de la shape, donc le cache s'écrit en un mot,
une nouvelle constante qui tient les deux : le code machine ne lit jamais les clés de l'une et la place de l'autre. Sa
confidentialité dépend du package qui le lit, donc les sites d'un même nom ne partagent un cache que dans un package.
`dict.Get`, `dict.Has` et `dict.GetOr` d'une clé écrite dans le code passent par le même cache, qui tient aussi que des
clés faites entières, celles d'un littéral, n'ont pas la clé : toute map qui les tient les a toutes.

**Les valeurs sans type.** Un test de deux valeurs est fait en code machine quand il peut le dire : deux mots
(`missing`, `true`, `false`) sont égaux quand ils sont le même mot, deux textes quand les blocs de leurs strings ont les
mêmes mots (OCaml remplit le bloc d'une string de la même façon pour chaque longueur, comme le lit `caml_string_equal`),
deux Ints ou deux Floats par leurs nombres, comme `eq_b` et les autres de l'interpréteur ; tout le reste, comme une
liste face à une valeur, est le test de l'interpréteur, à travers OCaml. Le calcul de deux Ints ou de deux Floats est
fait en code machine, les Ints vérifiés pour l'overflow (le dépassement de 63 bits) comme l'interpréteur les vérifie ;
tout le reste est celui d'`Arith`. `text.ByteLength` d'un texte lit la longueur de sa string dans son bloc.

**À travers OCaml.** Un texte fait de morceaux, `"$a and $(f(b))"`, est joint par une native propre au JIT, qui fait un
texte de chaque trou avec la mémoire et les pas que cela coûte, comme celui de l'interpréteur ; avant un trou dont
l'évaluation peut échouer ou se voir, les trous d'avant sont d'abord faits textes, pour que ce qui échoue échoue dans
l'ordre de l'interpréteur. Un littéral de liste, le plus grand ou le plus petit de deux valeurs, `math.Div` et
`math.Mod` de valeurs, et une native qui reçoit des arguments nommés, dans l'ordre de ses paramètres comme
l'interpréteur les évalue, passent aussi par OCaml. Un appel que le code machine ne sait pas faire, d'une fonction dont
la version ne se compile pas ou d'une valeur qu'aucun de ses paris ne prend, est l'appel de cette valeur par
l'interpréteur (`Compile.call_back`), au-dessus de la frame de l'appel, dont le site le nomme dans une trace.

**Les closures.** L'appel d'une closure par l'interpréteur écrit ses valeurs capturées dans leurs slots avant que la
frame commence (`Compile.finish`) ; la frame la plus externe du code machine d'une closure les y lit comme elle lit ses
paramètres. Une variable capturée avant d'avoir une valeur tient `Undef` : un tel appel est celui de l'interpréteur,
dont la lecture est l'erreur. Une closure appelée depuis le code machine passe encore par OCaml : ses valeurs capturées
sont dans la valeur de la fonction, qu'une frame imbriquée ne lit pas encore.

**La pile de la machine.** Un appel d'une fonction d'une unité à une autre est une frame sur la pile de la machine, comme
un appel en C, là où les frames de l'interpréteur sont celles d'OCaml, sur une pile qui grandit. Une récursion assez
profonde passait la fin de la pile et le processus mourait d'un segmentation fault (un accès hors de la mémoire du
processus, que le système tue), sur main aussi pour une récursion de nombres : `--limit depth=1e9`, ou 60 000 appels
sous `ulimit -s 1024`. La glue C (le petit code C entre OCaml et MIR) trouve maintenant l'adresse la plus basse de la
pile du thread, une fois par thread (`pthread_getattr_np` sous Linux, `pthread_get_stackaddr_np` sous macOS,
`GetCurrentThreadStackLimits` sous Windows). Une exécution ne commence qu'avec 512 Ko de pile restants, sinon
l'interpréteur fait l'appel, et ses frames imbriquées prennent la pile jusqu'à 256 Ko au-dessus de la fin, laissés aux
natives qu'elles appellent. Les appels la regardent toutes les 16 frames : quand la base de l'appelé passe de 32 slots
celle du dernier regard, le `bstart` de MIR lit le pointeur de pile, comparé au plancher ; entre deux regards, le test de
la base que chaque appel faisait déjà est tout ce que cela coûte, et une récursion ne regarde à nouveau que là où elle va
plus profond qu'elle n'est allée. Il le lit sans appel de C, car un appel n'importe où dans une fonction envoie en mémoire
les valeurs qui vivent à travers lui dans chacune de ses boucles : avec un tel appel, `bench/dyn.ce` prenait 100 ms au
lieu de 65 et `fib.ce` 79 au lieu de 63. Une frame inlinée, qui ne prend rien de la pile de la machine, ne teste que les
limites, comme avant. Passé le plancher, une unité de nombres s'arrête, car rien de ce qu'elle a
fait ne se voit encore, et l'interpréteur fait l'appel depuis son début ; un appel qui peut faire un bail en fait un, et
l'interpréteur fait son instruction ; une unité qui appelle OCaml, qui ne recommence jamais, fait l'appel à travers
OCaml, la frame de l'appelé faite comme la fait l'appel de l'interpréteur. Tant que ces frames durent, le code machine
qui commencerait plus profond est laissé à l'interpréteur. `tests/jit/whole-deep.ce` fait une récursion de 60 000
appels sous une pile de 1 Mo, dans les trois modes sur chaque chemin, avec les valeurs, l'erreur, la trace et la limite
de profondeur de l'interpréteur.

**Les fibers.** À un checkpoint les autres fibers prennent leur tour, et l'une d'elles peut donner une autre valeur à une
variable d'un module, que la boucle de l'interpréteur relit ensuite ; une frame de code machine continuerait avec la
valeur qu'elle avait lue. Donc un appelé qui boucle sur une variable d'un module que le fichier change n'est pas appelé
depuis le code machine, imbriqué ou à travers OCaml, mais par l'interpréteur, dont la boucle laisse entrer les autres
fibers à ses checkpoints ; et une version entière qui boucle en lisant une variable d'un module reste à l'interpréteur,
ses boucles faites code machine comme loop regions, qui prennent la nouvelle valeur là où elles reviennent
(`tests/jit/fibers-moved.ce` et `module-vars.ce`, sous `CESIA_JIT=always`).

**Ce que cela change pour Centauri.** Son chemin de requête se compile maintenant : des versions qu'une exécution de
`bench/micro.ce` rend hot (`CESIA_JIT_SHOW=1`), les closures, les lectures de champ et les calculs de valeurs dans une version entière, les textes faits de morceaux
et le plus grand ou le plus petit de deux valeurs, 33 refus, ont disparu ; 28 versions se compilent maintenant entières,
contre 7 avant, et le JIT les garde alors dans l'interpréteur par sa mesure de ce qu'elles coûtent, 23 d'entre elles pour
leurs appels à travers OCaml (moins de 24 opérations par appel : leur travail est dans les natives qu'elles appellent,
`fiber.Admit`, `list.Concat`, `json.Text`) et 5 parce qu'elles n'ont ni boucle ni appel : l'entrée dans le code machine
et la sortie y coûteraient plus que ce qu'elles gagnent. Chacune des autres s'arrête maintenant à la chose suivante que
le JIT ne fait pas :

| Ce qui la garde dehors | Avant | Maintenant |
|---|---:|---:|
| une closure : le handler d'une route, comme `r -> {Text: "Hello"}` | 18 | 0 |
| une lecture de champ, ou un calcul sur une valeur sans type, dans une version entière | 7 | 0 |
| un texte fait de morceaux, `"$x"` | 6 | 0 |
| le plus grand ou le plus petit de deux valeurs qui ne sont pas des nombres | 2 | 0 |
| compilée entière, ses appels à travers OCaml trop nombreux pour ce qu'elle calcule | 4 | 23 |
| compilée entière, sans boucle ni appel | 3 | 5 |
| une instruction que le JIT ne fait pas : `for x in xs` sur une liste, une écriture dans un champ | 5 | 6 |
| une fonction littérale | 4 | 7 |
| un appel d'une fonction tenue dans un champ, comme `env.Who(req, env)`, qui peut être une méthode | 1 | 4 |
| un `match` | 4 | 4 |
| une native d'un package, celles de Cepheus | 3 | 4 |
| une cellule d'une liste qui n'est pas une variable de sa frame, comme `routes[k]` d'une liste reçue | 2 | 3 |
| une comprehension (une liste faite par `[f(x) for x in xs]`) | 2 | 3 |
| un `in` | 2 | 2 |
| une autre forme : un `if` qui donne une valeur, un appel d'une fonction avec des arguments nommés, une map dans une variable d'un module, une fonction inlinée dont les résultats sont de deux sortes | 3 | 4 |
| une native qui attend, de `std/fiber` | 1 | 1 |
| un `?` | 1 | 1 |
| une map vide, `{}` | 1 | 1 |
| une variable qu'une closure partage | 1 | 1 |
| un appel d'une fonction qui boucle sur une variable d'un module que le fichier change : l'interpréteur le fait, pour que les autres fibers entrent à ses checkpoints | 0 | 1 |

Sous `CESIA_JIT=always`, qui fait chaque unité dès qu'elle devient hot, pour les tests, 37 versions du chemin sont du
code machine contre 27 : `door`, `SessionKey`, `Json`, `Cookie`, les closures des handlers et celles des shapes parmi
elles. Dans le mode par défaut, aucune : une version qui se compile entière et appelle OCaml aussi souvent que celles-ci
va aussi vite dans l'interpréteur, qui appelle une native pour moins cher
([Le code machine qui appelle OCaml](#le-code-machine-qui-appelle-ocaml)).

Donc une requête de Centauri prend le temps qu'elle prenait, mesuré le 2026-11-27, profil `release`, contre le binaire
de main, en alternance, pendant que d'autres travaux tournaient sur la machine : une requête publique 19,0 µs
[17,6, 26,5] contre 18,6 [17,1, 21,0], une chose par son id 32,1 [30,0, 34,8] contre 31,1 [29,8, 38,9], une page 119,1
[113,2, 186,9] contre 117,3 [112,7, 143,6] (médianes de 21 exécutions de 2 000 requêtes chacune, sans le réseau, [la plus
rapide, la plus lente], charge 2,6 à 2,9) ; appariées par exécution, 1,02, 1,04 et 1,01 fois le temps d'avant, et 1,02,
1,00 et 1,00 dans une autre série de 21, le bruit d'un chemin que l'interpréteur fait tourner dans les deux. Son temps est dans les natives qu'elle appelle, dans ses allocations et dans
le collector : un échantillonnage de `/hello` (un timer de 500 µs de CPU, l'instruction où chaque tick est tombé) donne
53 % aux closures de l'interpréteur, 33 % aux natives et à la bibliothèque, 12 % au collector et à l'allocation. Là où
les mêmes appels de natives sont dans une boucle, les clés et les longueurs en cache font la différence (21 exécutions,
en alternance, charge 3,1 à 3,9) :

| Programme | Avant | Maintenant |
|---|---:|---:|
| 10^7 appels de `dict.Has` d'une clé écrite dans le code | 535,4 (489,6–846,4) | 51,3 (49,1–138,7) |
| 10^7 appels de `text.ByteLength`, 2 opérations par appel | 347,2 (317,6–431,4) | 55,9 (50,5–96,5) |
| 10^6 tours de 20 opérations de floats et un `dict.Has` | 156,3 (146,6–195,0) | 38,3 (36,7–233,1) |
| 10^6 tours de 60 opérations de floats et un `dict.Has` | 168,7 (161,0–322,9) | 73,6 (68,9–120,8) |
| 10^7 appels de `sys.Now` | 402,8 (374,5–438,4) | 388,5 (370,2–446,4) |
| 10^7 fois `text.ByteLength(text.Slice(2, 4, s))` | 1 507,4 (1 397,3–2 856,3) | 1 486,6 (1 352,2–1 614,9) |

```cesia allow=read,write
use std/plot

loops = ["dict.Has", "ByteLength", "20 ops + Has", "60 ops + Has", "sys.Now"]
times = plot.Bars(loops, [[535.4, 347.2, 156.3, 168.7, 402.8], [51.3, 55.9, 38.3, 73.6, 388.5]], label = ["before", "now"],
  color = ["#999999", "#3a5ad9"])
cached = plot.Of([times], title = "Loops that call natives: median of 21 runs", x = "loop", y = "milliseconds",
  size = [640, 360])
plot.Save(cached, "internals-cached.svg") -->
```

Les quatre premiers sont maintenant du code machine sans appel d'OCaml dans leur boucle : les clés de la map vérifiées
contre le cache, la longueur lue dans la string. `sys.Now` et `text.Slice` passent encore dans OCaml à chaque appel, et
restent où ils étaient.

### Le contrat

Le même programme donne la même sortie, les mêmes erreurs aux mêmes lignes et les mêmes limites, dans l'interpréteur et
en code machine. Le code machine compte les pas comme l'interpréteur, vérifie les bornes et l'overflow comme lui, et
part vers l'interpréteur à chaque checkpoint complet, où les autres fibers ont leur tour. Il n'exécute le garbage
collector qu'à travers un appel d'OCaml, ses valeurs tenues comme local roots d'OCaml : chaque tour d'une boucle compilée
réserve d'abord la mémoire dont il aura besoin, et part s'il n'y en a pas assez, ou, dans une unité qui appelle des
natives, fait la place là où il est. Les tests exécutent toute la suite dans les deux niveaux, et
une différence est un bug du JIT.

### Ce qui reste dans l'interpréteur

- un appel d'une native qui attend, demande une permission ou vient d'un package, et une unité dont les appels de
  natives viennent trop souvent pour ce qu'elle calcule, moins de 24 opérations par appel
  ([Le code machine qui appelle OCaml](#le-code-machine-qui-appelle-ocaml)) : l'interpréteur appelle une native pour
  moins cher ;
- `for x in xs` sur les éléments d'une liste, et un appel à travers une valeur qui a atteint cinq fonctions ou plus, ou
  une closure appelée depuis le code machine : de tels appels passent par OCaml
  ([Les versions entières sans pari](#les-versions-entières-sans-pari)) ;
- dans une boucle, une instruction à l'intérieur d'un if qu'il ne sait pas faire, comme un `return` d'une struct ou un
  `io.Print` : cette instruction seule, chaque fois qu'elle tourne, et la boucle revient au code machine à son tour
  suivant ; la boucle entière, quand de telles instructions tournent tous les quelques pas ;
- les arrays de plus de 15 floats faits dans une boucle : les opérations de l'interpréteur sur eux, qui travaillent sur
  beaucoup de cellules à la fois, coûtent déjà peu par cellule ;
- une map lue ou écrite avec une clé calculée pendant que le programme tourne, comme `m["key$k"]`, et le texte construit
  pour elle. Le hash, le probe de la table, sa croissance et le nouveau texte seraient chacun un appel d'OCaml, qui
  coûte environ 100 ns de plus que celui de l'interpréteur
  ([Le code machine qui appelle OCaml](#le-code-machine-qui-appelle-ocaml)) ; ce que le code natif pourrait épargner,
  c'est la part propre de l'interpréteur dans `bench/maps.ce`, un dixième de son temps dans son profil (la mesure de
  l'endroit où passe le temps), et ces appels la reprendraient toute ;
- une boucle du haut d'un fichier qui affecte une variable du module qu'une fonction qu'elle appelle, sans l'inliner
  (sans copier son corps sur place), lit : cette fonction lirait la variable dans son module pendant que le code machine
  la tient dans un registre ;
- dans une version entière, une fonction littérale, un `match`, une comprehension, un `in`, un `?`, une écriture dans un
  champ, et un appel d'une méthode ou d'une fonction tenue dans un champ : quand elle devient hot, il n'y a pas de frame
  sur laquelle parier, et un pari qui échoue n'aurait pas d'autre retour que son appel entier ; les champs, les tests et
  les calculs de valeurs, les textes faits de morceaux et les autres appels se compilent sans pari
  ([Les versions entières sans pari](#les-versions-entières-sans-pari)) ;
- une version entière avec une boucle dont les appels font des valeurs, ou qui écrit dans un array : une frame imbriquée
  à court de place ne pourrait pas revenir à l'interpréteur, qui ne reprend aucune fonction en son milieu ; ses boucles
  ont leur propre code machine ;
- sous un debugger (un programme qui exécute le vôtre et peut l'arrêter, pour montrer ses variables), les fonctions qui
  tiennent un breakpoint (une ligne où le programme doit s'arrêter) et le code que vous parcourez pas à pas ;
- tout sur arm64, comme les puces d'Apple, pour l'instant : les programmes y tournent dans l'interpréteur, avec les mêmes
  résultats.

### Ce qu'il gagne

Mesuré le 2026-11-09, profil `release`, sur la machine de [Vitesse](speed.md#à-côté-des-géants) pendant que
d'autres travaux y tournaient : chaque programme de `bench/` 11 fois avec le JIT et 11 fois avec `CESIA_JIT=off`, en
alternance avec les géants, du début du processus à sa fin (`real/particles` contre le binaire de la branche main, en
alternance). La médiane (la valeur du milieu des temps triés), puis son intervalle à 95 % (celui qui contient la vraie
médiane avec une probabilité de 95 %) :

| Programme | Ce qu'il fait | Avec le JIT | Interpréteur seul |
|---|---|---:|---:|
| `fib` | `fib(35)`, des appels récursifs sur des entiers | 58 ms (57–59) | 441 ms (438–489) |
| `mandel` | une boucle de floats | 61 ms (61–62) | 456 ms (453–467) |
| `matmul` | des matrices de floats, lues par index | 44 ms (43–45) | 977 ms (963–1 017) |
| `structs` | 1 000 maps de 4 floats, refaites 5 000 fois | 46 ms (44–48) | 587 ms (579–594) |
| `real/particles` | 2 000 structs, la gravité et des murs | 53 ms (49–59) | |
| `dyn` | des appels à travers une liste de fonctions | 55 ms (55–57) | 761 ms (692–802) |
| `maps` | 500 000 clés de texte écrites puis lues | 257 ms (254–263) | 256 ms (251–278) |

`fib` prenait 74 ms la veille, jusqu'à ce que les feuilles de sa récursion soient testées à leur appel et que son unité
demande à MIR moitié moins de temps de compilation. `dyn` appelle chaque fonction à travers une valeur ; le JIT en fait
du code machine, avec son inline cache de fonctions, ses `math.Mod(i, 2)` et `math.Mod(i, 4)` changés en masques de bits,
et son `total` gardé en float dans un registre : avant cela, le 2026-11-08, il prenait 714 ms avec le JIT, puis 182
avant que sa boucle ne soit plus entrée que par sa tête, et 114 avant que `total` reste dans un registre. `structs`
prenait 219, puis 186 avant que ses maps soient gardées en doubles, et `real/particles` 175, puis 136. La boucle de
`maps` construit un texte à chaque tour et reste dans l'interpréteur : son gain est celui de la hash table.

[Vitesse](speed.md#à-côté-des-géants) met ces programmes à côté de Python, Node, Java, Go, OCaml, Lua et LuaJIT.

## Les fibers et le scheduler

Une [fiber](fibers.md) est une fonction qui tourne à côté des autres, dans le même programme, avec sa propre stack : ce
que d'autres langages appellent un *green thread* (un thread mené par le langage plutôt que par le système) ou une
*coroutine*. Toutes les fibers tournent sur un seul thread du système (un fil d'exécution que le système d'exploitation
fait tourner), une à la fois. Elles sont *concurrentes*, ce que l'anglais appelle concurrency : plusieurs en cours, qui
se relaient ; elles ne sont pas *parallèles*, le parallelism : plusieurs au même instant, sur plusieurs cœurs.

### Comment une fiber s'arrête et repart

Les fibers de Cesia sont les *effect handlers* d'OCaml 5, dans `src/lib/fiber.ml`. Un *effect* est comme une exception
qui peut revenir : une fiber qui doit attendre lance l'effect `Suspend`, et le handler qui entoure la fiber, le code qui
attrape l'effect, reçoit le reste du travail de la fiber, sa *continuation*, une valeur qui peut être reprise une fois.
Le handler la range dans la chose que la fiber attend, un channel, un timer (une minuterie), une socket (le bout d'une
connexion réseau), et rend la main au scheduler. Quand la chose est prête, la continuation va dans la queue (la file
d'attente) des fibers prêtes à tourner, et elle est reprise à son tour. Une continuation tient la stack OCaml de la
fiber, qui commence petite et grandit au besoin : une nouvelle fiber prend environ 270 mots, 2,1 KB, comme le mesure
`tools/fiber-size.sh`, avec ses trois stacks de 8 slots ; environ 1 KB de cela est la stack OCaml, qu'OCaml commence à
64 mots et double au premier appel de la fiber. Un seul handler, fait une fois, sert toutes les fibers : l'effect porte
la fiber qui le lance, et le réveil d'une fiber mise en attente est gardé dans le contexte de la fiber, où
[fiber.Cancel] le trouve. Le programme principal n'est pas une fiber : il garde sa propre stack, et quand il attend, il
fait tourner lui-même le scheduler jusqu'à ce qu'on le réveille.

Le *scheduler*, la partie qui choisit la fiber qui tourne, garde une seule queue, premier entré, premier sorti, des
fibers prêtes à tourner. Une fiber tourne jusqu'à l'un de ces moments :

- elle attend : [sys.Sleep], une lecture ou une écriture sur le réseau qui bloquerait, [fiber.Wait], [fiber.Receive],
  [fiber.Select], un [fiber.Send] sur un channel plein, une base de données occupée ;
- elle atteint un checkpoint complet, tous les 1 000 000 pas, pendant qu'une autre fiber est prête : elle va alors au
  bout de la queue ;
- elle se termine, ou fait une panic (l'arrêt sur un bug).

Un long calcul ne peut donc pas retenir les autres plus d'un million de pas. C'est proche de ce que fait Erlang en
comptant des *reductions* (des unités de travail), et Erlang appelle cela *preemptive* (préemptif) : personne n'écrit de
yield, l'instruction qui cède la main. Ce n'est pas la préemption d'un thread du système, qu'un timer peut interrompre
n'importe où : une fiber n'est changée qu'à une attente ou à un checkpoint. Trois conséquences :

- une native tourne jusqu'à sa fin : [list.Sort] d'un million d'éléments, ou [json.Parse] d'un gros fichier, tourne en
  entier avant qu'une autre fiber ait son tour ;
- dans du code machine qui s'appelle lui-même, une récursion compilée par le JIT, un changement de fiber attend que
  l'appel compilé le plus extérieur revienne ou que sa boucle atteigne son pas suivant. Les résultats sont ceux d'un
  lancement où le changement serait venu là : ils ne peuvent différer que pour des fibers qui lisent une variable d'un
  module que le code du haut du fichier change, et l'ordre dans lequel les fibers affichent peut différer ;
- quand le code du haut du fichier donne un autre nombre à une variable d'un module, à un changement de fiber au milieu
  d'un code machine qui la lit, un code qui la lit dans un slot lit le nouveau à son lancement suivant, comme le fait
  l'interpréteur, quand il est de la même sorte. Un nombre que le code a pris pour une constante, ou un de l'autre sorte,
  il ne peut pas le lire : une boucle laisse le reste de ses tours à l'interpréteur à son pas suivant, qui lit le nouveau
  nombre ; le code machine fait pour une fonction entière va jusqu'à la fin de l'appel avec les nombres qu'il avait au
  départ, comme si le changement était venu là.

Puisqu'une fiber n'est changée qu'à ces moments-là, le code entre deux d'entre eux ne voit aucune autre fiber : il n'y a
pas de *data races*, deux threads qui changent la même mémoire en même temps, et aucun lock (ce qui réserve une donnée à
un seul à la fois et fait attendre les autres) à prendre. Les valeurs ne sont de toute façon pas partagées : une valeur
envoyée sur un channel agit comme une copie.

Les pas de `--limit steps` appartiennent à tout le programme, et chaque fiber compte les siens entre deux checkpoints.
Sous une telle limite, les pas qu'une fiber qui attend a faits depuis son dernier checkpoint sont maintenant retirés de
ce qui reste tant qu'elle attend, et une fiber qui repart, ou qui commence, ne prend pas plus de *fuel* (le carburant de
pas qu'elle a jusqu'à son prochain checkpoint) que les pas que les autres ont laissés : la limite est donc atteinte au
pas qui la dépasse, dans n'importe quelle fiber, comme dans le programme principal seul. Sans limite, rien de cela ne
tourne. Avant, une fiber commençait avec un quantum entier de 10 000 pas, quoi qu'il reste, et un programme
principal qui attendait gardait ses derniers pas non comptés pendant que les fibers tournaient : la limite était
atteinte plus tard, à un endroit qui dépendait d'où tombaient les checkpoints, que le code machine, dont le budget est
exact, plaçait ailleurs que l'interpréteur. Une boucle qui lançait des fibers de 500 pas sous `--limit steps=20000`
s'arrêtait au lancement de l'une d'elles, après sa fin ; elle s'arrête à l'intérieur, au pas qui passe 20 000
(`tests/limits/fiber-short.ce`), dans l'interpréteur comme en code machine.

### Attendre le système

Une socket de Cesia est *non-blocking* (non bloquante) : une lecture qui n'a rien rend la main tout de suite, et la fiber
se met en attente. Quand aucune fiber n'est prête, le scheduler demande au système quelles sockets sont prêtes, et réveille
leurs fibers. Sur Linux, il utilise *epoll*, qui surveille n'importe quel nombre de sockets en ne coûtant que pour celles
qui sont prêtes ; sur macOS et Windows, *select*, qui en surveille jusqu'à 1 000. Tant que des fibers sont prêtes, il
regarde quand même le système tous les 256 tours, donc un programme occupé continue d'entendre le réseau. Les timers,
pour [sys.Sleep] et les timeouts (les délais au-delà desquels on abandonne), sont gardés dans un arbre trié par leur
échéance.

Quand chaque fiber attend, que rien n'est prêt et que rien ne peut l'être, puisqu'aucune socket, aucun timer ni aucun
signal n'est attendu, le programme attendrait pour toujours : c'est un *deadlock* (des tâches qui s'attendent l'une l'autre, sans fin). Cesia l'arrête avec
la ligne de l'attente :

```cesia fails
use std/fiber
ch = fiber.Channel()
fiber.Receive(ch)
```

### L'annulation et les panics

[fiber.Cancel] marque une fiber. Si la fiber attend, elle est réveillée tout de suite ; sinon, elle s'arrête à sa
prochaine attente ou à son prochain checkpoint complet. Dans les deux cas, la fiber remonte ses appels comme lors d'une
panic, sans rien afficher, et [fiber.Wait] donne un `Err` de sorte `"cancelled"` avec le fichier et la ligne où elle en
était. Une panic dans une fiber ne termine que cette fiber, et sa tâche donne un `Err` avec le message. Une fiber qui
prend plus de mémoire que la limite, ou qui imbrique une valeur trop profondément, s'arrête seule elle aussi : la requête
d'un serveur qui prend trop échoue seule, et libère ce qu'elle a pris.

## Channels

Un channel, [fiber.Channel], est une queue de valeurs entre fibers. Il vient des *communicating sequential processes*,
CSP, le modèle de C. A. R. Hoare en 1978, où des processus ne partagent aucune mémoire et ne font qu'échanger des
messages, et de Go, dont les channels le suivent. Ceux de Cesia sont proches de ceux de Go, avec ces règles exactes :

- **Sans borne par défaut.** [fiber.Send] n'attend jamais sur un channel créé sans taille : il peut tenir n'importe quel
  nombre de valeurs, autant que la mémoire le permet.
- **Borné avec une taille.** Avec `size = n`, le channel tient au plus `n` valeurs, et un envoi sur un channel plein met
  sa fiber en attente jusqu'à ce qu'un receveur prenne une valeur : c'est la [backpressure](glossary.md#backpressure),
  un destinataire lent qui ralentit son expéditeur.
- **Une taille de 0 est un rendez-vous.** Chaque envoi attend un receveur, donc les deux fibers se rencontrent : le
  channel synchrone du CSP de Hoare, et l'unbuffered channel (le channel sans buffer) de Go.
- **Premier arrivé, premier servi.** Le plus ancien receveur en attente sur un channel reçoit la valeur suivante, et le
  plus ancien expéditeur en attente sur un channel plein passe en premier.
- **Fermer.** Après [fiber.Close], les valeurs déjà dans le channel arrivent encore, puis [fiber.Receive] donne un `Err`
  de sorte `"closed"`. Un envoi sur un channel fermé, ou une seconde fermeture, est un bug, et fait une panic.
- **Select dans l'ordre.** [fiber.Select] prend dans le premier channel de sa liste qui a une valeur, dans l'ordre de la
  liste. Go choisit au hasard parmi ceux qui sont prêts ; l'ordre de Cesia permet à un programme de donner la priorité à
  un channel, comme un ordre d'arrêt avant le travail.

## Le serveur

[http.Serve] est écrit en Cesia, dans `src/std/http.ce`, sur [std/net]. Une fiber accepte les connexions, et chaque
connexion reçoit une fiber à elle, qui lit les requêtes, appelle le handler (la fonction du programme qui répond à une
requête) et écrit les réponses. Une connexion reste ouverte entre les requêtes : c'est le *keep-alive* de HTTP/1.1. Une
dernière fiber, le reaper (le faucheur), ferme chaque connexion qui dépasse son échéance. Un client lent ne met en
attente que sa propre fiber, donc les autres continuent.

### Sur chaque cœur

Un processus utilise un cœur. `cesia run --workers N` sert sur `N` processus, depuis `src/sys/workers.ml`, dans le
modèle *pre-fork* des serveurs comme nginx, où les processus qui servent sont lancés d'avance :

1. Le premier processus exécute le programme jusqu'à ce qu'il ouvre son listener, la socket qui prend les nouvelles
   connexions. Il devient alors le *supervisor* : il lance les workers (les processus qui servent), et ne sert rien
   lui-même.
2. Chaque worker est un `cesia run` du même programme, qui reçoit ce listener comme entrée standard, et y accepte ses
   connexions. Chacun a sa propre mémoire, ses fibers et ses valeurs ; ce qu'ils partagent, c'est le listener, les
   comptes de leurs connexions, un fichier d'un mot par worker que le supervisor crée dans son dossier privé, et, quand
   le programme partage une table, un anneau ou une métrique, un fichier de mémoire dans le même dossier que le premier
   worker qui en a besoin crée et que chacun projette en mémoire : le *plugin* `cesia_shared.cmxs`
   (`src/shared/shared.ml`), chargé à ce moment-là.
3. Sur Linux, chaque worker surveille le listener avec `EPOLLEXCLUSIVE`, donc une nouvelle connexion réveille un seul
   worker, et non tous, qui se la disputeraient : le problème du *thundering herd* (le troupeau qui se rue). Un worker
   réveillé prenait toutes les connexions qui attendaient, si bien qu'une rafale de connexions gardées allait au premier
   ou aux deux premiers réveillés (2 workers sur 4 tenaient les 256 connexions d'un test de charge). Désormais un worker
   ne prend une connexion que s'il n'en tient pas plus que les autres, à deux près : chacun écrit son nombre de sockets
   dans son mot des comptes, et celui qui est en avance cesse de surveiller le listener une demi-milliseconde, quatre
   fois au plus, pendant que le listener, *level-triggered* là (signalé prêt tant qu'une connexion attend), est signalé
   aux autres. Les 256 connexions se répartissent 65, 65, 64 et 62.
4. Les tables et les anneaux de std/fiber qu'un programme partage par un nom (`fiber.Table(most, shared = name)`,
   `fiber.Ring(size, shared = name)`) et les comptes de std/metrics vivent dans cette mémoire : une limite de débit
   compte les requêtes de tous les workers, sous un verrou qui porte le numéro de son processus et qu'un worker qui
   l'attend reprend quand ce processus est mort, comme nginx libère les verrous d'un worker mort ; une clé oubliée dans un worker l'est dans tous, par
   une colonne que chaque worker est seul à écrire ; un scrape de `/metrics` donne les sommes de tous les workers. Les
   mots de cette mémoire que tous écrivent, un verrou ou un compte, changent par les opérations *atomiques* du
   processeur (une lecture et une écriture que rien ne coupe : `cesia_shared_cas` et `cesia_shared_add` dans `stubs.c`).
   Chaque région commence une ligne du cache (64 octets), et la génération d'une table, que chacune de ses lectures
   vérifie, est sur une ligne que seuls un Forget ou un Empty écrivent : un verrou pris par un worker ne prend pas aux
   autres la ligne qu'ils lisent (le *false sharing*, un faux partage), et la vérification est une simple lecture, une
   nanoseconde. Les valeurs d'un anneau y vont en octets, une étiquette et la valeur, pas en textes JSON : une ligne du
   journal de Centauri prend 0,24 us, pas 2,4.
5. Un worker qui se termine est relancé ; celui qui se termine moins d'une seconde après son lancement attend d'abord,
   0,1 s, puis deux fois plus longtemps à chaque fois, jusqu'à 30 s, donc un worker qui ne peut pas démarrer ne tourne
   pas en boucle.
6. Au signal HUP, le supervisor lance un nouvel ensemble de workers à partir des fichiers tels qu'ils sont maintenant.
   Une fois que chacun d'eux accepte, les anciens reçoivent le signal TERM, et chacun finit les requêtes en cours. Le
   listener reste ouvert tout du long, donc aucune connexion n'est refusée : c'est un *zero-downtime reload* (un
   rechargement sans interruption de service). Les nouveaux workers qui n'acceptent pas dans les 30 secondes sont
   arrêtés, et les anciens restent.

Les workers écrivent leurs lignes sur une seule sortie standard. Une écriture d'au plus 4 096 octets qui finit une ligne
est *atomique* (faite d'un seul coup) sur un pipe (le tuyau qui relie deux processus), par la règle de POSIX appelée
`PIPE_BUF` : l'écriture d'aucun autre worker ne peut la couper, donc les lignes de [std/log] ne se mélangent jamais.

### Ce qu'il sert

Sur un cœur de la machine ci-dessus, une toute petite route répond à environ 64 000 requêtes par seconde avec
100 connexions gardées ouvertes, et la route JSON à 47 700, devant Node, sans perdre une requête, et une connexion
inactive prend 2,3 KB : ce sont les médianes de 6 runs de `tools/http-bench.sh`, que
[Vitesse](speed.md#un-serveur-sous-charge) donne en entier, à côté de Node et de Go, avec là où ils gagnent.
`tools/http-gate.sh` fait échouer un changement du serveur qui perd une requête, passe sous Node ou sous ses planchers,
dépasse 10 ms au 99e percentile (le temps sous lequel tombent 99 % des réponses), ou laisse `--workers 2` donner moins
d'une fois et demie ce que donne un seul processus.

Chaque requête exécute son handler dans une fiber à elle, qui commence avec de petites stacks et les fait grandir dans
ses premiers appels. Chaque croissance demandait à OCaml la taille de son heap, pour vérifier la limite de mémoire, et
OCaml la compte en parcourant ses pools (ses réserves de blocs de même taille) : un dixième du temps d'un serveur, dans
le profil de la route JSON (les stacks de gdb, relevées toutes les 3 ms). Les stacks de moins de 4 096 entrées sont
désormais laissées à la vérification des checkpoints complets. Les timers du scheduler, un ou deux par requête, sont
gardés dans un arbre équilibré ordonné par leur temps, qui compare désormais un temps et un nombre directement, sans
passer par la comparaison générique d'OCaml. Ces deux changements ont rendu la toute petite route un cinquième plus
rapide, et la route JSON 14 % plus rapide que le binaire d'avant.

Une fiber qui finit donne désormais ses trois stacks à la prochaine fiber qui doit grandir, qui les prend au lieu de
faire les siennes : la fiber d'une requête les faisait grandir quatre fois, de 8 entrées à 144, 800 mots et une douzaine
d'appels de C à chaque requête. Au plus 8 jeux attendent, de 4 096 entrées au plus, chacun vidé de ses valeurs quand il
est donné, pour que rien ne reste vivant à travers lui ; une fiber qui ne grandit jamais, comme les milliers que les
connexions inactives d'un serveur mettent en attente, garde ses 8 entrées. Une fiber lancée puis attendue qui descend à
20 appels de profondeur prenait 18 660 instructions et 875 mots, 8 940 et 150 désormais. Une réponse cherche ensuite
deux fois une fin de ligne dans chaque ligne de ses headers : la recherche d'un octet va huit octets à la fois sans
faire de closure, puis relit les huit derniers, 240 cycles pour une ligne de 62 octets au lieu de 686. Et [metrics.Add]
garde les séries de ses 16 derniers appels, retrouvées par le même nom et les mêmes labels, les mêmes clés et les mêmes
valeurs simples, qu'il copie : le texte des labels d'une route et deux recherches dans des tables prenaient 5 900
instructions, 630 désormais.

À 1 000 connexions gardées ouvertes, un cœur sert 1 000 fibers à tour de rôle, et la *Little's law* (la loi de Little)
fixe le plancher de la latence : un serveur qui répond à $\lambda$ requêtes par seconde avec $L$ d'entre elles en
attente répond à chacune en $L / \lambda$ en moyenne, $1\,000 / 36\,200\ \text{s} = 27{,}6\ \text{ms}$ ici, donc son
99e percentile ne peut pas descendre sous cette valeur tant qu'il ne répond pas à plus de requêtes. Les requêtes en cours
survivent aussi à plus de minor collections d'OCaml (les collections du jeune heap) : les données d'une requête sont
copiées dans le major heap, 478 mots par requête à 1 000 connexions contre 69 à 100 (les compteurs d'OCaml, `v=0x400`),
et le collector y prend environ un cinquième du temps.

## La mémoire et le garbage collector

Cesia ne libère pas la mémoire lui-même : le *garbage collector* d'OCaml le fait, le GC, qui trouve les blocs vers
lesquels plus rien ne pointe et réutilise leur mémoire. Celui d'OCaml est *generational* (il range les blocs par
générations) : les nouveaux blocs vont dans un petit *minor heap*, qui est vidé souvent et vite, parce que la plupart des
blocs meurent jeunes, comme les floats boxed d'un calcul ; les blocs encore vivants passent dans le *major heap*, qui est
collecté petit à petit, par tranches, donc un programme ne s'arrête jamais longtemps. Cesia fait grandir le minor heap
des 2 MB d'OCaml à 16 MB, 2 millions de mots, au premier checkpoint d'un programme, ou une fois qu'il a chargé 32 KB de
source, puisque ses closures et ses floats boxed y meurent presque tous jeunes. Le faire grandir coûte environ 0,15 ms,
qu'un programme court qui charge peu ne paie jamais.

Les arbres du code que fait un chargement sont un autre cas : ils vivent aussi longtemps que le programme, et la première
minor collection qui les suit les copie tous dans le major heap, environ 15 ns par mot. Au milieu du chargement d'un
programme de 324 KB de source en 44 modules, cela faisait 740 000 mots et 11 ms, un tiers de son chargement, à l'endroit,
quel qu'il soit, où le minor heap se remplissait. Aussi le lexer, le parser et le resolver font-ils aussi peu de déchets
qu'ils le peuvent : aucune closure pour chaque nœud de l'arbre ou pour chaque nom, et l'array des tokens d'un fichier est
vidé une fois le fichier lu par le parser, car un array de plus de 256 places est fait dans le major heap, et les jeunes
tokens vers lesquels il pointe seraient copiés avec les arbres, alors que plus rien ne les lit. Le chargement de ce
programme fait 1,84 million de mots au lieu de 3,38 millions et finit avant que le minor heap soit plein : 24,4 ms au lieu
de 38,2, les médianes de 21 runs, le 2026-11-11. Un chargement plus grand a une minor collection tous les 2 millions de
mots qu'il fait, chacune copiant les arbres faits depuis la précédente : chaque arbre est copié une fois, donc le coût
grandit comme le code.

Un array qui grandit, comme la table des places du code que fait le compilateur, double en se copiant deux fois dans le
nouveau. Fait avec `Array.make` et la jeune valeur pour laquelle il grandit, un array de plus de 256 places viderait
d'abord tout le minor heap, comme OCaml le fait pour que le major heap ne pointe vers aucun jeune bloc : jusqu'au
2026-11-19, un premier [plot.Svg] d'une ligne passait ainsi 512, 1 024, 2 048 et 4 096 places, quatre minor collections
qui copiaient 175 000 mots d'arbres et de code dans le major heap, puis un cycle majeur, 2,2 ms de ses 6,9 dans le
processus. Maintenant il ne fait aucune collection : ses 460 000 mots tiennent dans le minor heap, et le programme finit
avant qu'il soit plein.

Un package lu depuis son entrée du [cache des packages chargés](#le-cache-des-packages-chargés) rencontrait le même mur :
les instructions d'un fichier, ses fonctions et ses autres arrays étaient chacun faits de leur premier élément, jeune, et
un fichier de plus de 256 d'entre eux payait une minor collection pour chacun, chaque arbre lu jusque-là copié dehors,
puis un cycle majeur. Depuis le 2026-11-23, un array aussi long est lu en morceaux de 256, jeunes, que `Array.concat`
joint dans le major heap sans collection : les cells de Cemacs, passées au-delà de 256 fonctions, se chargent sans
aucune, et sa première frame prend 30,84 ms au lieu de 32,96, les 30,86 qu'elle prenait avant elles, les médianes de 21
lancements, alternés.

La limite de mémoire, 80 % de la mémoire de la machine sauf si `--limit memory=` dit autre chose, est vérifiée aux
checkpoints complets et avant chaque grande allocation. Quand le heap semble la dépasser, Cesia fait d'abord une
collection complète, et n'arrête le programme que si la mémoire encore utilisée dépasse la limite : les déchets seuls ne
l'atteignent jamais.

Les grandes allocations sont comptées quand elles sont réservées, puisque le compte qu'OCaml fait de son heap ne les
voit qu'à son cycle suivant, et le heap est regardé une fois chaque fois que leur compte depuis le dernier checkpoint
complet ou la dernière collection complète passe un quart de la limite ; sous le premier quart, une réservation ne fait
aucune division, là où deux divisions du processeur et le `max` polymorphe d'OCaml, un appel de la comparaison de C,
prenaient un quart de chaque texte fait de morceaux (une boucle qui fait `"$(a)\r\n"` prend 471 instructions par tour au
lieu de 598). Jusqu'au 25 novembre 2026, il l'était à chaque réservation passé le premier quart, et un serveur, dont les
fibers de requêtes n'atteignent jamais de checkpoint complet, payait le compte d'OCaml, `Gc.quick_stat`, à chacune :
après quelques minutes de service, du tiers à la moitié de son temps, sa route plaintext tombée de 29 300 à 14 900
requêtes par seconde (piles du processus échantillonnées avec `eu-stack`, 12 tours de 19 minutes alternés avec un
serveur Go comme témoin).

Le travail sur des arrays et des colonnes entières de [std/num], [std/frame] et [std/sql] tourne sur plusieurs cœurs, à
travers les *domains* d'OCaml 5, ses threads du système : la moitié des cœurs logiques, 16 au plus, sauf si
`CESIA_CORES` dit autre chose. Un petit array reste sur un cœur, puisque lancer un domain a son coût. Ce travail ne
touche aucune valeur du programme pendant qu'il tourne, donc il ne peut pas y avoir de data race avec les fibers.

## Le démarrage

Un programme démarre tout de suite. Mesuré le 2026-11-09 sur la machine ci-dessus, 101 runs de chacun en
alternance avec le binaire d'avant ce changement, du début du processus à sa fin, la médiane :

| Programme | Temps |
|---|---:|
| `/usr/bin/true`, un programme qui ne fait rien | 0,53 ms |
| le `print_endline "1"` d'OCaml lui-même, compilé | 1,10 ms |
| `use std/io` et `io.Print(1)` | 2,62 ms, 2,84 avant |

Ce que fait un démarrage, compté par le compteur du processeur des instructions exécutées dans le programme, lu à des
points du démarrage dans un debugger, et par le compte que fait le système des *page faults*, chacun une page de 4 KB de
mémoire que le noyau mappe, copie ou met à zéro la première fois que le programme la touche, environ 2 µs chacun sur
cette machine :

- **Le loader corrige les adresses du binaire** : 850 000 instructions, contre 283 000 pour le programme d'OCaml
  lui-même. Le loader est le code du système qui charge un programme en mémoire. Cesia est un *position-independent
  executable*, un exécutable qui peut être chargé à n'importe quelle adresse, ce qui rend un bug en C plus difficile à
  exploiter ; chacun des 30 332 pointeurs de ses données reçoit donc en plus l'adresse où le binaire a été chargé, et
  chaque page de 4 KB où ils se trouvent, 256 en tout, est copiée pour le processus : un page fault chacune.
- **Le runtime d'OCaml (le code qui accompagne chaque programme OCaml) lit ses frame descriptors** :
  722 000 instructions. Un frame descriptor dit, pour un endroit du code où un appel revient, quels slots de la stack
  tiennent des valeurs, pour que le garbage collector puisse les trouver ; OCaml les met tous dans une hash table au
  démarrage, 19 723 pour Cesia, dont l'interpréteur, le compilateur, le parser et les natives de `std/` sont dans le
  binaire, contre 322 pour le programme d'OCaml lui-même. La table prend 512 KB, 129 page faults, et les descriptors
  eux-mêmes font les deux tiers des pages relocalisées ci-dessus.
- **Les modules démarrent** : 190 000 instructions, dont leurs tables de natives et de messages.
- **Le programme tourne** : 400 000 instructions, de la lecture de `cesia.toml` s'il y en a un jusqu'au dernier vidage
  de la sortie ; les sources de `std/` sont dans le binaire, donc rien n'est lu sur le disque sauf le programme
  lui-même. Un package de `std/` est lu quand un fichier l'utilise pour la première fois : un package écrit en Cesia,
  comme `std/list`, coûte environ 0,8 ms de plus pour passer par le parser et le resolver, comme l'a mesuré
  `bench/RESULTS.md` le 2026-11-07, à son premier run, et moins une fois qu'il vient du
  [cache des packages chargés](#le-cache-des-packages-chargés) ; les parties en OCaml ne coûtent rien tant qu'on ne les
  appelle pas.
- Le JIT, SQLite, les drivers des serveurs de std/sql, le runner de `cesia test` (le programme qui lance les tests), le
  moteur du debugger, le navigateur de la documentation (`cesia doc` et les natives `cesia.Doc`, `DocNames` et
  `DocEntry`) et le lecteur de `http.Template` (qui trouve où tombe chaque valeur d'un template) sont des plugins à côté
  du binaire, chargés à leur première utilisation. Aucun d'eux ne coûte quoi que ce soit à un programme qui ne
  s'en sert pas.

Le jeune heap ne grandit jusqu'à 16 MB qu'au premier checkpoint d'un programme, ou une fois qu'il a chargé 32 KB de
source ([La mémoire](#la-mémoire-et-le-garbage-collector)) : le faire grandir au démarrage coûtait à chaque programme
0,2 ms, environ 260 000 instructions et 70 page faults, la première collection comprise, dont un programme court n'avait
jamais besoin. Déplacer dans des plugins le code dont un run a rarement besoin retirerait du démarrage environ 6 % des
frame descriptors : la hash table n'est réduite de moitié que sous 16 384 descriptors.

Le chargement, le lexer, le parser et le resolver ensemble, lit environ 520 000 lignes par seconde : les 320 001 lignes
de `bench/load.sh` en 614 ms, la médiane de 11 runs, contre 648 ms avant que le chargement fasse moins de déchets, le
2026-11-11. C'est le premier run d'un package : les suivants le lisent dans le cache ci-dessous.

### Ce que fait le loader

Avant la première instruction de Cesia, le loader du système, `ld.so`, mappe le binaire et les bibliothèques C dont il a
besoin, lie les noms qu'il leur prend, `malloc` ou `memcpy`, et *relocalise* le binaire : le binaire est un *position-
independent executable* (PIE), chargé à une adresse tirée au hasard à chaque démarrage (l'ASLR, qui rend un bug en C bien
plus difficile à exploiter), donc chaque pointeur de ses données reçoit cette adresse en plus. Mesuré le 2026-12-03, le
compteur du processeur des instructions exécutées dans le programme, lu une fois à la fin d'un run et une fois dans un
run arrêté par une bibliothèque dont le constructeur termine le processus dès que le loader a fini (`LD_PRELOAD`) :
`io.Print(1)` exécute 2,23 millions d'instructions, dont 0,99 million dans le loader et 1,24 million après lui. Le même
binaire lié sans PIE en exécute 0,41 million dans le loader et les mêmes 1,24 million après : les relocations sont tout
le coût du PIE, 0,58 million d'instructions pour 35 905 pointeurs, dont les deux tiers ceux des frame descriptors, plus
155 page faults pour les pages de données où ils sont. Cesia garde le PIE et l'ASLR : aucun démarrage ne vaut un binaire
moins sûr.

Les relocations viennent sous l'une de deux formes. *RELA*, l'ancienne, écrit 24 octets par pointeur dans le binaire,
869 KB pour Cesia ; *RELR*, les relocations relatives tassées, écrit un bitmap de 8 octets pour 63 places, 15 KB, que lit
`ld.so` depuis la glibc 2.36. Lié de chaque façon et lancé en alternance, 21 runs de chaque sur 4 cœurs épinglés, charge
2,9 : 2,45 ms avec RELR, 2,44 ms avec RELA (Mann-Whitney p 0,82, aucune différence). RELA exécute 150 000 instructions de
moins, car la boucle RELR de la glibc teste chaque bit de ses bitmaps, mais lit ses 869 KB : 13 page faults de plus et
868 KB de plus de mémoire résidente. Comme aucune forme n'est plus rapide, le binaire prend celle que choisit sa
toolchain : RELR là où la toolchain tasse les relocations, comme celle d'Arch Linux, et RELA dans la release, construite
sur Ubuntu 22.04 pour qu'elle tourne sur la glibc 2.35, où un binaire RELR ne démarrerait pas.

Un plugin est lié avec une liste des symboles qu'il exporte (`src/sys/plugin.map`) : ceux que le loader d'OCaml demande
par leur nom, l'en-tête du plugin et, pour chaque unité, sa frame table, ses racines, les bornes de son code et son
entrée, et ceux de `Cesia_v1`, qu'appellent les moteurs des packages natifs. Tout autre nom est lié à l'intérieur du
plugin quand il est lié, si bien que `ld.so` n'en cherche aucun à son chargement, là où il cherchait chacun d'abord dans
le binaire, puis dans le plugin. Les seuls noms que définissent à la fois un plugin et le binaire sont les `caml_curryN`,
`caml_applyN` et `caml_tuplifyN` que génère OCaml, le même code des deux côtés, et `caml_globals`, que rien ne lit dans
un plugin : les lier à l'intérieur ne change rien d'autre que le temps. Et chaque plugin est lié avec `-z now` et
`-z relro` sur toutes les toolchains : toutes ses relocations sont faites au chargement et ses tables d'adresses rendues
ensuite en lecture seule (*full RELRO*), comme celles du binaire ; les plugins de la release les faisaient faire au
premier appel de chaque fonction, leur table d'adresses en écriture tout du long. Le chargement de chaque plugin,
`dlopen` seul, 11 runs en alternance sur 4 cœurs épinglés, les médianes (la charge au moment : 2,4) :

| Plugin | Instructions avant | Maintenant | Temps avant | Maintenant | Symboles exportés avant | Maintenant |
|---|---:|---:|---:|---:|---:|---:|
| `cesia_docs.cmxs` | 222 000 | 81 300 | 122 µs | 105 µs | 252 | 118 |
| `cesia_sqlite.cmxs` | 283 800 | 99 500 | 140 µs | 104 µs | 342 | 126 |
| `cesia_testing.cmxs` | 454 000 | 164 300 | 201 µs | 146 µs | 517 | 227 |
| `cesia_image.cmxs` | 1 207 700 | 220 100 | 389 µs | 216 µs | 1 348 | 215 |
| `cesia_wasm.cmxs` | 2 243 400 | 937 700 | 1 122 µs | 862 µs | 1 671 | 262 |
| `cesia_jit.cmxs` | 1 879 700 | 448 600 | 668 µs | 396 µs | 1 833 | 322 |

```cesia allow=read,write
use std/plot

plugins = ["docs", "sqlite", "testing", "image", "wasm", "jit"]
loads = plot.Bars(plugins, [[222.0, 283.8, 454.0, 1207.7, 2243.4, 1879.7], [81.3, 99.5, 164.3, 220.1, 937.7, 448.6]],
  label = ["before", "now"], color = ["#999999", "#3a5ad9"])
loading = plot.Of([loads], title = "The load of a plugin: thousands of instructions", x = "plugin",
  y = "thousands of instructions", size = [640, 360])
plot.Save(loading, "internals-plugins.svg") -->
```

Deux autres façons ont été mesurées et laissées. `-Bsymbolic` seul lie les noms propres du plugin comme le fait la
liste, pour 3 à 9 % d'instructions de plus que la liste, et laisse chaque nom exporté. Un binaire qui n'exporte que les
584 noms dont se servent ses plugins, au lieu de 11 170, gagne 0,1 % d'un démarrage et jusqu'à 1,6 % d'un chargement,
et un package natif compilé contre Cesia peut se servir de n'importe quel nom du runtime d'OCaml et de sa bibliothèque
standard : il reste tel qu'il est.

Pour le voir sur votre machine (`perf` compte les instructions ; `LD_DEBUG=statistics` écrit ce qu'a fait le loader) :

```bash
perf stat -e instructions:u cesia run hello.ce
LD_DEBUG=statistics cesia run hello.ce
readelf -d -l --dyn-syms ~/.cesia/lib/cesia_wasm.cmxs | grep -E 'FLAGS|GNU_RELRO|Num:|GLOBAL' | head
```

## Le cache des packages chargés

Le lexer, le parser et le resolver coûtent environ 3 µs par ligne, à chaque run : un programme qui utilise [std/plot]
lisait 2 300 lignes avant que sa propre première ligne ne tourne, environ les deux tiers de son temps. Cesia garde donc
la forme chargée de chaque package, ses arbres tels que le resolver les laisse, dans le *cache des packages chargés* (un
cache est une copie gardée pour ne pas refaire un travail) : le dossier `cesia/load` du dossier des caches,
`$XDG_CACHE_HOME`, ou `~/.cache` sans cette variable. Au run suivant, un package dont les fichiers sont les mêmes ne
repasse ni par le lexer, ni par le parser, ni par le resolver : ses arbres sont relus, et ses instructions tournent
comme avant. Rien d'autre ne change : la même sortie, les mêmes erreurs aux mêmes lignes, et la même vitesse une fois
que le programme tourne. Le code est dans `cache.ml` et `src/sys/entries.ml`.

**Ce que garde une entrée.** Un fichier par package, nommé d'après un digest (une empreinte, voir plus bas) du build de
Cesia qui l'a écrit et de l'endroit où est le package (son dossier, ou le nom d'un fichier de `std/` dans le binaire), et
remplacé quand le package change :
l'arbre de chacun de ses fichiers après le resolver, les noms que chaque fichier lit dans chaque package qu'il utilise,
et les questions que le resolver a posées sur les autres modules, avec leurs réponses. Un nom que le resolver a lié à un
module d'un autre package garde ce module par sa place : le j-ième module, compté depuis la fin, du package du u-ième
use du fichier. Dans un autre run, les modules reçoivent d'autres numéros, et les places les retrouvent. Un package de
`std/` qui a des natives (des fonctions écrites en OCaml) les garde en dernier, et son code Cesia, qui ne se charge que
pour un fichier qui en nomme quelque chose, se place avant elles : comptée depuis la fin, une place reste la même, qu'un
autre package du run ait chargé ce code ou non. Rien n'est gardé pour ce qu'ajoute le debugger (`--debugger`), pour ce
que `cesia check` et les verdicts de `cesia test` lisent avec leurs propres règles, ni pour les packages de moins de 512
octets, que le parser lit plus vite qu'on ne trouve et ne vérifie leur entrée. Comme le nom tient le build, deux
versions de Cesia utilisées tour à tour, comme un ancien binaire gardé à côté d'un nouveau, gardent chacune leurs
propres entrées ; jusqu'au 2026-11-24 elles avaient les mêmes noms, et chaque run écrivait par-dessus celles de l'autre,
donc chaque run relisait ses packages depuis leurs sources. Un outil de Cesia, comme `cesia fmt`, `cesia check` ou
`cesia lsp`, est gardé comme un programme l'est, sous un nom qu'aucun dossier ne peut avoir ; jusqu'au 2026-12-02, il
était relu depuis sa source à chaque run, et `cesia fmt --check` d'un petit fichier exécutait 10,1 millions
d'instructions, là où il en exécute 5,7 maintenant.

**Ce qu'un run vérifie avant d'utiliser une entrée**, dans cet ordre :

- le fichier est à la personne, et à personne d'autre : un fichier ordinaire, pas un lien, que personne d'autre ne peut
  lire ni écrire, dans un dossier qui n'est qu'à elle, ce que Cesia fait en le créant (les permissions 0700 pour le
  dossier, 0600 pour chaque fichier) ; le fichier ouvert est celui qu'on a regardé, le même device et le même inode (le
  disque et le numéro du fichier sur ce disque), donc un lien mis à sa place entre-temps n'est pas suivi ;
- le *checksum* (la somme de contrôle) de sa *head* (sa tête, la partie que lit le chargement) est celui écrit à son
  début, et sa longueur celle que dit sa head. Un checksum est un nombre fait de tous les octets qu'il couvre, qui change
  dès que l'un d'eux change ; celui de Cesia est XXH64, de Yann Collet, sur 8 octets, celui avec lequel zstd et lz4
  vérifient leurs frames. Une head abîmée, ou une entrée coupée ou allongée, n'est jamais décodée ; le record de chaque
  fonction dans sa *tail* (sa queue, la suite du fichier) a son propre checksum, vérifié quand le record est lu (plus
  bas). Jusqu'au 2026-11-19
  c'était BLAKE2b, sur 16 octets, un digest cryptographique : XXH64 trouve un dommage aussi bien, avec une chance de
  $2^{-64}$ d'en manquer un, et va 7 fois plus vite ici, 4,1 GB/s contre 0,57, 32 µs au lieu de 232 pour les 133 KB de
  l'entrée de [std/plot]. Aucun des deux n'arrête quelqu'un qui peut écrire dans le dossier, qui peut écrire une entrée
  et sa somme aussi : le dossier est à la personne seule, comme plus haut. Les digests des sources, plus bas, restent
  ceux de BLAKE2b, dont personne ne sait faire de collisions : ils disent que le code qui tourne est le code du disque ;
- l'entrée nomme ce build de Cesia (cette version compilée du binaire), un digest de ses sources fait quand il est
  compilé, la même limite `nesting`, et le digest de chaque source du package, dans l'ordre : un fichier changé depuis
  le dernier run est relu. Un fichier de `std/` dans le binaire ne change qu'avec le build, et n'a pas besoin d'un
  digest à lui ;
- chaque use est retrouvé sur le disque, comme sans cache, et chaque question que le resolver a posée est reposée : ce
  qu'est un nom d'un package utilisé, dans quelle cellule il vit, si c'est un struct. L'entrée n'est utilisée que si
  chaque réponse est la même ; sinon le package repasse par le resolver depuis ses sources, comme quand un package qu'il
  utilise a gagné une fonction avant celle qu'il appelle, et son entrée est réécrite.

Le lecteur d'une entrée est de l'OCaml ordinaire, sans `Marshal`, le lecteur de valeurs d'OCaml lui-même, qui fait
confiance à ses octets : il vérifie chaque compte contre les octets qui restent, et chaque référence dans l'entrée, à un
texte, un module ou une définition, contre ce qui s'y trouve, donc une entrée fausse ne peut vouloir dire que « pas
utilisée ». Tout échec, une entrée absente, abîmée, d'un autre build, un dossier où l'on ne peut pas écrire ou un disque
plein, veut seulement dire que le package se charge comme sans cache. Les permissions ne sont jamais dans une entrée :
elles viennent de la ligne de commande et de `cesia.toml` à chaque run, comme les fichiers qu'un use nomme viennent du
disque.

**Un corps lu à son premier appel.** La plupart des fonctions d'un gros programme ne tournent pas à son démarrage :
Cemacs, jusqu'à sa première image, appelle 262 des 1 118 fonctions de ses packages. Lire chaque arbre d'une entrée faisait
que les collections du jeune heap les copiaient tous vers le major heap (la grande partie de la mémoire, où vivent les
valeurs qui durent) : 723 000 mots promus au démarrage de Cemacs, 318 000 maintenant. Le chargement lit donc l'arbre de
chaque fonction sauf son corps, qu'il saute : le corps est lu dans l'entrée la première fois que quelque chose en a
besoin, son premier appel le plus souvent, ou le JIT quand il regarde une fonction qu'il pourrait inliner. Le corps d'un
fichier, dont les instructions tournent tout de suite, et celui d'une struct, que le chargement lit pour connaître ses
champs, sont lus avec le reste. Les places d'un corps et les numéros de ses
nœuds sont comptés à partir de ceux de l'en-tête de sa fonction, chacun le plus souvent sur un octet, pour qu'il se lise
seul.

**Des records, mappés.** Depuis le 2026-11-24, une entrée est en deux parties. Sa *head* est ce dont le chargement a
besoin : les textes que nomme la head, le build, les digests, les uses, les questions, et l'arbre de chaque fichier,
chaque fonction avec son nom, ses paramètres, ses tailles et ce qu'en lisent ceux qui l'appellent. Sa *tail* garde un
*record* (un enregistrement) pour chaque fonction dont le corps attend son premier besoin : le corps, les noms de ses
variables et celles qu'on peut lire avant qu'elles aient une valeur, que seul le code de la fonction lit, et les textes
que seul le record nomme, une fois chacun à son début. L'en-tête de la fonction, dans la head, dit où est son record, sa
longueur et son checksum. Une fonction dans une autre a son propre record, écrit avant celui qui l'entoure. Le chargement
ne lit pas le fichier : il le *mappe* (le fait apparaître dans sa mémoire), par `Unix.map_file` d'OCaml, le `mmap` du
système, qui ne lit sur le disque, ou ne prend dans le cache des fichiers du système, que les pages (des blocs de 4 KB)
que le programme touche ; son descripteur est fermé tout de suite. Des 236 KB de l'entrée de [std/plot], le chargement lit
sa head, 25 KB, et la vérifie ; un run de `use std/plot` ne lit ensuite aucun de ses 260 records, et un premier
[plot.Svg] d'une ligne en lit 105, 91 KB, chacun la première fois que sa fonction tourne. Une entrée est 3 % plus grande
qu'avant, puisqu'un nom court que plusieurs records utilisent est écrit dans chacun. Un record est copié hors du mapping, puis vérifié,
puis lu : la copie, dans `src/sys/entries.ml`, avance de 8 octets à la fois par les chargements du compilateur lui-même,
9 GB/s pour un record de 800 octets, après une seule vérification que l'étendue est dans le fichier ; le checksum et le
lecteur travaillent ensuite sur cette copie comme sur n'importe quel texte. Ce qui est vérifié est ce qui est lu, quoi
qu'un autre processus écrive dans le fichier entre-temps. Lire sur place, dans le mapping, aurait vérifié les octets 4
fois moins vite, puisque le cœur de Cesia n'a pas le droit à ces chargements, et aurait laissé un moment entre la
vérification et la lecture.

Sous POSIX (la norme des systèmes de type Unix), un fichier mappé reste tel qu'il était pour le run qui le mappe quand
un autre run le supprime ou renomme une nouvelle entrée par-dessus : « The mmap() function shall add an extra reference
to the file associated with the file descriptor fildes which is not removed by a subsequent close() on that file
descriptor » (POSIX.1-2024, `mmap` : le mapping garde le fichier même une fois son descripteur fermé), et Cesia n'écrit
jamais une entrée sur place. Un processus qui change une entrée sur place la change aussi sous le mapping, ce que POSIX
laisse ouvert pour un mapping privé et que Linux montre : le record changé échoue à son checksum quand il est lu. Un
processus qui coupe une entrée sur place pendant qu'un run la mappe termine ce run par le signal SIGBUS si le run lit
ensuite un record au-delà de la nouvelle fin, comme le dit POSIX : « References within the address range starting at pa
and continuing for len bytes to whole pages following the end of an object shall result in delivery of a SIGBUS signal
». Seul un processus de la personne, qui peut déjà écrire une entrée valide dans le dossier, peut faire l'un ou l'autre.
Sous Windows, un fichier mappé ne peut être ni supprimé ni remplacé avant la fin du run ; aucune entrée n'y est écrite
aujourd'hui (plus bas), donc aucune n'y est mappée.

**Un record qui ne se lit pas**, son checksum faux, son étendue au-delà du fichier, ou sa lecture qui ne finit pas là où le
dit sa longueur, n'arrête plus le programme, comme il le faisait jusqu'au 2026-11-24 avec « The cache of loaded packages
kept this function damaged ». Les fichiers du package repassent par le parser et le resolver depuis les sources mêmes que
le chargement a lues, que le run garde : les textes de `std/` dans le binaire, les fichiers d'un projet tels qu'ils ont été
lus et vérifiés contre leurs digests, jamais le disque tel qu'il est maintenant. Ils sont résolus avec les mêmes
recherches de noms, la fonction y est retrouvée par sa place, son nom et ses tailles, son corps et les noms de ses
variables en sont pris, et le run continue avec la même sortie ; l'entrée est retirée tout de suite, et réécrite depuis
ces arbres quand le run finit. Seulement si cela échouait aussi, ce qui ne peut pas arriver puisque le chargement a posé
les mêmes questions, le message ci-dessus arrêterait le programme. Un record n'est lu que sur le domain principal (le
thread du système où tourne le code Cesia) ; un autre domain n'a jamais besoin d'un corps, et un qui en aurait besoin
prendrait la fonction depuis sa source. Les fonctions qui lisent les noms des variables d'une fonction lisent d'abord son
corps : `Cache.ready`, dans le compilateur, l'inférence, le JIT et le debugger. Cesia n'est pas le premier à attendre le
premier appel d'une fonction : V8 ne parse le corps d'une fonction JavaScript qu'à ce moment-là, « When a preparsed
function is later called, it is fully parsed and compiled on-demand » (Verwaest et Hölttä, *Blazingly fast parsing, part
2: lazy parsing*, 2019) ; ici le parse a déjà été fait une fois, et ce qui attend, c'est de le relire.

Un corps que le chargement ne lit pas ne cache aucune erreur : une entrée n'est
écrite que pour un package qui s'est chargé depuis ses sources sans erreur, et chaque erreur que trouve un chargement, il
la trouve alors ; les mêmes fonctions tournent, avec les mêmes résultats, les mêmes erreurs aux mêmes lignes et les mêmes
stack traces.

**Un package qui attend.** Depuis le 2 décembre 2026, un package qu'un programme utilise, mais dont un run n'atteint pas
le code, ne coûte guère plus que la lecture de la tête de son entrée : il *attend*. Un `use` d'un package dont l'entrée
est bonne, et dont le haut de fichier ne fait rien qu'un programme puisse voir, ne le charge plus. Le run vérifie
l'entrée comme plus haut, charge les packages qu'il utilise, dans le même ordre qu'avant, et repose les questions du
resolver (le résolveur, qui relie chaque nom à ce qu'il désigne), pour qu'un `use` disparu ou un nom disparu arrête
toujours le programme à son démarrage, avec le même message ; puis il ne fait que *placer* le package. Ses modules
prennent leurs numéros, ceux qu'un chargement leur donnerait, et leurs noms, lus dans un *index* que l'entrée garde avant
ses arbres : les noms des cases de chaque fichier et ce que chacune tient, une variable, une fonction, une struct, une
interface, ou une fonction qui ne rend aucun nombre. Un fichier qui utilise le package est résolu contre ces noms, comme
s'il était chargé, et sa propre entrée pose et reçoit les mêmes réponses. Rien d'autre ne se passe : aucun arbre n'est
lu, aucune fonction n'est faite, le haut du fichier ne tourne pas. Le package se charge la première fois qu'un code qui le
nomme est *compilé*, rendu natif ou inliné (recopié dans son appelant) : au premier appel d'une fonction dont le corps,
les paramètres, leurs valeurs par défaut ou le résultat le nomment. Une fonction écrite dans une autre charge ce qu'elle
nomme à son propre premier appel. La compilation d'un appelant regarde les fonctions qu'il appelle, pour connaître le
genre de leurs paramètres et savoir si elles rendent un nombre (l'*inférence*, qui déduit les types) : elle lit ce qu'il
lui faut d'un package qui attend dans l'index, une struct, une interface ou une fonction qui ne rend aucun nombre, et ne
charge le package que pour inférer une de ses fonctions qui peut en rendre un, ce que seul son code dit. Un programme qui
ne fait jamais tourner un tel code ne charge jamais le package.

```cesia norun
use std/cbor          (* its top level: functions and literals *)
use std/io
use std/sys
use std/value

defn encoded()
  (** The one function that names std/cbor: the package loads at its first call. *)
  io.Print(value.Len(cbor.Encode({Name: "report", Pages: 3})))
end

io.Print("start")
if value.Equal(sys.Args, ["cbor"])
  encoded()
end
```

`cesia run main.ce` écrit `start` et ne charge jamais `std/cbor` ; `cesia run main.ce cbor` le charge au premier
appel de `encoded`, quelques centaines de microsecondes pour un package de mille lignes, puis tourne comme avant. Le code
d'une fonction est compilé en entier à son premier appel, quelle que soit la branche qui tourne : une fonction qui nomme
un package dans une branche rarement prise le charge à son premier appel, c'est pourquoi `encoded` porte l'appel
ci-dessus, et pas le haut du fichier. Aucun code compilé avant le chargement d'un package n'est compilé à nouveau : chaque
appel d'une fonction d'un package qui attend est compilé une fois son package là, aussi vite qu'avant. Trouver les
packages que nomme une fonction parcourt son code une fois, la première fois qu'elle est compilée, et seulement tant qu'un
des packages qu'utilise son fichier attend : un programme où rien n'attend s'en passe.

**Ce qui peut attendre.** Un haut de fichier n'attend que si le faire tourner plus tard, ou jamais, ne change rien de ce
qu'un programme peut voir, et s'il ne peut pas échouer. Chacune de ses instructions est un `use` ; la définition d'une
fonction, d'une struct, d'une interface ou d'une méthode ; ou une variable qui reçoit l'un de ceux-ci : un littéral (un
nombre, un texte, un booléen, `missing`) ; une liste d'une ligne, ou de lignes d'une même longueur ; un record, ou une
map dont les clés sont des littéraux ; une fonction écrite sur place ; une fonction, un native (une fonction écrite en
OCaml) ou une interface de n'importe quel package ; une variable d'un autre package ; une variable de son propre haut de
fichier donnée avant ; une somme, une différence ou un produit de trois nombres au plus, chacun un Int sous 2^20 ou un
Float, qui ne peut pas dépasser 63 bits. Une variable d'un package est donnée une fois, par son propre haut de fichier :
une fonction qui affecte un nom fait une variable à elle, si bien que `defn bump() Count = Count + 1 end` échoue avec
« Count has no value yet », et la variable d'un autre package tient, quand qu'on la lise, ce que son haut de fichier lui a
donné. Tout le reste, un appel, un texte à trous, un champ, un index, une boucle, un test, un `match`, ou une variable
d'un autre fichier du package, qui peut tourner après lui, garde le package chargé à son `use`, comme avant. L'ordre de
tout ce que les programmes écrivent, envoient, lancent ou demandent est donc le même : seuls bougent les hauts de fichier
qui ne font rien de tout cela et ne peuvent pas échouer. Si un package peut attendre est décidé une fois, quand son
entrée est écrite, d'après ses arbres (`Cache.inert`) ; un package sans entrée, à son premier run ou dès qu'un de ses
fichiers a changé, se charge à son `use`, et écrit l'entrée que lira le run suivant. Rien n'attend sous `cesia check`, le
debugger (le débogueur), `--repl` ou `--cells`, qui lisent les modules par leurs noms ; un fichier que `--watch` recharge
charge d'abord son package. `CESIA_LOAD_SHOW=1` écrit sur les erreurs chaque package qui attend et chaque package qui se
charge, dans l'ordre :

```text
$ CESIA_LOAD_SHOW=1 cesia run main.ce
load: std/result.ce waits
load: std/cbor.ce waits
start
```

Ce qui peut encore changer, c'est le moment où un package se charge, plus tard ou jamais, donc le temps que prend un
démarrage, sa mémoire, et, pour un programme arrêté par `--limit steps` ou `--limit memory`, le pas où il s'arrête : un
haut de fichier qui attend ne coûte ses pas et sa mémoire que quand il tourne.

**L'écriture.** Les entrées d'un run sont écrites une fois qu'il a fini, sa sortie partie et son code de sortie fixé,
par une copie du processus que la fin n'attend pas, faite avec `fork` (l'appel du système qui copie un processus) : un
run ne dure pas plus longtemps que sans cache. Avant toute chose, la copie ferme chaque descripteur du programme (le
numéro par lequel il tient un fichier, un socket ou un pipe ouvert), et le run ne finit qu'une fois qu'elle l'a fait :
un port sur lequel le programme écoutait, un verrou qu'il tenait et un pipe où il écrivait sont libres dès qu'il a fini,
et plus rien n'arrive dans un fichier qu'il écrivait. La copie met ensuite son entrée et sa sortie sur `/dev/null`,
quitte la session du terminal et ne garde aucun des gestionnaires de signaux du programme, donc un shell qui attend la
fin de la sortie, ou une touche qui arrête le programme, ni ne l'attend ni ne l'arrête ; elle finit en 10 s quoi qu'il
arrive, sans refaire la fin du programme. Un run tué, ou qui finit pendant que du travail tourne encore sur d'autres
cœurs, ne laisse pas d'entrée, pas plus qu'un run sur Windows, qui n'a pas `fork` : le run suivant lit ses packages
comme sans cache. Un programme qui tourne longtemps, comme un serveur, écrit ses entrées quand il s'arrête. Chaque
entrée est écrite dans un nouveau fichier à côté d'elle, qu'aucun autre fichier ne peut être (Cesia le crée avec
`O_EXCL`), puis renommée à la place de l'ancienne, qui est d'abord retirée : btrfs (un système de fichiers de Linux)
écrit tout de suite sur le disque un fichier renommé par-dessus un autre, environ 8 ms. Un run qui lit une entrée
pendant qu'un autre l'écrit voit l'ancienne, la nouvelle ou aucune, jamais une moitié, et deux runs qui l'écrivent en
même temps en écrivent chacun une entière. Le dossier garde le compte de ses octets dans son fichier `total`, auquel
chaque écriture ajoute sous un verrou (un lock : un seul run à la fois le tient) : c'est seulement quand le compte
dépasserait 256 MB, ou qu'il est inconnu, que le dossier est passé en revue, par un run pendant que les autres
attendent, et les entrées qui ont servi le moins récemment partent, jusqu'à 128 MB. Avant, la première écriture de
chaque run passait en revue toutes les entrées, 40 000 fichiers sur une machine qui sert : des centaines de runs qui
finissaient en même temps, comme une suite de tests, les lisaient chacun toutes et bloquaient le disque. Lire une entrée
garde sa date fraîche, une fois par jour. Le dossier peut être supprimé à tout moment, comme n'importe quel cache.

**Ce que ça fait gagner.** Du début du processus à sa fin, la médiane de 21 runs de chacun et son intervalle à 95 %,
les trois à tour de rôle, le 2026-11-12 pendant que d'autres travaux tournaient sur la machine : avant le cache ; le
premier run, avec un cache vide, dont les entrées sont écrites une fois qu'il a fini ; et les runs suivants, qui les
lisent. Pour Cemacs, c'est son démarrage jusqu'à sa première image, comme son livre le mesure.

| Programme | Avant | Premier run | Runs suivants |
|---|---:|---:|---:|
| `use std/io` et `io.Print(1)`, aucun package en Cesia | 4,50 ms [3,37, 5,17] | 3,99 ms [3,00, 4,55] | 3,75 ms [3,05, 4,26] |
| `use std/plot`, 2 300 lignes | 9,66 ms [9,58, 9,85] | 9,61 ms [9,45, 9,88] | 5,69 ms [5,58, 5,75] |
| `use std/cells`, 1 250 lignes | 6,79 ms [6,75, 6,91] | 6,86 ms [6,78, 7,19] | 4,36 ms [4,29, 4,57] |
| `src/browser` de Ceti, 1 500 lignes | 7,14 ms [7,00, 7,46] | 7,22 ms [7,14, 7,91] | 4,70 ms [4,61, 4,95] |
| Cemacs, 8 300 lignes en 28 packages | 52,16 ms [51,52, 53,09] | 54,26 ms [52,47, 57,66] | 36,97 ms [35,88, 38,63] |
| Cemacs avec son notebook, 10 000 lignes en 32 packages | 61,27 ms [59,22, 66,12] | 62,88 ms [60,62, 73,07] | 39,62 ms [38,74, 42,10] |

Le premier run prend le temps qu'il prenait avant le cache, à l'écart près entre les runs, sauf environ 2 ms pour
Cemacs : environ 1 ms est le `fork` d'un processus plus gros, le reste les questions notées pendant le resolver. Relire
une entrée est deux à trois fois plus rapide que de passer sa source par le lexer et le parser, et le resolver ne tourne
pas du tout ; ce qui reste d'un chargement est surtout cette lecture, et les collections du jeune heap qui copient les
nouveaux arbres vers le major heap, comme pour des arbres qui viennent du parser.

Depuis que les corps sont lus à leur premier appel, mesuré le 2026-11-13, 21 runs de chacun, les deux binaires à tour de
rôle, la médiane et son intervalle à 95 %, du début du processus à sa fin, Cemacs de `bin/cemacs` jusqu'à sa première
image :

| Programme | Chaque corps lu au chargement | Chaque corps à son premier appel |
|---|---:|---:|
| `use std/io` et `io.Print(1)` | 3,16 ms [3,07, 3,21] | 3,13 ms [3,07, 3,18] |
| `use std/plot` | 5,74 ms [5,59, 5,86] | 4,03 ms [3,98, 4,11] |
| `use std/cells` | 4,43 ms [4,35, 4,62] | 3,80 ms [3,70, 3,84] |
| `src/browser` de Ceti | 6,53 ms [6,36, 7,05] | 4,83 ms [4,73, 5,04] |
| Cemacs du 2026-11-12, avant ses cells | 52,39 ms [52,07, 53,85] | 45,94 ms [45,36, 46,38] |
| Cemacs avec ses cells et son IDE | 61,12 ms [60,17, 63,51] | 50,62 ms [50,07, 51,83] |

Les premiers runs, avec un cache vide, prennent le même temps avec l'un ou l'autre binaire, à l'écart près entre les
runs.

**Le premier graphique.** Depuis le 2026-11-19, une fonction qui ne rend aucun nombre n'est inférée que quand elle tourne
([Types](#les-types--inférence-et-versions)), un array qui grandit ne vide plus le minor heap
([Mémoire](#la-mémoire-et-le-garbage-collector)), une entrée est vérifiée par XXH64 au lieu de BLAKE2b, et le numéro de
chacun de ses nœuds tient le plus souvent sur un octet : l'entrée de [std/plot] fait 126,6 KB au lieu de 132,8. Dans le
processus, le premier [plot.Svg] d'une ligne perd les quatre minor collections et le cycle majeur, 2,2 ms, 30 versions
inférées, 0,3 ms, 21 corps lus, 0,2 ms, et 0,15 ms à lire les entrées. Du début du processus à sa fin, le 2026-11-19, 21
runs de chacun, les trois binaires à tour de rôle, la médiane et le plus rapide : Cesia du 2026-11-18 d'avant les
graphiques 3D et les animations, qui ont fait passer [std/plot] de 2 277 lignes à 2 983 ; Cesia avec eux, d'avant ce
changement ; et Cesia maintenant :

| Programme | Avant la 3D et les animations | Avant | Maintenant |
|---|---:|---:|---:|
| `use std/io` et `io.Print(1)` | 3,20 ms (2,97) | 3,29 ms (3,06) | 3,11 ms (2,94) |
| `use std/plot` | 4,08 ms (3,89) | 4,38 ms (4,05) | 4,08 ms (3,86) |
| un premier [plot.Svg] d'une ligne de 3 points | 8,74 ms (8,28) | 10,29 ms (9,88) | 6,99 ms (6,59) |
| un premier [plot.Svg] d'une surface de 3 sur 3 | | 14,20 ms (13,78) | 9,59 ms (8,89) |
| une session de cells, comme Cemacs en démarre une, qui exécute `use std/plot` et une ligne | 9,72 ms (9,42) | 11,54 ms (11,10) | 7,74 ms (7,19) |
| `cesia test tests/lang/plot.ce`, ses 49 tests | | 514 ms (501) | 507 ms (495) |
| le même, les 27 tests qu'il avait avant la 3D et les animations | 228 ms (219) | | 230 ms (219) |

Les programmes qui calculent tournent comme avant : `bench/fib.ce` 60,0 ms avant et 60,9 maintenant, `bench/structs.ce`
43,6 et 42,8, `bench/real/csv.ce` 434,8 et 439,6, les médianes de 11 runs à tour de rôle, à l'écart près entre les runs.

**Les records.** Mesuré le 2026-11-24, le binaire d'avant les records, à 8cf2caf, et celui avec eux à tour de rôle, du
début du processus à sa fin, le cache plein, la médiane de 101 runs de chacun et son intervalle à 95 % ; pour Cemacs,
c'est le chargement de ses packages, ceux qu'utilise `src/cemacs.ce`, sans ouvrir sa fenêtre :

| Programme | Avant | Avec les records |
|---|---:|---:|
| `use std/io` et `io.Print(1)` | 2,83 ms [2,78, 2,91] | 2,89 ms [2,84, 2,97] |
| `use std/plot` | 4,22 ms [4,14, 4,30] | 3,85 ms [3,82, 3,96] |
| un premier [plot.Svg] d'une ligne de 3 points | 7,63 ms [7,49, 7,84] | 7,61 ms [7,50, 7,76] |
| `use std/cells`, qui nomme [cells.Parse] | 3,86 ms [3,81, 3,90] | 3,78 ms [3,73, 3,90] |
| `src/notebook` et `src/sdl` de Cemacs | 8,75 ms [8,70, 8,80] | 8,22 ms [8,14, 8,29] |
| chaque package de Cemacs | 11,80 ms [11,70, 11,91] | 11,33 ms [11,25, 11,44] |
| `use std/plot`, deux versions de Cesia à tour de rôle, 21 runs | 33,76 ms [32,46, 34,87] | 3,75 ms [3,65, 3,98] |
| `tools/test.sh`, la boucle de changement, 21 runs | 5,61 s [5,26, 5,71] | 5,60 s [5,13, 5,82] |

`use std/plot` reprend les 0,33 ms que les graphiques 3D lui avaient ajoutées ; un package qu'un programme charge et
appelle peu, comme ceux de Cemacs, gagne ce que coûtaient la lecture et la vérification de ses corps. Un premier graphique
ne gagne rien que les runs puissent départager, 0,02 à 0,23 ms sur quatre séries de 101 : il lit 43 % des octets des
corps de [std/plot], et ce qu'il en fait, inférer et compiler les fonctions qu'il exécute, aucun cache ne l'enlève.
`io.Print(1)` ne lit aucune entrée, et ses deux temps sont dans l'écart entre les runs. Deux versions à tour de rôle
relisaient chaque package depuis ses sources à chaque run, puisque chacune trouvait l'entrée de l'autre sous son nom. La
boucle de changement (le temps de relancer les tests après une modification) ne bouge pas : son temps est celui des tests.

**Testé** par `tests/cache_test.ml`, qui abîme chaque entrée à 60 endroits, la coupe à 8 longueurs, l'allonge, l'échange
avec une autre et la lit avec un autre build, à chaque fois avec la même sortie et l'entrée réécrite telle qu'elle
était, ou laissée telle qu'elle était quand l'octet est dans un record qu'aucun run ne lit ; qui lit tour à tour les
entrées de deux builds, chacun gardant les siennes ; qui change un fichier et une dépendance, et qui lance tour à tour
deux programmes qui chargent le code Cesia de `std/list` avant et après un package qui n'en lit que les natives, sans
rien résoudre de nouveau, qui vérifie que les corps des fonctions qu'un run n'appelle jamais restent non lus, dans un
package avec de la récursion, des closures et une fonction dans une fonction, qu'une fonction que seule une fonction
jamais appelée appelle reste non lue aussi, et qu'une fonction qui rend le nombre d'un appel garde son type, un Int, qui
vérifie le checksum contre les valeurs de `xxhsum`, qui abîme chaque record des entrées, coupe leurs tails ou les
supprime une fois lues, à chaque fois avec la même sortie et les entrées réécrites, qui lit un corps sur un autre domain,
et qui vérifie, pour chaque package de `std/`, que chaque fonction lue dans son entrée, et chaque fonction prise depuis
sa source quand tous ses records sont abîmés, est l'arbre que donnent ses sources ; par `tests/cache/entries.cmd`, la
même chose avec le binaire, et avec un lien, une entrée que d'autres peuvent lire, un dossier que d'autres peuvent lire
et un dossier où l'on ne peut pas écrire, quatre runs en même temps, et une entrée changée sur le disque pendant qu'un run
qui l'a lue tourne ; par `tests/cache/midrun.cmd`, où l'entrée de [std/plot] est supprimée, remplacée ou changée dans
chaque record sous un run qui a lu sa head, aussi avec le JIT sur chaque fonction et sous `--limit memory=2M`, et le run
dessine le même graphique ; par `tests/cache/versions.cmd`, deux versions de Cesia tour à tour, dix runs, sans qu'aucune
ne réécrive une entrée ; par le fuzzer, qui donne au lecteur des entrées au hasard, de vraies entrées changées, et de
vraies entrées changées dans leurs records avec leurs checksums refaits ; et par les golden tests (des tests qui
comparent la sortie à un texte attendu), lancés une fois sans cache, une fois avec un cache vide et une fois avec un
cache plein.

## Recharger le code : --watch

Sous `cesia run --watch`, Cesia regarde toutes les 50 ms la date, la taille et le numéro de fichier de chaque fichier du
programme. Un fichier modifié repasse par le parser et le resolver au checkpoint complet suivant. S'il a une erreur,
l'ancien code reste et l'erreur est montrée ; sinon, ses fonctions et ses structs remplacent les anciennes, chaque
fonction est compilée de nouveau à son appel suivant, et le code déjà compilé qui appelle une ancienne version atteint
la nouvelle. Les valeurs et les fibers du programme restent telles qu'elles étaient : c'est le *hot reload* (le
rechargement à chaud). `tools/reload-test.sh` a mesuré 12 à 19 ms entre l'enregistrement et le moment où la nouvelle
fonction tourne, le 2026-11-01.

## Pour aller plus loin

Les [Références](references.md) donnent chaque publication avec son lien. Celles sur lesquelles repose ce chapitre :

- la hash table d'une map owned : le `dict` compact de Python 3.6, d'après Hettinger ; le linear probing et son coût,
  Knuth, *The Art of Computer Programming*, vol. 3, 6.4 ; ses valeurs entières, Bolz, Diekmann et Tratt, *Storage
  Strategies for Collections in Dynamically Typed Languages*, 2013 ;
- le hash trie : Bagwell, *Ideal Hash Trees*, 2001, et les maps persistantes de Clojure, venues après lui ;
- les versions par type, les inline caches, les hidden classes et la deoptimization : les articles de Self, par
  Chambers, Ungar et Hölzle, de 1989 à 1994 ;
- les closures comme code : Feeley et Lapalme, *Using Closures for Code Generation*, 1987 ;
- les fibers : Sivaramakrishnan et ses coauteurs, *Retrofitting Effect Handlers onto OCaml*, 2021 ;
- les channels : Hoare, *Communicating Sequential Processes*, 1978, et la spécification de Go ;
- le garbage collector : Sivaramakrishnan et ses coauteurs, *Retrofitting Parallelism onto OCaml*, 2020 ;
- le hash flooding : Crosby et Wallach, *Denial of Service via Algorithmic Complexity Attacks*, 2003.

## La suite

Les [Références](references.md) listent les articles, les normes et les livres que Cesia suit, chacun avec ce que Cesia
en a pris.
