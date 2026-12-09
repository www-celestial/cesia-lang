# C et C++

Dans ce chapitre, vous appelez une bibliothèque écrite en C : vous l'ouvrez, vous liez ses fonctions par leurs types, et
vous lui passez des nombres, des textes, de la mémoire et des callbacks (des fonctions de Cesia que C appellera). C'est la
[foreign function interface](glossary.md#foreign-function-interface) de Cesia (la façon dont un langage appelle des
fonctions écrites dans un autre). Les propres modules de Cesia pour la cryptographie et TLS sont construits ainsi, sur
libsodium et OpenSSL. Le C++ passe par une petite couche C que Cesia écrit et compile pour vous.

## Une confiance totale

Une bibliothèque C tourne en dehors de Cesia : elle ignore chaque permission et chaque limite, et un type faux dans un
binding (la déclaration qui lie une fonction C à Cesia) peut faire planter le programme. Un programme demande donc
`--allow ffi=NAME` pour chaque bibliothèque qu'il ouvre, et vous ne la donnez qu'aux bibliothèques auxquelles vous faites
confiance :

```bash
cesia run --allow ffi=m geometry.ce
```

## Ouvrir une bibliothèque et lier une fonction

[c.Open] charge une bibliothèque par son nom court, `m` pour la bibliothèque mathématique du C, en essayant les noms de
fichier qu'utilise chaque système. [c.Fn] lie une de ses fonctions : son nom, les types de ses arguments, le type de son
résultat. Il donne une fonction de Cesia :

```cesia allow=ffi=m
use std/c
use std/result
m = c.Open("m", version = 6)!
cos = c.Fn("cos", ["f64"], "f64", m)!
pow = c.Fn("pow", ["f64", "f64"], "f64", m)!
cos(0.0) -->
pow(2.0, 10.0) -->
```

`version = 6` est le numéro majeur dans le nom du fichier de la bibliothèque : `libm.so.6` sur Linux. Les noms qui ont ce
numéro sont essayés d'abord, puis ceux qui ne l'ont pas.

### Des arguments et des noms faux

Un `Int` là où C attend un float (un nombre à virgule) en devient un, comme pour un paramètre typé. Un nom que la
bibliothèque n'a pas donne un `Err` :

```cesia allow=ffi=m
cos(0) -->
c.Fn("cosine", ["f64"], "f64", m) -->
```

## Types

| Type | En C | En Cesia |
|---|---|---|
| `i8`, `i16`, `i32`, `i64`, et `u8` à `u64` | des entiers de cette taille | `Int` |
| `f32`, `f64` | `float`, `double` | `Float` |
| `bool` | `bool` | `Bool` |
| `text` | `const char *` | `Text` |
| `ptr` | un pointeur | un bloc, ou `missing` pour `NULL` |
| `callback` | un pointeur de fonction | une fonction faite par [c.Callback] |
| `void` | pas de résultat | `missing` |
| une [c.Struct] | une structure passée par valeur | un bloc |

## Mémoire et structures

[c.Alloc] donne un bloc de mémoire en dehors de celle de Cesia, mis à zéro, pour une fonction C qui écrit dans un buffer
(une zone de mémoire où passent les octets) ou qui prend une structure. [c.Set] et [c.Get] écrivent et lisent un nombre à
un offset (une position en octets), [c.Store] et [c.Load] des octets de texte. [c.Free] libère le bloc :

```cesia allow=ffi=m
point = c.Struct(["f64", "f64", "i32"])
c.Size(point) -->
c.Offset(3, point) -->
p = c.Alloc(c.Size(point))
c.Set("f64", c.Offset(2, point), 2.5, p)
c.Get("f64", c.Offset(2, point), p) -->
c.Store("hi", 16, p)
c.Load(16, 2, p) -->
c.Free(p)
```

[c.Struct] dispose ses champs comme le fait C, avec le même padding (les octets vides que C laisse pour aligner un champ) :
ici, le `i32` commence après les deux floats, à l'octet 16. Un bloc utilisé après [c.Free] arrête le programme, au lieu de
lire de la mémoire qui n'est plus la sienne.

