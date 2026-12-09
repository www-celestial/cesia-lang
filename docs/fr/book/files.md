# Fichiers

Dans ce chapitre, votre programme travaille avec la machine : il lit et écrit des fichiers, crée et liste des dossiers,
défait leurs chemins, prend des arguments et des flags (des options) sur sa ligne de commande, lance d'autres programmes,
et lit l'horloge. L'essentiel est dans [std/sys]. Chacune de ces actions est un [side effect](glossary.md#side-effect),
un changement hors du programme : chaque fonction dit donc la permission dont elle a besoin. Les exemples tournent avec
`--allow read,write`, dans un dossier qui contient `todo.txt` :

```text
buy bread
call Bo
water the plants
```

## Lire un fichier

[sys.Read] donne le texte d'un fichier dans un `Ok`, ou un `Err` si elle ne peut pas : le fichier n'est pas là, ou c'est
un dossier.

```cesia allow=read
use std/sys
sys.Read("todo.txt") -->
sys.Read("nothing.txt") -->
```

### Dans une fonction

Un script (un petit programme qu'on lance tel quel) écrit au premier niveau de son fichier ne peut pas utiliser `?`, qui
sort d'une fonction. Dans une fonction, `?` fait suivre l'erreur, comme l'a montré le chapitre [Erreurs](errors.md) :

```cesia allow=read
use std/result
use std/text
defn tasks(file)
  body = sys.Read(file)?
  result.Ok(text.Lines(body))
end
tasks("todo.txt") -->
```

Pour un fichier livré avec votre programme, où un `Err` serait un bug, [result.Unwrap] suffit :

```cesia allow=read
use std/value
value.Len(text.Lines(sys.Read("todo.txt")!)) -->
```

## Écrire

[sys.Write] remplace le contenu d'un fichier, et crée le fichier s'il n'est pas là. [sys.Append] ajoute à sa fin. Les
deux donnent `Ok(missing)` quand tout s'est bien passé, puisqu'il n'y a rien de plus à dire :

```cesia allow=read,write
sys.Write("done.txt", "buy bread\n") -->
sys.Append("done.txt", "call Bo\n") -->
text.Lines(sys.Read("done.txt")!) -->
```

Un texte de plusieurs lignes s'écrit tel quel : finissez chaque ligne par `\n`, ou joignez-les avec [text.Join].

### Remplacer un fichier sans risque

[sys.Write] vide le fichier, puis écrit le texte. Si le programme ou la machine s'arrête entre les deux, le fichier reste
coupé avant sa fin. Pour remplacer un fichier qu'on ne doit jamais voir à moitié écrit, comme une configuration ou un
état enregistré, écrivez le nouveau texte dans un autre fichier, puis renommez-le par-dessus l'ancien avec
[sys.Rename] : sur Linux et macOS, un renommage dans un même file system (la façon dont un disque range ses fichiers) est
*atomique*, fait d'un seul coup : un lecteur trouve donc soit l'ancien fichier, soit le nouveau, jamais un mélange.

```cesia allow=read,write
sys.Write("todo.txt.new", "buy bread\ncall Bo\nwater the plants\n") -->
sys.Rename("todo.txt.new", "todo.txt") -->
```

### Survivre à une coupure de courant

Un renommage est atomique pour les programmes qui tournent, mais pas encore sur le disque : le système garde en mémoire
ce qu'un programme écrit, dans son [page cache](glossary.md#page-cache), et l'écrit plus tard sur le disque, Linux dans
les 30 secondes environ par défaut. Une coupure de courant pendant ce temps peut le perdre, même après que [sys.Write] et
[sys.Rename] ont dit `Ok` : on peut trouver le fichier vide ou coupé avant sa fin. Avec `sync = true`, [sys.Write] ne
donne son `Ok` qu'une fois le texte sur le disque. Elle appelle [fsync](glossary.md#fsync), l'appel système qui ne rend
la main qu'une fois que le disque tient les données d'un fichier, sur le fichier, puis sur le dossier, qui garde le nom
du fichier (sur Windows, celui du fichier suffit). Un enregistrement qui doit survivre à une coupure de courant écrit
ainsi le nouveau fichier, puis le renomme :

```cesia allow=read,write
sys.Write("todo.txt.new", "buy bread\ncall Bo\nwater the plants\n", sync = true) -->
sys.Rename("todo.txt.new", "todo.txt") -->
```

Après une coupure de courant, le nouveau texte entier est dans `todo.txt`, ou encore dans `todo.txt.new` à côté de
l'ancien `todo.txt` quand le renommage n'a pas atteint le disque : jamais une partie de ce texte, sur les file systems à
*journaling* d'aujourd'hui (ext4, XFS, btrfs, APFS, NTFS), qui écrivent d'abord chaque changement d'un dossier dans un
journal, pour qu'il soit fait en entier ou pas du tout. Le prix est le temps que prend le disque : sur la machine de
[Vitesse](speed.md#textes-et-fichiers), 2,6 ms pour un fichier d'une ligne contre 0,04 ms sans, et 44 ms pour 16 MB
contre 3,5, les mêmes temps que Python, Node et Go avec leur propre fsync, puisque tous attendent le même disque. Un crash
du programme seul, sans `sync`, ne perd rien : ce qu'il a écrit est dans la mémoire du système, qui continue vers le
disque ; seule une panne du système ou du courant peut le perdre.

### Garder ses droits

Le fichier renommé par-dessus l'ancien est un nouveau fichier : il a le mode d'un nouveau fichier, 0644 moins l'umask,
et le groupe de la personne, pas ceux du fichier qu'il remplace. [sys.Write] lui donne ceux de l'ancien avec `mode` et
`group`, que [sys.Stat] donne comme `Mode` et `Group`. Elle les pose sur le fichier dès qu'il est ouvert, avant que le
texte y soit, si bien que le texte n'est jamais dans un fichier aux autres droits, et le renommage met à l'ancien nom un
fichier aux anciens droits : c'est ainsi qu'un éditeur enregistre. Seul un groupe dont la personne fait partie peut être
donné, comme avec `chgrp` ; un autre donne un `Err`, et un fichier qui était là garde son texte. Avec `new = true`,
[sys.Write] ne fait qu'un nouveau fichier : un fichier ou un lien déjà au chemin donne un `Err`, et reste tel quel, si
bien que personne ne peut mettre d'abord un lien au nom du nouveau fichier pour que l'enregistrement écrive à travers.

```cesia allow=read,write
old = sys.Stat("todo.txt")!
sys.Write("todo.txt.new", "buy bread\ncall Bo\nwater the plants\n", sync = true, mode = old.Mode, group = old.Group, new = true) -->
sys.Rename("todo.txt.new", "todo.txt") -->
sys.Stat("todo.txt")!.Mode == old.Mode -->
```

## Dossiers

[sys.Mkdir] crée un dossier et les dossiers au-dessus de lui. [sys.List] donne les noms d'un dossier, triés.
[sys.Rename] déplace un fichier ou un dossier, et [sys.Remove] supprime un fichier ou un dossier vide :

```cesia allow=read,write
sys.Mkdir("archive/2026") -->
sys.Rename("done.txt", "archive/2026/done.txt") -->
sys.List(".") -->
sys.List("archive/2026") -->
sys.Remove("archive/2026/done.txt") -->
```

[sys.RemoveTree] supprime un dossier et tout ce qu'il contient, comme `rm -r`. Il ne suit jamais un lien symbolique : un
lien à l'intérieur est supprimé lui-même, jamais ce vers quoi il pointe, et un chemin qui est un lien supprime le lien
seul. Il parcourt l'arbre par les dossiers qu'il garde ouverts, jamais par des chemins refaits, si bien qu'un autre
programme qui remplace un dossier par un lien pendant qu'il travaille ne peut pas l'emmener hors du dossier : sur Linux et
macOS, rien au-dehors n'est touché. Le premier fichier qu'il ne peut pas supprimer l'arrête, avec un `Err` qui nomme ce
fichier :

```cesia allow=read,write
sys.Mkdir("old/2025") -->
sys.Write("old/2025/notes.txt", "done") -->
sys.RemoveTree("old") -->
sys.Exists("old") -->
```

[sys.CopyTree] copie un dossier et tout ce qu'il contient, comme `cp -rp` : chaque fichier avec son mode et ses heures,
chaque lien symbolique refait, jamais suivi. Un dossier qui est déjà là reçoit ce qu'il copie, chacun de ses fichiers
remplacé en entier, sous un nom à lui jusqu'à ce que sa copie soit complète. Il parcourt les deux dossiers par les
dossiers qu'il garde ouverts, comme [sys.RemoveTree], si bien qu'un dossier remplacé par un lien pendant qu'il travaille,
dans l'un ou l'autre, n'emmène aucune lecture ni aucune écriture hors d'eux. [sys.Copy] copie un seul fichier ; avec
`new = true`, il n'en fait qu'un nouveau, et ce qui est déjà au chemin, un lien aussi, donne un `Err`, pour que personne
ne puisse y mettre un lien à travers lequel il écrirait :

```cesia allow=read,write
sys.Mkdir("photos/2026") -->
sys.Write("photos/2026/beach.jpg", "jpg") -->
sys.CopyTree("photos", "backup") -->
sys.Read("backup/2026/beach.jpg") -->
sys.Copy("photos/2026/beach.jpg", "backup/2026/beach.jpg", new = true) then result.IsErr() -->
sys.RemoveTree("backup") -->
sys.RemoveTree("photos") -->
```

### À vous seul

Un nouveau dossier peut être ouvert et listé par tous ceux qui utilisent la machine, et un nouveau fichier lu par tous :
seul leur propriétaire peut les changer (leurs *modes*, les droits que le système note sur chacun, 0755 et 0644, le
disent). Pour ce qui ne regarde personne d'autre, comme des clés, une session ou le profil d'un navigateur,
`private = true` les rend à leur propriétaire seul, 0700 et 0600 : personne d'autre ne peut lister le dossier, y entrer,
ni lire le fichier. [sys.Mkdir] rend ainsi chaque dossier qu'il crée, et le dernier s'il existait déjà (un programme qui
l'avait ouvert avant peut encore lister les noms qu'il contient). [sys.Write] met le texte dans un nouveau fichier fait
ainsi, à côté de l'ancien, puis lui donne le nom de l'ancien : qui avait ouvert l'ancien fichier garde l'ancien texte, et
un lien symbolique (un nom qui renvoie à un autre fichier) à ce nom est remplacé, ce vers quoi il menait restant tel
quel. Un dossier ou un fichier qui appartient à quelqu'un d'autre donne un `Err` et reste tel qu'il était.

```cesia allow=read,write
sys.Mkdir("keys", private = true) -->
sys.Write("keys/token", "s3cret", private = true) -->
```

Sur Windows, un fichier prend les droits du dossier qui le contient, et le dossier de chaque personne est à elle seule :
`private` n'y change rien, gardez donc ces fichiers dedans.

### Exists et Stat

[sys.Exists] demande si un chemin existe, et [sys.Stat] en dit plus : la taille en octets, l'heure du dernier
changement, s'il s'agit d'un dossier, d'un fichier ou d'un lien, son mode, et à qui il est : `Owner` et `Group`, les
numéros de son utilisateur et de son groupe (0 sur Windows, où un fichier n'a pas de tels numéros).

```cesia allow=read
sys.Exists("todo.txt") -->
info = sys.Stat("todo.txt")!
info.Size -->
info.IsDir -->
```

## Chemins

[std/path] défait un chemin sans toucher au disque : [path.Base] est sa dernière partie, [path.Dir] le dossier qui le
contient, [path.Ext] l'extension avec son point, [path.Stem] la dernière partie sans elle. [path.Join] met un nom après
un dossier :

```cesia
use std/path
path.Base("photos/2026/beach.JPG") -->
path.Dir("photos/2026/beach.JPG") -->
path.Ext("photos/2026/beach.JPG") -->
path.Stem("photos/2026/beach.JPG") -->
path.Join("photos/2026", "beach.jpg") -->
```

Un chemin s'écrit avec `/`, sur Windows aussi, qui l'accepte aussi bien que `\`. [path.IsAbsolute] distingue un chemin
qui part du sommet, `/` ou un lecteur comme `C:`, d'un chemin relatif au dossier courant :

```cesia
path.IsAbsolute("/tmp/a.txt") -->
path.IsAbsolute("photos/a.jpg") -->
```

[path.Abs] donne le chemin absolu d'un chemin : le dossier courant devant lui, ses `.` et `..` retirés. Il ne lit rien
sur le disque, donc un lien symbolique reste tel qu'il est écrit. Comme il dit où le programme tourne, il demande la
permission de lire ce chemin :

```cesia allow=read
path.IsAbsolute(path.Abs("todo.txt")) -->
path.Abs("archive/../todo.txt") == path.Abs("todo.txt") -->
```

### Tous les fichiers sous un dossier

[sys.List] donne les noms d'un seul dossier. [sys.Walk] descend dans les dossiers qu'il contient, et donne le chemin de
chaque fichier, dans l'ordre. Un lien symbolique est listé, jamais suivi : un lien ne peut donc pas le faire tourner en
rond :

```cesia allow=read,write
use std/list
sys.Write("archive/2026/june.txt", "sold 3\n") -->
sys.Walk("archive") -->
list.Filter(p -> path.Ext(p) == ".txt", sys.Walk(".")!) -->
```

Ensemble, ces fonctions renomment un arbre entier. Celle-ci donne à chaque photo d'un dossier l'extension `.jpg`, en
minuscules :

```cesia norun
use std/path
use std/sys
use std/text
use std/list
defn renamePhotos(folder)
  for p in list.Filter(p -> text.Lower(path.Ext(p)) == ".jpeg", sys.Walk(folder)?)
    sys.Rename(p, path.Join(path.Dir(p), "$(path.Stem(p)).jpg"))?
  end
  result.Ok(missing)
end
```

## Arguments

[sys.Args] contient les mots écrits après le fichier sur la ligne de commande, sous forme de textes :

```bash
cesia run --allow read count.ce todo.txt done.txt
```

```cesia norun
(* count.ce *)
use std/sys
use std/io
use std/result
use std/text
use std/value

for file in sys.Args
  n = value.Len(text.Lines(sys.Read(file)!))
  io.Print(file, n)
end
```

### Flags

Les flags d'une ligne de commande, `-v` ou `--max 5`, se lisent avec [flags.Parse]. Elle prend les valeurs par défaut,
qui disent ce que prend chaque flag, et les mots ; elle donne les flags et les autres mots. `false` en fait un
interrupteur, un flag présent ou absent, un nombre ou un texte prend une valeur, et un flag que les valeurs par défaut ne
nomment pas est un `Err` qui dit quels flags existent :

```cesia
use std/flags
args = ["-i", "--max", "2", "bread", "todo.txt"]
a = flags.Parse({i: false, max: 0}, args)!
a.Flags -->
a.Words -->
flags.Parse({i: false, max: 0}, ["--min", "2"]) -->
```

Un nom d'une lettre s'écrit avec un tiret, un nom plus long avec deux : `maxCount` est `--max-count`, ce que donne
[flags.Name] : `flags.Name("maxCount")` vaut `"--max-count"`. Dans un programme, les mots sont [sys.Args] :
`flags.Parse({i: false, max: 0}, sys.Args)`.

## La standard input et l'exit code

[sys.ReadInput] donne tout ce que le programme reçoit sur sa
[standard input](glossary.md#standard-input-and-output) (le texte qu'il lit, depuis le terminal ou un pipe), pour qu'il
puisse se placer dans un pipe du shell (un tuyau qui relie la sortie d'un programme à l'entrée d'un autre) ;
`sys.ReadInput(10)` ne donne que les 10 octets suivants, pour un programme qui répond à chaque message dès qu'il arrive.
[sys.Exit] termine le programme tout de suite avec un [exit code](glossary.md#exit-code) : 0 dit que tout s'est bien
passé, un autre nombre que quelque chose a échoué, pour le shell ou le script qui l'a lancé.

```bash
cat sales.csv | cesia run lines.ce
```

```cesia norun
(* lines.ce: how many lines came in, and code 1 when none did *)
use std/sys
use std/io
use std/result
use std/text
use std/value

input = sys.ReadInput()!
n = value.Len(text.Lines(input))
io.Print(n, "lines")
if n == 0
  io.PrintError("lines: nothing came in")
  sys.Exit(1)
end
```

[io.PrintError] écrit comme [io.Print], mais sur la [standard error](glossary.md#standard-input-and-output), une seconde
sortie pour ce qui n'a pas marché : ce qui a mal tourné arrive à l'écran même quand la sortie va dans un fichier ou un
pipe, comme dans `cesia run lines.ce < sales.csv > count.txt`.

![Un terminal : lines.ce du chapitre Fichiers compte les lignes de sales.csv dans un pipe et finit avec le code 0 ; sans rien en entrée, il affiche 0 lines, écrit lines: nothing came in sur la sortie d'erreur et finit avec le code 1 ; sa sortie envoyée dans count.txt, seul le fichier reçoit le compte.](../../book/images/files-streams-fr.svg)

## L'environnement

[sys.Env] lit une variable d'environnement, ou donne `missing`. Elle demande `--allow env`, ou `env=PORT` pour cette
variable seule :

```cesia norun
use std/text
use std/value
given = sys.Env("PORT")
port = if value.IsMissing(given) 8080 else text.Number(given) end
```

## Les autres programmes

[sys.Run] lance un programme jusqu'à sa fin et donne son exit code, ce qu'il a écrit, et ses erreurs. Elle demande
`--allow exec`, ou `exec=git` pour un seul programme. Les arguments sont une liste : aucun shell ne les lit, donc un nom
qui contient un espace ou un `;` reste un seul argument. Cela exclut la *shell injection* : avec un shell, comme le
`os.system` de Python, un fichier nommé `x; touch owned` donné en argument lancerait le `touch`, une seconde commande que
personne n'a écrite.

```cesia norun
use std/io
use std/result
r = sys.Run("git", args = ["log", "--oneline", "-3"])!
if r.Code == 0
  io.Print(r.Out)
else
  io.Print("git failed:", r.Err)
end
```

### Les programmes qui continuent de tourner

`input` donne au programme un texte à lire, `dir` le dossier où il tourne, et `timeout` l'arrête après un nombre de
secondes, avec chaque programme qu'il a lancé, comme les commandes d'un shell. Un programme nommé par son chemin, comme
`./build.sh`, est celui du dossier de ce programme-ci, celui que permet `exec=./build.sh`, même quand `dir` nomme un
autre dossier. Pour un programme qui continue de tourner, un serveur ou un shell, [sys.Start] donne un processus (un
programme en cours d'exécution) dans lequel écrire et qu'on lit pendant qu'il tourne, avec [sys.WriteInput],
[sys.ReadOutput] et [sys.WaitExit] ; [sys.CloseInput] ferme son entrée, comme la fin d'un fichier, et [sys.Stop] lui
demande de finir, avec le signal TERM. Son `dir` est le dossier où il tourne, comme pour [sys.Run].

Les programmes lancés ainsi suivent leur programme quand celui-ci reçoit un signal d'arrêt. TERM, qu'un gestionnaire de
services envoie à ce programme seul, est transmis à chacun d'eux. INT et HUP viennent d'un terminal, qui les envoie à
chaque programme qu'il fait tourner : ils atteignent d'eux-mêmes les programmes lancés, mais un [sys.Run] avec un
`timeout`, qui tourne à part, les reçoit de Cesia. Un programme qui ne fait pas tourner de serveur finit alors tout de
suite, comme s'il n'avait lancé aucun programme ; un programme qui en fait tourner un s'arrête comme le dit le chapitre
[HTTP](http.md#arrêter). Sous `cesia test`, ils finissent aussi avec le test qui les a lancés, comme le dit le chapitre
[Tests](tests.md).

Avec `--watch`, un programme qui doit enregistrer son état avant de finir prend lui-même les signaux :
[sys.TakeStops]`(true)` fait que TERM et INT ne le terminent plus, et [sys.StopAsked] dit si l'un d'eux est arrivé
depuis son dernier appel, pour que le programme finisse de lui-même ; [sys.TakeStops]`(false)` les rend.

## L'horloge

[sys.Now] donne l'heure en secondes depuis 1970, en UTC, sous forme d'un float (un nombre à virgule) avec les
microsecondes : la *wall clock* du système (l'heure du jour), que le système peut avancer ou reculer, comme quand il se
corrige par le réseau. La différence de deux de ces valeurs chronomètre un morceau de code, tant que l'horloge n'est pas
réglée entre-temps. [sys.Sleep] attend, et laisse pendant ce temps tourner les autres fibers (les fonctions qui tournent
à côté des autres dans le même programme) :

```cesia
start = sys.Now()
sys.Sleep(0.05)
sys.Now() - start >= 0.05 -->
```

### Dates

Pour les dates, [std/date] a une struct [date.Date] (une valeur aux champs déclarés), en UTC sauf si son `Offset` dit
autre chose, et les fonctions qui vont avec :

```cesia
use std/date
d = date.Date(2026, 11, 6, 14, 30)
date.Format(d) -->
date.Weekday(d) -->
date.AddDays(30, d) then date.FormatDate() -->
date.DaysBetween(d, date.Date(2026, 12, 25)) -->
date.Parse("2026-12-25") -->
```

### Ici et maintenant

[date.Local] donne la date d'un instant sur l'horloge de cette machine, avec l'`Offset` de son fuseau horaire, en
secondes d'avance sur UTC ; [date.Format] l'écrit, et [date.Parse] la relit. [date.Utc] donne le même instant en UTC, et
[date.ToUnix] des deux est le même :

```cesia
here = date.Local(sys.Now())
date.Format(here) -->
date.ToUnix(here) == date.ToUnix(date.Utc(here)) -->
date.Parse("2026-11-06T14:30:00+03:00") then result.MapOk(date.Utc) then result.MapOk(date.Format) -->
```

Le fuseau horaire est celui du système : `TZ=Asia/Tokyo cesia run app.ce` fait tourner un programme à l'heure de Tokyo.

[date.FromUnix] donne la date en UTC d'un nombre de secondes depuis 1970, [date.AddSeconds] déplace une date d'un nombre
de secondes sur sa propre horloge, [date.DaysInMonth] et [date.IsLeap] répondent pour le calendrier. Le calendrier est
le calendrier *grégorien proleptique*, les règles d'aujourd'hui prolongées avant 1582, avec les jours comptés par les
algorithmes de Howard Hinnant :

```cesia
date.FromUnix(86400) then date.FormatDate() -->
date.AddSeconds(90, date.Date(2026, 1, 1)).Minute -->
date.DaysInMonth(2024, 2) -->
date.IsLeap(1900) -->
```

### Fuseaux horaires

Un offset dit où se tenait une horloge à un instant, pas où elle se tiendra : Paris a une heure d'avance sur UTC en hiver
et deux en été, et le jour où cela change est celui de la loi, qui change aussi. La *time zone database* de l'IANA
(tzdata) garde l'histoire et les règles de chaque lieu, sous des noms comme `Europe/Paris` ou `America/New_York`, et
chaque système en a une copie dans `/usr/share/zoneinfo`, qu'il met à jour. [date.Zone] en lit une, et demande
`--allow read=/usr/share/zoneinfo` ; [date.In] donne la date qu'un instant montre sur ses horloges, [date.AtZone]
l'instant d'une heure qu'elles montrent, [date.ZoneOffset] et [date.ZoneAbbreviation] l'offset et les lettres à un
instant :

```cesia norun
paris = date.Zone("Europe/Paris")!
york = date.Zone("America/New_York")!
noon = date.Date(2026, 7, 1, 12)
date.In(paris, noon) then date.Format()   (* "2026-07-01T14:00:00+02:00" *)
date.In(york, noon) then date.Format()   (* "2026-07-01T08:00:00-04:00" *)
date.AtZone(paris, date.Date(2026, 12, 24, 20)) then date.Format()   (* "2026-12-24T20:00:00+01:00" *)
date.ZoneAbbreviation(date.ToUnix(noon), paris)   (* "CEST" *)
```
Deux fois par an une horloge saute une heure ou en montre une deux fois. 02:30 n'existe pas à Paris le 29 mars 2026 :
[date.AtZone] la décale de l'heure sautée, à 03:30. 02:30 le 25 octobre vient deux fois, à l'heure d'été puis à l'heure
d'hiver : il donne la première, comme le font `ZonedDateTime` de Java et `zoneinfo` de Python. [date.NextChange] donne
l'instant du prochain changement, et [date.IsSummerTime] dit si l'heure d'été est en cours :

```cesia norun
date.AtZone(paris, date.Date(2026, 3, 29, 2, 30)) then date.Format()   (* "2026-03-29T03:30:00+02:00" *)
date.AtZone(paris, date.Date(2026, 10, 25, 2, 30)) then date.Format()   (* "2026-10-25T02:30:00+02:00" *)
date.NextChange(date.ToUnix(noon), paris) then date.FromUnix() then date.Format()   (* "2026-10-25T01:00:00Z" *)
```
Les exemples de cette section ne tournent pas quand le livre est construit, puisque ses pages ne peuvent lire que leur
propre dossier ; les mêmes exemples tournent dans la référence de chaque fonction, sous `cesia test`.

Un fichier de la base (le format TZif, [RFC 9636](references.md#textes-et-formats)) liste les changements d'un lieu
jusqu'à quelques décennies devant, puis finit par une règle sous la forme de la variable `TZ` de POSIX,
`CET-1CEST,M3.5.0,M10.5.0/3`, que [date.Zone] applique à chaque année suivante, comme le fait le package `time` de Go :
les horloges de 2150 sont celles de la loi d'aujourd'hui. [date.PosixZone] fait une zone d'une telle règle,
[date.FixedZone] une zone d'un offset fixe, [date.UtcZone] est UTC, et [date.ZoneNames] liste les noms que le système
connaît. Un nom est fait de lettres, de chiffres et de `/ _ - +`, et ne sort jamais du dossier : un nom donné par un
utilisateur se lit sans risque.

## Compresser

[std/compress] compresse et décompresse des octets dans les trois formats du web : gzip et deflate (zlib, RFC 1950 à
1952), brotli (RFC 7932) et zstd (RFC 8878), avec les bibliothèques du système, qu'une release apporte avec elle.
[compress.Open] les charge, et demande `--allow ffi=z,ffi=brotlienc,ffi=brotlidec,ffi=zstd`, ou la part de cela pour
les formats que vous demandez ; [compress.Encode] et [compress.Decode] travaillent sur un texte entier :

```cesia norun
use std/compress
z = compress.Open()!
packed = compress.Encode("gzip", text.Repeat(1000, "abc"), z)
text.ByteLength(packed) < 100   (* true: 3,000 bytes in a few dozen *)
compress.Decode("gzip", packed, z)! == text.Repeat(1000, "abc")   (* true *)
```
[compress.Decode] s'arrête à `most` octets produits (256 MiB sauf si vous dites autrement), avec un `Err` : un fichier
de quelques kilo-octets peut se décoder en gigaoctets (une *zip bomb*), donc un programme qui décode ce qu'on lui envoie
le borne. Il lit un fichier gzip de plusieurs membres, comme en fait `cat a.gz b.gz`, et des trames zstd les unes après
les autres. [compress.Encoder] et [compress.Decoder] travaillent morceau par morceau, pour un corps ou un fichier plus
grand que la mémoire, `Flush` donnant ce qui peut être décodé jusque-là : ce que fait
[http.Compress](http.md#compression) à une réponse en stream.

## La suite

Vos programmes lisent et écrivent les fichiers de la machine. Le chapitre suivant, [Données](data.md), travaille sur
beaucoup de valeurs à la fois : des listes d'enregistrements, des groupes, des comptes, des tables de colonnes.
