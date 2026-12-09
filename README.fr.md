# Cesia

Cesia est un petit langage pour résoudre directement de vrais problèmes : un script qui nettoie un CSV, un serveur web sur
une base de données, un programme qui pilote d'autres programmes. Il démarre tout de suite, il est sûr par défaut, et quand
quelque chose ne va pas, il dit quoi écrire.

**Documentation : https://www-celestial.github.io/cesia-lang/fr/** (en anglais : https://www-celestial.github.io/cesia-lang/)

## Installer

Sous Linux et macOS :

```bash
curl --proto '=https' --tlsv1.2 -fsSL https://raw.githubusercontent.com/www-celestial/cesia-lang/main/install.sh | sh
```

Sous Windows, dans PowerShell : `irm https://raw.githubusercontent.com/www-celestial/cesia-lang/main/install.ps1 | iex`.

Une release apporte toutes les bibliothèques C dont elle se sert : rien d'autre ne s'installe à la main, et
`cesia upgrade` prend plus tard la suivante. [Installer et lancer un premier programme](docs/fr/book/install.md) donne les
détails, et comment construire Cesia à partir de ses sources.

## Un premier programme

Un serveur web qui dit bonjour. Écrivez-le dans `hello.ce` :

```cesia
use std/http

app = http.App() then http.Get("/hello/:name", r -> http.Plain("Hello, $(r.Params.name)!"))
http.Serve(app, port = 8080)!
```

Lancez-le, avec le droit d'écouter sur le port 8080 et rien de plus :

```bash
cesia run --allow net=:8080 hello.ce
```

Puis, depuis un autre terminal, `curl http://localhost:8080/hello/Ana` répond `Hello, Ana!`. Sans `--allow`, un
programme ne peut toucher ni au réseau, ni à vos fichiers, ni à d'autres programmes : Cesia l'arrête à cette ligne et dit
quoi ajouter.

`cesia check hello.ce` lit un programme et dit ce qui ne va pas, sans l'exécuter. Chaque erreur a un code, comme `E0701`
pour une permission qui manque, et `cesia explain E0701` dit ce qu'il veut dire et comment la corriger.

## Comment il s'insère

Cesia est le langage d'une petite famille d'outils qui travaillent ensemble, chacun écrit en Cesia.
[Cepheus](https://www-celestial.github.io/cepheus/) est la base de données,
[Centauri](https://www-celestial.github.io/centauri/) le framework web posé dessus, et
[Ceres](https://www-celestial.github.io/ceres/) dessine l'interface, dans un navigateur ou dans une fenêtre.
[Cemacs](https://www-celestial.github.io/cemacs/) est un éditeur fait pour Cesia, et
[Ceti](https://www-celestial.github.io/ceti/) teste les apps web dans Firefox. D'autres éditeurs marchent aussi :
[Éditeurs](docs/fr/book/editors.md) dit comment régler Neovim, Helix ou Emacs avec `cesia lsp`.

## Pour aller plus loin

- [Le livre](docs/fr/book/index.md) enseigne Cesia depuis le début, un court chapitre à la fois, et sa référence a une
  page pour chaque nom, chacune avec des exemples qui ont tourné quand le site a été construit. `cesia doc list.Sort`
  affiche une page dans le terminal.
- [Un vrai programme](docs/fr/book/project.md) : un service web de notes sur SQLite, avec ses tests, de `cesia new`
  jusqu'à un serveur.
- [`CHANGELOG.md`](https://github.com/www-celestial/cesia-lang/blob/main/CHANGELOG.md) dit ce qu'apporte chaque version.

Linux sur x86-64 est là où Cesia est le plus essayé ; chaque release fait tourner ses tests sous Linux et macOS, et Windows
est construit mais pas encore testé. Cesia est sous licence MIT : voir
[`LICENSE`](https://github.com/www-celestial/cesia-lang/blob/main/LICENSE).
