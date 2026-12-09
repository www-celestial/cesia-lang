# Sous le capot

Cette page est un court regard à l'intérieur de Cesia, pour les curieux : ce qui se passe entre le texte d'un programme et
ce qu'il affiche, et pourquoi un programme va plus vite à mesure qu'il tourne. Rien de tout cela n'est nécessaire pour
écrire des programmes. Le code est dans le dépôt, sous `src/`, et les [Références](references.md) donnent les articles
qu'il suit.

## Le chemin d'un programme

Cesia est un [interpréteur](glossary.md#interpreter-and-jit) écrit en OCaml, avec un JIT pour ce qui devient hot. Un
programme passe par ces étapes, chacune un module de `src/lib/` :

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
premières étapes et ses propres vérifications des appels et des types, et n'exécute jamais le programme.

![Le chemin de total = price * (1 + tax) dans Cesia : par fichier, quand le programme en a besoin, le lexer fait ses tokens, le parser son arbre de syntaxe et le resolver lie chaque nom à sa place ; par fonction, à son premier appel, l'inférence donne les types et le compilateur des closures OCaml ; quand elle devient chaude, le JIT l'écrit pour MIR, qui fait le code machine ; une garde qui échoue revient à l'interpréteur.](../../book/images/internals-path.svg)

## Value semantics et copy-on-write

Les valeurs de Cesia ont une *value semantics* : donner un second nom à une valeur, ou la passer à une fonction, agit comme
une copie, et un changement par un nom ne se voit jamais par l'autre.

```cesia
xs = [1, 2, 3]
ys = xs
ys[1] = 10
xs --> [1, 2, 3]
ys --> [10, 2, 3]
```

Copier une liste à chaque affectation serait lent, alors Cesia ne copie que quand il le faut : c'est le *copy-on-write*.
Écrire dans une liste, un struct ou une map qu'une seule place tient la change sur place ; écrire dans une valeur qu'un
second nom tient la copie d'abord, une fois. Ainsi une boucle qui remplit une liste qu'elle seule tient ne la copie jamais.

## Maps : une hash table, puis un hash trie

Une map, que Cesia appelle un dictionnaire, prend n'importe quel nombre ou texte comme clé et garde ses clés dans l'ordre
où elles sont arrivées. Son stockage, dans `src/lib/trie.ml`, a trois formes, et un programme n'en voit aucune : les mêmes
clés, valeurs, ordre, `==` et erreurs dans chacune.

- Jusqu'à 32 clés, un seul bloc : les clés à côté de leurs hashes, et les valeurs. Les maps faites à une même place du
  code partagent leur tableau de clés, comme les structs d'une même sorte partagent leur forme.
- Au-delà de 32 clés, tant qu'un seul nom tient la map, une hash table dans l'ordre d'insertion, comme le `dict` de
  Python.
- Une fois la map partagée puis écrite, par exemple par [dict.Put], un *hash array mapped trie* : la nouvelle map et
  l'ancienne partagent l'essentiel de leur mémoire, et une écriture ne copie qu'un chemin du trie.

![Une map m de 100 000 clés, puis dict.Put de la clé City : la nouvelle map copie les trois nœuds sur le chemin de la clé, la racine, le nœud de la place 17 et celui de la place 4, qui reçoit City inline, et partage le reste avec m, comme le nœud de la place 12 ; m ne change pas.](../../book/images/maps-trie-put.svg)

## Le JIT

Pendant qu'un programme tourne, les parties qui tournent souvent, les fonctions et les boucles *hot*, deviennent du code
machine : c'est le JIT, dans `src/jit/`. Vous n'écrivez rien pour cela, et un [type](types.md) ne rend jamais le code plus
rapide : le JIT trouve lui-même les types, dans ce que fait le programme. Les résultats, les erreurs et les limites sont
les mêmes que ceux de l'interpréteur, jusqu'au dernier chiffre.

Une fonction est hot après 1 000 appels, et une boucle après 10 000 à 20 000 tours. Le JIT est un plugin, chargé quand la
première fonction ou boucle devient hot, donc un programme qui ne devient jamais hot ne le paie jamais. Il tourne sur
x86-64, sous Linux, macOS et Windows ; sur arm64, comme les puces d'Apple, il est éteint pour l'instant, et les programmes
tournent dans l'interpréteur, avec les mêmes résultats.

### Ce qu'il produit

Le JIT traduit une fonction ou une boucle hot en instructions à lui, typées, sur des registres, et les donne à
[MIR](references.md), un petit compilateur écrit en C, qui fabrique le code machine. Ce qui devient du code machine :

- les boucles sur des nombres, et les tableaux de floats ou d'entiers lus et écrits par index ;
- les fonctions sur des nombres qui s'appellent entre elles, comme une récursion ;
- dans une boucle, les maps et les structs : lire leurs champs, calculer avec, en faire de nouveaux, les ranger dans une
  liste ;
- des fonctions entières, comme les handlers des routes d'un serveur, leurs champs lus par des caches à chaque place du
  code.

### Paris, guards et bails

Là où il ne peut pas prouver un type, le JIT parie sur ce qu'il a vu : que `p` reste un `Particle`, et `p.X` un float.
Chaque pari est un *guard*, un test dans le code machine. Quand un guard échoue, le programme continue dans l'interpréteur
à partir de cette instruction, chaque variable à sa place : un *bail*. La boucle retrouve son code machine au tour
suivant. La réponse est la même, un peu plus tard.

### Les appels à travers une valeur

Un appel d'une fonction tenue par une variable, comme `f(x)` où `f` vient d'une liste, peut atteindre une fonction
différente à chaque fois. L'interpréteur note les fonctions que chacun de ces appels a atteintes, quatre au plus, et le
code machine les teste tour à tour et appelle celle qui correspond. Un appel qui a atteint cinq fonctions ou plus reste
dans l'interpréteur.

### Ce qui reste dans l'interpréteur

- Les appels des fonctions écrites en OCaml, comme [text.Split] ou [json.Parse], quand ils reviennent trop souvent pour ce
  que le code autour calcule, et ceux qui attendent, comme sur le réseau.
- `for x in xs` sur les éléments d'une liste, et une closure appelée depuis le code machine.
- Dans une boucle, une instruction dans un if que le JIT ne sait pas faire, comme un `io.Print` : cette instruction seule
  passe par l'interpréteur, à chaque fois qu'elle tourne.
- Sous un debugger, une fonction qui contient un breakpoint, et le code que vous parcourez pas à pas.

### Le voir

`CESIA_JIT_SHOW=1` affiche ce qui est devenu du code machine, et pourquoi le JIT ne s'est pas chargé ; `--no-jit` lance
l'interpréteur seul, pour comparer :

```bash
CESIA_JIT_SHOW=1 cesia run app.ce
cesia run --no-jit app.ce
```

Voir [Variables d'environnement](env.md) et [Commandes](commands.md#cesia-run).

## Les fibers et le scheduler

Une [fiber](fibers.md) est une fonction qui tourne à côté des autres, dans le même programme, avec sa propre pile. Toutes
les fibers tournent sur un seul thread du système, une à la fois : elles se relaient, et ne tournent jamais au même
instant.

### Comment une fiber s'arrête et repart

Les fibers de Cesia sont les *effect handlers* d'OCaml 5. Une fiber qui doit attendre, un channel, un timer ou un socket,
confie la suite de son travail, sa *continuation*, à ce qu'elle attend, et le scheduler fait tourner une autre fiber. Quand
ce qu'elle attend est prêt, la fiber revient dans la file et repart à son tour. Une nouvelle fiber prend environ 2 Ko de
mémoire.

## Le serveur

[http.Serve] est écrit en Cesia, sur [std/net]. Une fiber accepte les connexions, et chaque connexion a sa propre fiber,
donc un client lent ne met en attente que la sienne.

### Sur chaque cœur

Un processus se sert d'un cœur. `cesia run --workers N` sert sur `N` processus, comme nginx : le premier processus ouvre le
listener et devient le superviseur, qui lance les workers et relance celui qui s'arrête ; chaque worker accepte ses
connexions sur ce listener, avec sa propre mémoire. Les tables, les rings et les métriques qu'un programme partage par
leur nom sont vus par chaque worker. `--workers cores` lance un worker par cœur logique.

## La mémoire et le garbage collector

Cesia ne libère pas la mémoire lui-même : c'est le garbage collector d'OCaml qui le fait. Il est générationnel : les
nouveaux blocs vont dans un petit tas, vidé souvent et vite, puisque la plupart meurent jeunes, et les autres sont
collectés petit à petit, donc un programme ne s'arrête jamais longtemps.

## Le démarrage

Un programme démarre tout de suite : Cesia lit un fichier quand le programme en a besoin pour la première fois, compile une
fonction à son premier appel, et ne charge le JIT que quand quelque chose devient hot.

## Le cache des packages chargés

Cesia garde la forme chargée de chaque package dans le dossier `cesia/load` du dossier des caches, `$XDG_CACHE_HOME`, ou
`~/.cache` sans cette variable. Au lancement suivant, un package dont les fichiers n'ont pas changé n'est pas relu depuis
son texte. Rien d'autre ne change : le même affichage, et les mêmes erreurs aux mêmes lignes. Le dossier peut être
supprimé à tout moment, comme tout cache.

## Recharger le code : --watch

Sous `cesia run --watch`, Cesia surveille les fichiers du programme. Un fichier changé est relu : s'il a une erreur,
l'ancien code reste et l'erreur s'affiche ; sinon ses fonctions et ses structs remplacent les anciens, et les valeurs et
les fibers du programme restent comme elles étaient.