Un buffer de beaucoup de nombres d'un même type, comme les vertices (les sommets) d'une forme pour un renderer ou les
pixels d'une image, tient en un appel : [c.Write] écrit tout un tableau à partir d'un offset, chaque nombre converti comme
[c.Set] en convertit un, une matrice colonne par colonne. C'est une autre opération, pas une autre façon d'en écrire un :
[c.Set] écrit une valeur là où la disposition la place, un champ d'une structure, et paie un appel chaque fois ; [c.Write]
écrit des valeurs côte à côte et paie un appel pour toutes, ses bornes vérifiées une fois, avant d'écrire : un offset ou une
longueur qui dépasse la fin du bloc n'écrit rien, et [c.Write] n'écrit jamais là où [c.Set] refuserait. Pour un champ,
[c.Set] ; pour une suite de nombres, [c.Write] :

```cesia allow=ffi=m
xy = c.Alloc(3 * 2 * 4)
c.Write("f32", 0, [10.0, 20.0, 15.5, 4.0, 30.0, 8.25], xy)
c.Get("f32", 8, xy) -->
c.Free(xy)
```

## Callbacks

Certaines fonctions C prennent une fonction à appeler : une comparaison, un handler d'événements (la fonction appelée à
chaque événement). [c.Callback] fait un pointeur de fonction C à partir d'une fonction de Cesia et des types avec lesquels
C l'appellera :

```cesia norun
use std/result
lib = c.Open("mylib")!
applyTwice = c.Fn("apply_twice", ["callback", "i64"], "i64", lib)!
triple = c.Callback(x -> x * 3, ["i64"], "i64")
applyTwice(triple, 2)
```

