# Cesia

Cesia est un petit langage pour résoudre directement de vrais problèmes. Servez-vous-en pour :

- un script qui nettoie un CSV ;
- un serveur web sur une base de données ;
- un programme qui pilote d'autres programmes.

Il démarre tout de suite et il est sûr par défaut, et quand quelque chose ne va pas, il dit quoi écrire.

```cesia
use std/io
io.Print("Hello from Cesia")
```

Ce livre enseigne Cesia depuis le début. Chaque exemple de ces pages a tourné quand le site a été construit, et le texte
en dessous est ce qu'il a affiché. Quand le site se construit, un exemple qui donne un autre résultat arrête la
construction : le livre ne peut donc pas s'écarter du langage.

## Les bases

Où trouver les premières choses dont vous avez besoin :

- Installer Cesia et lancer un premier programme : [Installer et lancer un premier programme](install.md).
- Commencer un projet avec `cesia new` : [Un projet](install.md#un-projet).
- Les nombres, les textes et les noms : [Valeurs et noms](values.md).
- `if`, `for` et `while` : [Choix et boucles](choices.md).
- Écrire une fonction : [Fonctions](functions.md).
- Les listes : [Listes et arrays](lists.md). Des valeurs sous des noms : [Maps](maps.md). Les textes : [Textes](texts.md).
- Traiter une erreur : [Erreurs](errors.md).
- Lire et écrire un fichier : [Fichiers](files.md).
- Lire et écrire du JSON ou du CSV : [JSON et CSV](json.md).
- Faire un serveur web, avec ses routes : [Une application](http.md#une-application).
- Appeler une API web : [Le client](http.md#le-client).
- Garder des données dans une base : [SQLite](sqlite.md).
- Tester votre code : [Les fonctions de test](tests.md#les-fonctions-de-test).
- Tout cela dans un seul programme, un petit service web : [Un vrai programme](project.md).

## Comment le lire

- La première fois, lisez les chapitres dans l'ordre : chacun se sert de ce que les précédents ont montré.
- Tapez les exemples vous-même, dans un fichier ou dans votre éditeur. Changez-les et relancez-les : c'est la façon la plus
  rapide d'apprendre.
- Un nom dans le texte mène à sa page dans la référence : [io.Print], par exemple, ou le mot-clé [match].
- Appuyez sur `/` pour chercher, sur `n` et `p` pour tourner les pages, et sur `?` pour voir toutes les touches.

## Sommaire

1. [Installer et lancer un premier programme](install.md) : Cesia sur votre machine, un premier programme, un projet.
2. [Valeurs et noms](values.md) : les nombres, les textes, true et false, missing, et comment marchent les noms.
3. [Textes](texts.md) : couper, joindre et chercher dans les textes.
4. [Listes et arrays](lists.md) : à partir de 1, les ranges, le tri, les sommes et les matrices.
5. [Choix et boucles](choices.md) : `if`, `for`, `while` et `match`.
6. [Fonctions](functions.md) : vos propres fonctions, et celles qui prennent des fonctions.
7. [Maps](maps.md) : des valeurs sous des noms, compter, des dictionnaires imbriqués.
8. [Structs](structs.md) : des formes déclarées une fois, les valeurs par défaut, les méthodes, `From` et `Fields`.
9. [Erreurs](errors.md) : `Ok` et `Err`, `?` et `!`, les étapes sur des résultats, et les bugs.
10. [Types](types.md) : les types sur les champs, les paramètres et les résultats, `?` pour une valeur absente, les
    interfaces.
11. [Packages](packages.md) : `use`, les dossiers comme packages, `cesia.toml`, les tâches, le code d'autres projets.
12. [Annotations](annotations.md) : des étiquettes au-dessus des définitions, `Collect` et `Wrap` en elles,
    `program.Collected`, et les services par nom avec `std/inject`.
13. [Permissions](permissions.md) : `--allow`, `--limit`, et les permissions d'une tâche.
14. [Fichiers](files.md) : lire, écrire, les dossiers et les chemins, les arguments et les flags, les autres programmes,
    l'horloge et l'heure locale.
15. [Données](data.md) : les comprehensions, les groupes, les comptes et les rangs, les tables de colonnes tirées d'un
    fichier CSV, les échantillons au hasard.
16. [Nombres et algorithmes](numbers.md) : std/math, std/num et LAPACK, les algorithmes classiques, les sets, les queues
    et les heaps, et ce que chacun coûte.
17. [Graphiques](graphs.md) : courbes, points, barres, histogrammes, cartes de chaleur et densités comme
    valeurs, et leurs animations, dessinés en SVG, et la méthode que suit chaque étape.
18. [Objets 3D](3d.md) : des pièces faites de triangles, boîtes, cylindres, cônes, sphères et fichiers STL, déplacées
    et tournées, éclairées et ombrées, avec leurs arêtes et une caméra, comme les montre un logiciel de CAO, et comment
    marche chaque étape.
19. [Méthodes numériques](numerical.md) : le zéro d'une fonction, son minimum, les équations différentielles, les
    intégrales et les systèmes sparse (dont la matrice est presque toute faite de zéros), avec ce que promet chaque
    méthode.
20. [Statistiques](statistics.md) : les lois de probabilité comme valeurs, leurs densités, leurs queues,
    leurs quantiles et leurs tirages, les moyennes de Monte-Carlo avec leur intervalle, les fonctions spéciales en
    dessous, avec ce que promet chaque méthode.
21. [JSON et CSV](json.md) : lire, écrire, et vérifier ce qui arrive ; CBOR, les données binaires des passkeys.
22. [HTTP](http.md) : un serveur web avec des routes et du JSON, testé sans le réseau, les live screens (des pages
    qui changent d'elles-mêmes), et le client.
23. [Cryptographie](crypto.md) : les hashes, les mots de passe, le chiffrement avec une clé ou pour quelqu'un, les
    signatures, grâce à libsodium, et le RSA et l'ECDSA des ID tokens et des passkeys, grâce à OpenSSL.
24. [Fibers](fibers.md) : plusieurs choses à la fois, `Spawn`, `Wait`, `Pmap` et les channels.
25. [SQLite](sqlite.md) : les tables, les lignes, les queries avec `?`, les transactions et les lignes comme structs.
26. [Serveurs SQL](sql.md) : PostgreSQL, MySQL et MariaDB par les mêmes appels, choisis par l'URL ; les erreurs
    avec un seul jeu de codes, les transactions qu'on relance, les lots, COPY, les notifications, et un TLS qu'un man in
    the middle ne peut pas défaire.
27. [Tests](tests.md) : les exemples dans la documentation, les fonctions de test, les propriétés, les snapshots,
    `cesia test`, et un site pour votre projet.
28. [Le prompt et le debugger](debug.md) : `--repl` à côté d'un programme qui tourne, les breakpoints, les arrêts sur
    erreur, corriger et continuer.
29. [Cells](cells.md) : un notebook (du code coupé en cells, des morceaux qui ont chacun leur résultat) dans un fichier
    `.ce`, des cells qui tournent de nouveau quand ce qu'elles lisent change, une session, des sliders (des curseurs), et
    une page à partager.
30. [Compiler vers WebAssembly](wasm.md) : `cesia build --target wasm`, un programme dans une page et dans Node avec
    la même sortie et les mêmes erreurs, ce qu'il compile, et comment.
31. [C et C++](c.md) : les bibliothèques du système, leurs types, la mémoire, les callbacks, et le C++ à travers une couche
    C.
32. [Packages natifs](native.md) : le moteur d'un package en OCaml, compilé une fois, sa permission, et comment en écrire
    un.
33. [Un vrai programme](project.md) : un service web de notes sur SQLite, avec ses tests, de `cesia new` jusqu'à un
    serveur.
34. [Résoudre un vrai problème](duplicates.md) : quels fichiers d'un dossier sont des doublons, en sept étapes, de la
    première mesure à la preuve que c'est résolu : les propriétés et la borne des anniversaires.
35. [Images](images.md) : des photos et des dessins lus, réduits, recadrés, tournés, marqués et écrits dans les formats
    du web, sans leur lieu sauf si on le garde, par libvips dans un worker qu'un fichier hostile ne peut pas quitter.

Annexes, pour chercher quelque chose :

- [Commandes](commands.md) : chaque commande de `cesia` et chaque option.
- [Éditeurs](editors.md) : les erreurs, la documentation et les définitions dans Neovim, Helix et Emacs, grâce à
  `cesia lsp`.
- [cesia.toml](toml.md) : chaque table et chaque clé du fichier d'un projet.
- [Variables d'environnement](env.md) : celles que Cesia lit.
- [Messages d'erreur](messages.md) : chaque message que Cesia peut afficher, d'où il vient, et quoi faire.
- [Modules pour les outils](tools.md) : std/cesia, std/syntax, std/columns, std/sqlite3, std/vips et std/debug, avec lesquels les
  propres outils de Cesia sont écrits.
- [PostgreSQL](postgresql.md) et [MySQL et MariaDB](mysql.md) : ce que std/sql fait sur chaque serveur, son URL, ses
  logins, ses types et ce que lui seul a.
- [Sous le capot](internals.md) : un court regard à l'intérieur de Cesia, pour les curieux : le chemin d'un programme,
  les maps, le JIT, les fibers, le serveur sur chaque cœur et le démarrage.
- [Mots](glossary.md) : les noms des idées de ce livre, tels que les programmeurs les disent, chacun avec son chapitre.
- [Références](references.md) : les articles, les standards et les livres que Cesia suit, chacun avec ce qu'il en a pris.

La référence, sous [Référence](ref/index.html), liste chaque module, chaque nom et chaque mot-clé, chacun avec ses exemples.