Une panic (l'arrêt net du programme sur un bug) dans un callback revient au code de Cesia qui a appelé C. Une fonction C qui garde un callback et l'appelle plus
tard, depuis une autre de ses fonctions, le dit quand elle est liée, avec `callsBack = true` : un callback qui arrive par
une fonction liée sans lui, ou depuis un thread de la bibliothèque, arrête le programme avec un message, car Cesia y
corromprait sa mémoire. [c.Callback] d'une fonction déjà faite callback, avec les mêmes types, rend celui-là : C peut
garder le pointeur, donc chaque callback est de la mémoire C gardée jusqu'à la fin du programme, que `--limit memory`
compte.

### Les fonctions variadiques

Une fonction comme `printf` prend une *variable argument list* (une liste d'arguments de longueur variable), dont elle ne
déclare pas les types. [c.Variadic] en lie une : les types de ses arguments fixes, puis ceux des arguments que donne un
appel. C promeut (agrandit) un petit entier ou un `float` donné à cet endroit, si bien qu'ils sont refusés : écrivez `i32`
ou `f64`.

```cesia norun
use std/c
use std/result
libc = c.Open("c", version = 6)!
snprintf = c.Variadic("snprintf", ["ptr", "u64", "text"], ["i32"], "i32", libc)!
```

## Comment un appel atteint C

Un appel d'au plus 6 arguments, chacun un entier ou un float, avec un résultat de cette sorte, passe par une fonction C
faite pour sa *forme* (shape), les sortes de ses arguments et de son résultat : il y en a 254, écrites par
`src/gen/gen_calls.ml` quand Cesia est construit. Plus d'arguments, une structure passée par valeur, une fonction
variadique ou un callback passent par *libffi*, une bibliothèque qui construit un appel de n'importe quelle signature C
pendant que le programme tourne ; Cesia la trouve sur le système au premier appel de ce genre, et n'a donc rien de plus à
lier.

Un appel coûte environ 85 nanosecondes. Un appel à C vaut la peine pour un travail qui prend plus que cela, comme tout un calcul d'une bibliothèque, pas pour un petit
pas dans une boucle.

### Un appel qui prend du temps

Un appel tourne sur le thread des fibers : pendant qu'il tourne, aucune autre fiber ne tourne, et un serveur ne répond à
personne. Pour une fonction qui prend du temps, comme un hash de mot de passe de 70 ms, `slow = true` fait tourner chaque
appel sur un thread à lui, pendant que sa fiber attend et que les autres tournent :

```cesia norun
use std/c
use std/result
sodium = c.Open("sodium", version = 26)!
verify = c.Fn("crypto_pwhash_str_verify", ["ptr", "ptr", "u64"], "i32", sodium, slow = true)!
```

Il tourne à la fois autant d'appels lents que `CESIA_CORES` en donne, la moitié des cœurs de la machine par défaut ; les
autres attendent dans une file, au plus 64 pour chacune de ces places, et un de plus arrête sa fiber par une erreur : une
rafale de mille connexions ne peut pas prendre d'un coup la mémoire de mille hashes. Une fonction lente prend au plus 6
nombres, pointeurs ou textes, et ne rappelle pas Cesia ; ses textes sont copiés pour elle, et les blocs qu'elle reçoit
restent en vie jusqu'à ce qu'elle rende la main, même si une fiber en libère un entre-temps. Aucune autre fiber ne doit
écrire dans ces blocs pendant qu'elle tourne : C les lirait au même moment. Chaque appel tourne sur un *domain*, le
thread d'OCaml qui tourne sur un cœur à lui. En lancer un coûte environ 220 microsecondes sous Linux, et sa fin vide d'un
coup le jeune tas (la mémoire des valeurs qui viennent d'être faites) de tous les domains, dans un *stop of the world*
(tous les domains arrêtés le temps d'un travail du garbage collector) : ce qui y vit passe au vieux tas, 2 ms pour un
serveur qui garde 1,4 Mo de jeunes valeurs. Alors dans une rafale, chaque appel commençant moins de 2 ms après la fin du
précédent, comme une boucle ou une file de connexions, le domain d'un appel attend le suivant : 5 000 appels à la suite coûtent 13 µs par appel [10, 17] au lieu de 104 [97, 214] (médianes de 21 exécutions alternées, charge 8,8 à 9,3). Un appel seul
lance toujours un domain qui part une fois fini, et un programme qui n'appelle jamais lentement n'en a aucun. Un domain
qui attend prend part à chaque stop of the world du garbage collector, et la collecte du vieux tas va environ deux fois
moins vite tant qu'il attend (le manuel d'OCaml, chapitre "Parallel programming" ; Sivaramakrishnan et al.,
*Retrofitting Parallelism onto OCaml*, 2020) : attendre plus longtemps coûterait de la mémoire. Des rafales de 100 appels
toutes les 0,3 s dans un programme qui change sans cesse 20 000 listes, pendant 3 s : un domain qui attend 50 ms après
chaque rafale a porté son vieux tas de 4,0 à 6,0 millions de mots au plus, 2 ms de 4,0 à 4,0, et 126 collectes du jeune
tas au lieu de 1 040. `slow` est pour des appels d'une milliseconde ou plus, ou pour beaucoup à la suite.

## C++

Le C++ n'a pas de forme binaire stable, pas d'[ABI](glossary.md#abi) (la façon dont le code compilé passe ses arguments
et range ses données) : [std/cpp] décrit donc ce qu'il faut atteindre, écrit une petite couche C pour cela, la compile une
fois avec le compilateur C++, et la charge. [cpp.Wrap] donne un dictionnaire de fonctions, avec `"Class.new"`,
`"Class.delete"` et `"Class.method"` pour une classe :

```cesia norun
(* demo.ce *)
use std/cpp
use std/io
use std/result

spec = {
  Name: "demo",
  Include: ["<vector>", "<numeric>"],
  Classes: [cpp.Class("Numbers", "std::vector<int>", [
    cpp.Method("push", ["i32"], "void", call = "push_back"),
    cpp.Method("count", [], "u64", call = "size")
  ])],
  Functions: [cpp.Fn("gcd", ["i64", "i64"], "i64", call = "std::gcd<long, long>")]
}

defn main()
  m = cpp.Wrap(spec, folder = "build", compiler = "g++")?
  xs = m["Numbers.new"]()
  m["Numbers.push"](xs, 5)
  io.Print(m["Numbers.count"](xs), m["gcd"](12, 18))
  m["Numbers.delete"](xs)
  result.Ok(missing)
end

main()!
```

### Le lancer

[cpp.Wrap] crée le dossier `build` s'il n'existe pas, y écrit la couche C, lance le compilateur, qui écrit la bibliothèque
à côté, et charge la bibliothèque. Le programme demande donc `exec` pour le compilateur, `read` et `write` sur `build`, et
`ffi` pour la bibliothèque qu'il a faite, par son chemin exact : `lib` et le `Name` de la spec (la description de ce qu'il
faut atteindre), puis `_cesia.so` :

```bash
cesia run --allow exec=g++,read=build,write=build,ffi=build/libdemo_cesia.so demo.ce
```

```text
1 6
```

[result.Unwrap] à la fin arrête le programme avec le message d'un `Err`, si le compilateur ou la bibliothèque échoue.

Il ne recompile que ce qui a changé. Une exception C++ devient une panic avec son message. [cpp.Source] donne le texte de
la couche C sans la compiler, pour lire ce que [cpp.Wrap] construirait.

## La suite

Vos programmes peuvent utiliser les bibliothèques du système. Le chapitre suivant, [Packages natifs](native.md), apporte du
nouveau code natif en OCaml, compilé une fois par l'auteur d'un package.
