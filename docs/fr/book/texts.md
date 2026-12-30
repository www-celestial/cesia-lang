# Textes

Dans ce chapitre, vous défaites des textes, vous y cherchez, et vous en construisez de nouveaux : le travail de tous les
jours d'un script (un petit programme qu'on lance tel quel) qui lit des fichiers et écrit des rapports.

Un texte est une valeur comme un nombre, [immutable](glossary.md#immutability) : aucune fonction ne le change, chacune
donne un nouveau texte. Dans chaque fonction de ce chapitre, le texte sur lequel vous travaillez vient en dernier. La
partie qui dit quoi faire vient en premier.

## Longueur et casse

[value.Len] compte les caractères d'un texte, accents compris. [text.Upper] et [text.Lower] changent la casse
(majuscules ou minuscules), et [text.Trim] enlève les espaces et les fins de ligne aux deux bouts :

```cesia
use std/text
use std/value
value.Len("café") -->
text.Upper("hello") -->
text.Lower("SHOUT") -->
text.Trim("   padded   ") -->
```

Upper et Lower ne changent que de A à Z, comme le veulent les textes des protocoles : les noms des en-têtes, les hôtes,
les jetons. Pour chercher et comparer ce qu'écrivent les gens, `text.Fold` replie la casse de toutes les écritures, à la
façon d'Unicode : `text.Fold("ÉLODIE")` et `text.Fold("Élodie")` donnent tous deux `"élodie"`, et
`text.Fold("ΣΊΣΥΦΟΣ")` donne `"σίσυφοσ"`. Son entrée dans la référence dit pourquoi Lower reste en ASCII : deux textes
différents peuvent se replier en un seul.

## Couper

[text.Split] coupe un texte à chaque séparateur, et donne la liste des morceaux. Deux séparateurs à la suite laissent un
morceau vide entre eux :

```cesia
text.Split(",", "red,green,blue") -->
text.Split(",", "a,,b") -->
```

### Lignes

[text.Lines] donne les lignes d'un texte, sans leurs fins de ligne. Une fin de ligne tout à la fin n'ouvre pas de ligne
vide, et une fin de ligne de Windows compte pour une seule :

```cesia
text.Lines("first\nsecond\n") -->
text.Lines("one\r\ntwo") -->
```

### Caractères

[text.Slice] prend les caractères d'une position à une autre, toutes deux comprises, en comptant à partir de 1.
[text.Chars] donne chaque caractère sous forme de texte :

```cesia
text.Slice(1, 4, "Cesia is small") -->
text.Chars("abc") -->
```

## Joindre

[text.Join] met un séparateur entre les textes d'une liste. [text.Repeat] écrit un texte plusieurs fois. Et [text.Str]
joint des valeurs de n'importe quelle sorte, ce qui est commode pour les nombres :

```cesia
text.Join(", ", ["red", "green", "blue"]) -->
text.Repeat(3, "ab") -->
text.Str("page ", 3, " of ", 10) -->
```

### Avec $

La plupart du temps, c'est un texte avec `$` qui se lit le mieux :

```cesia
done = 3
total = 10
"page $done of $total" -->
```

### Le padding

[text.PadLeft] et [text.PadRight] font le padding d'un texte : elles le remplissent jusqu'à une largeur, pour des colonnes
bien alignées :

```cesia
text.PadLeft(5, "0", "42") -->
text.PadRight(8, ".", "name") -->
```

## Chercher

[text.Contains], [text.StartsWith] et [text.EndsWith] répondent oui ou non. [text.Find] donne la position d'une partie,
à partir de 1, ou `missing` quand elle n'y est pas :

```cesia
text.Contains("ell", "hello") -->
text.StartsWith("http", "https://example.com") -->
text.EndsWith(".csv", "data.csv") -->
text.Find("lo", "hello") -->
text.Find("z", "hello") -->
```

[text.Count] dit combien de fois une partie apparaît, sans chevauchement : une fois qu'elle est trouvée, la recherche
reprend après elle, donc `"aa"` apparaît deux fois dans `"aaaa"`, pas trois. C'est le nombre de morceaux que donnerait
[text.Split], moins un, sans les fabriquer :

```cesia
text.Count("\n", "one\ntwo\nthree\n") -->
text.Count("aa", "aaaa") -->
```

Une partie d'un seul octet, comme une fin de ligne, se compte huit octets à la fois, une astuce appelée *SWAR*, SIMD
within a register (le SIMD, une même opération sur plusieurs données à la fois, fait ici dans un seul registre du
processeur) : les huit octets sont lus comme un seul mot de 64 bits, et quelques opérations sur ce mot trouvent d'un
coup tous les octets égaux à la partie.

### Remplacer

[text.Replace] change chaque occurrence d'une partie :

```cesia
text.Replace("cat", "dog", "cat and cat") -->
```

Pour des patterns (des formes de texte), comme « chaque nombre de ce texte », [std/regex] a les regular expressions :
voyez la section [Regular expressions](#regular-expressions) plus bas.

## Nombres et textes

[text.Number] lit un nombre dans un texte : un entier ou un float (un nombre à virgule). Elle donne `missing` pour un
texte qui n'est pas un nombre : le programme décide alors quoi faire, au lieu de s'arrêter :

```cesia
text.Number("42") -->
text.Number("3.5") -->
text.Number("12 apples") -->
```

### Le texte d'une valeur

[value.Text] fait le chemin inverse : le texte de n'importe quelle valeur, tel que [io.Print] l'affiche. `"$x"` est
`value.Text(x)`.

```cesia
value.Text(42) -->
value.Text([1, 2]) -->
```

Pour un aperçu, un second argument, `most`, arrête le texte à ce nombre de caractères (des code points, des points de
code Unicode, comptés comme [value.Len] les compte) : le texte entier s'il a au plus `most` caractères, sinon ses
`most - 1` premiers caractères et des points de suspension, `…`, donc `most` caractères en tout.

```cesia
value.Text([1, 2, 3], 9) -->
value.Text([1, 2, 3], 5) -->
value.Text("héllo", 3) -->
```

Écrite simplement, avec [value.Len] et [text.Slice], la règle est celle-ci ; `value.Text(x, most)` donne le même texte :

```cesia
t = "$([1, 2, 3])"
most = 5
if value.Len(t) <= most t else "$(text.Slice(1, most - 1, t))…" end -->
```

Mais la forme simple fabrique d'abord le texte entier, et `value.Text(x, most)` seulement son début : le travail
s'arrête dès que le texte est plein, donc l'aperçu d'une liste d'un million de nombres, d'un long texte reçu du réseau
ou d'une valeur imbriquée très profondément coûte ce que coûtent ses `most` premiers caractères, pas la valeur entière.
`value.Text(xs, 80)` d'une liste de 10^6 floats prend 12 µs, là où `"$xs"` prend 0,94 s. Un texte qui n'est pas de
l'UTF-8 valide (voir [UTF-8 valide](#utf-8-valide)) peut contenir des octets qui ne comptent pour aucun caractère ; son
texte s'arrête aussi à 4 × `most` octets, ce qu'un texte UTF-8 n'atteint jamais avant `most` caractères.

### Décimales

[text.Decimals] écrit un nombre avec tant de chiffres après le point décimal, arrondi au plus proche, pour un prix ou une
mesure. Une moitié s'arrondit en s'éloignant de zéro, comme le fait [math.Round] :

```cesia
text.Decimals(2, 3.14159) -->
text.Decimals(2, 42) -->
text.Decimals(0, 2.5) -->
"$(text.Decimals(1, 1155.25)) hours" -->
```

## Un petit rapport

Ensemble, ces fonctions changent des lignes brutes en quelque chose de lisible. Ici, chaque ligne d'un texte contient un
nom et un score :

```cesia
use std/io
raw = "ana,12\nbo,7\ncyril,15\n"
for line in text.Lines(raw)
  parts = text.Split(",", line)
  io.Print(text.PadRight(8, " ", parts[1]), text.PadLeft(3, " ", parts[2]))
end
```

`for` exécute son corps une fois pour chaque ligne ; le chapitre [Choix et boucles](choices.md) le montre en entier.
`parts[1]` est le premier morceau : les listes commencent à 1.

## Regular expressions

Une *regular expression*, une regex, est un petit texte qui décrit un ensemble de textes : `\d+` veut dire « un chiffre
ou plus », donc elle correspond à `42` dans `"aisle 42"`. [std/regex] cherche avec elles. [regex.Test] demande si un
pattern correspond quelque part, [regex.Find] donne la première correspondance, avec son `Text`, son `Start` et son
`Stop` en caractères à partir de 1, et les `Groups`, les parties que les parenthèses du pattern ont capturées ;
[regex.FindAll] donne toutes les correspondances, de gauche à droite, sans chevauchement :

```cesia
use std/regex
regex.Find("(\\d+)-(\\d+)", "call 555-1234 now") -->
value.Len(regex.FindAll("\\w+", "one two, three")) --> 3
regex.Test("^b", "abc") -->
```

Un pattern est un texte de Cesia : son `\` s'écrit donc `\\`, et le pattern `\d+` est le texte `"\\d+"`.
[regex.Replace] change chaque correspondance, `$1` à `$9` tenant lieu des groupes et `$$` d'un dollar, et
[regex.Split] coupe à chaque correspondance :

```cesia
regex.Replace("(\\w+)@(\\w+)", "$2 at $1", "ana@home") -->
regex.Split("\\s*;\\s*", "a ; b;c") -->
```

### Ce qu'un pattern peut dire

| Pattern | Correspond à |
|---|---|
| `a`, `é` | ce caractère ; `\.`, `\(`, `\\`... le caractère qui suit le `\`, pour ceux qui veulent dire quelque chose |
| `.` | n'importe quel caractère sauf une fin de ligne ; absolument n'importe lequel avec `(?s)` |
| `[abc]`, `[a-z]`, `[^0-9]` | un caractère de l'ensemble, d'une range (un intervalle de caractères), ou hors de l'ensemble |
| `\d`, `\w`, `\s` | un chiffre `0-9` ; une lettre, un chiffre ou `_` de l'ASCII ; un espace, une tabulation ou une fin de ligne. `\D`, `\W`, `\S` sont tous les autres |
| `\n`, `\t`, `\r` | une fin de ligne, une tabulation, un retour chariot |
| `^`, `$` | le début et la fin du texte ; de chaque ligne avec `(?m)` |
| `\b`, `\B` | une limite entre un caractère de mot et un caractère qui n'en est pas un, ou pas de limite |
| `x*`, `x+`, `x?` | `x` 0 fois ou plus, 1 fois ou plus, 0 ou 1 fois, autant de fois que possible |
| `x{3}`, `x{2,}`, `x{2,5}` | `x` 3 fois, 2 fois ou plus, de 2 à 5 fois |
| `x*?`, `x+?`, `x??`, `x{2,5}?` | la même chose, aussi peu de fois que possible : ils sont *lazy* (paresseux) |
| `x\|y` | `x` ou `y` |
| `(x)` | `x`, capturé comme groupe ; `(?:x)` groupe sans capturer |
| `(?i)`, `(?m)`, `(?s)` | placés n'importe où dans le pattern, pour le pattern entier : la casse ignorée de A à Z, `^` et `$` à chaque ligne, `.` prend les fins de ligne |

```cesia
regex.Find("a{2,3}", "aaaa").Text -->
regex.Find("a+?", "aaa").Text -->
regex.Test("(?i)hello", "Say HELLO") -->
regex.Test("(?m)^b", "a\nb") -->
```

Un pattern faux, comme `"(a"`, est un bug, et son message dit ce qui ne va pas : `Bad pattern: a parenthesis isn't
closed.` (le pattern est faux : une parenthèse n'est pas fermée). Un nombre de répétitions vaut au plus 1 000, les
groupes sont au plus 1 000, et un pattern a au plus 100 niveaux d'imbrication. Un pattern que quelqu'un
tape, comme la recherche d'un éditeur le lit pendant qu'il s'allonge, se demande d'abord à [regex.Error], qui donne ce
message, ou `missing` pour un pattern juste, sans arrêter le programme ; un pattern juste est alors compilé pour les
appels suivants :

```cesia
regex.Error("(a") -->
regex.Error("(a)") -->
```

### Depuis une position, en octets

Un éditeur garde son texte en octets et y cherche depuis le curseur, en avant ou en arrière. [regex.ByteFind] donne la
première correspondance qui commence à un octet ou après lui, [regex.ByteFindBefore] celle qui commence la dernière avant
un octet, comme le `?` de Vim et le `re-search-backward` d'Emacs la trouvent, toutes deux avec `Start` et `Stop` en octets
à partir de 1 : la recherche se fait dans le texte là où il est, sans copie et sans compter les caractères. [regex.Expand]
fabrique le texte qui remplace une correspondance, comme le ferait [regex.Replace], pour un remplacement qui demande à
chaque endroit :

```cesia
s = "x=1, y=22, z=333"
regex.ByteFind("([a-z])=(\\d+)", 5, s) -->
regex.ByteFindBefore("([a-z])=(\\d+)", 6, s).Text -->
regex.Expand("$1 is $2", regex.ByteFind("([a-z])=(\\d+)", 5, s)) -->
```

### Pourquoi aucun pattern ne peut bloquer un programme

Beaucoup de moteurs de regex essaient l'une après l'autre les façons dont un pattern peut correspondre, c'est le
*backtracking* (revenir en arrière pour essayer la façon suivante), et un pattern comme `(a+)+$` sur une longue ligne de
`a` prend alors un temps qui double à chaque lettre : un serveur qui applique un pattern à ce qu'envoie un utilisateur
peut être bloqué par une seule requête. [std/regex] est une *Pike machine* : elle suit en même temps toutes les façons
dont le pattern peut avancer, pas à pas le long du texte, comme le fait la méthode de Ken Thompson de 1968, et ne garde
chaque état qu'une fois. Son temps est au plus la taille du pattern multipliée par la longueur du texte : il est
*linéaire* en la longueur du texte, quel que soit le pattern. Le prix : pas de *backreference*, `\1` dans un pattern pour
« encore le même texte que le groupe 1 », qu'aucun moteur linéaire ne peut avoir, et pas de *lookahead* ni de
*lookbehind*, `(?=...)` et `(?<=...)` (regarder ce qui suit ou ce qui précède sans le prendre). Chaque octet parcouru
compte comme des pas d'exécution : `--limit steps` borne donc aussi une recherche.

## Octets

En dessous, un texte est une suite d'octets en [UTF-8](glossary.md#utf-8) (la façon d'écrire chaque caractère d'Unicode
en un à quatre octets), où `é` en prend deux. La plupart des programmes ne les voient jamais : [value.Len],
[text.Slice] et [text.Find] comptent des caractères. Pour un format de fichier ou un protocole réseau,
[text.ByteLength], [text.ByteSlice] et [text.Bytes] travaillent octet par octet :

```cesia
value.Len("é") -->
text.ByteLength("é") -->
text.Bytes("é") -->
```

![Le texte café en caractères et en octets : quatre caractères comptés depuis 1, c a f é, où é prend deux des cinq octets d'UTF-8, 195 et 169 ; value.Len donne 4, text.Slice(2, 3) donne af, text.ByteLength donne 5.](../../book/images/texts-positions-fr.svg)

[text.Byte] donne un octet, par sa position à partir de 1, [text.ByteFind] la position en octets d'une partie, en
cherchant à partir d'un octet donné, et [text.FromBytes] le texte d'une liste d'octets. [text.Code] donne le code point
d'un caractère, son numéro dans Unicode, et [text.Char] le caractère d'un code point :

```cesia
text.Byte(1, "é") -->
text.ByteFind("b", 1, "abc") -->
text.FromBytes([195, 169]) -->
text.Code("é") -->
text.Char(233) -->
```

Un programme lit un texte en octets quand un format les compte, comme le fait le `content-length` de HTTP : une position
en octets se trouve tout de suite, là où une position en caractères doit parcourir le texte depuis son début, puisque
UTF-8 donne à chaque caractère de un à quatre octets.

### Chercher des octets, avec ou sans la casse

`fold = true` fait que [text.ByteFind] accepte les lettres ASCII dans les deux casses, dans la partie et dans le texte,
comme la recherche d'un éditeur qui ignore la casse ; les autres octets, comme les deux de `é`, ne correspondent qu'à
eux-mêmes :

```cesia
text.ByteFind("world", 1, "Hello World", fold = true) -->
text.ByteFind("é", 1, "É and é", fold = true) -->
```

La recherche cherche d'abord l'octet le plus *rare* de la partie, d'après une table de la fréquence de chaque octet dans
un texte anglais et dans du code (`z` avant `e`, une majuscule ou un chiffre avant toute minuscule), huit octets à la
fois comme le fait [text.Count] ([SWAR](glossary.md#swar)), puis elle compare la partie entière à chaque endroit où se
trouve cet octet. Avec `fold`, quand cet octet est une lettre, les huit octets passent d'abord par un or bit à bit avec
32, `0x20` : une majuscule et sa minuscule ne diffèrent que par ce seul bit, les deux deviennent donc la minuscule, et
aucun autre octet ne devient cette minuscule. Une partie de 32 octets ou plus est cherchée par la méthode *two-way*
(« à deux sens ») de Crochemore et Perrin : la partie est
coupée en deux à un endroit trouvé une seule fois d'après ses propres octets, chaque fenêtre du texte est comparée au
morceau de droite de gauche à droite, puis au morceau de gauche de droite à gauche, et une différence avance la fenêtre
d'autant que les répétitions de la partie le permettent. Son temps est linéaire en la longueur du texte, quelle que soit
la partie, et elle ne garde aucune table : une partie de 10 MB ne coûte aucune mémoire de sa taille, sous
`--limit memory` ou non, et une partie qui ne peut pas tenir dans ce qui reste du texte ne coûte aucun travail. Là où rien
de la fenêtre précédente n'est connu comme égal, elle saute d'abord au prochain endroit de l'octet le plus rare de la
partie.

Une recherche compte dans `--limit steps` les octets qu'elle a lus, de son point de départ jusqu'à la fin de ce qu'elle a
trouvé : chercher la fin de ligne suivante d'un grand texte, ligne après ligne, coûte chaque ligne une fois, pas le texte
entier à chaque fois.

### Trouver l'un de quelques octets

[text.ByteFindAny] donne la position en octets du premier octet, à partir d'un octet donné, qui est l'un des octets d'un
texte, ou missing ; avec `not = true`, le premier qui n'en est aucun. Un lexer (le programme qui découpe du code en mots)
s'en sert pour sauter un mot, une suite d'espaces ou l'intérieur d'un texte :

```cesia
text.ByteFindAny("*)\"\\$", 1, "ab*c") -->
text.ByteFindAny("abc", 1, "aabxd", not = true) -->
text.ByteFindAny(" \t", 1, "let x") -->
```

Écrite simplement, c'est une boucle sur les octets, avec [text.Byte] et `in` : pour tout `from` de 1 ou plus,
`text.ByteFindAny(bytes, from, s, not = out)` donne ce que donne `byteFindAny(bytes, from, s, out)` :

```cesia
defn byteFindAny(bytes, from, s, out)
  wanted = text.Bytes(bytes)
  for k in from..text.ByteLength(s)
    if (text.Byte(k, s) in wanted) != out
      return k
    end
  end
  missing
end
byteFindAny("abc", 1, "aabxd", true) -->
```

Mais la boucle paie un appel pour chaque octet, environ 45 ns, là où [text.ByteFindAny] lit le texte huit octets à la
fois à travers une table des 256 octets, faite une fois pour chacun des huit derniers ensembles qu'on lui a donnés : un
mot d'un mégaoctet est sauté en 0,86 ms, là où une boucle de [text.Byte] qui s'arrête à une espace prend 45 ms, et un
appel sur un mot de 5 octets prend 69 ns. Elle compte dans `--limit steps` les octets de son ensemble et ceux qu'elle a
lus, comme [text.ByteFind].

### UTF-8 valide

Un texte écrit dans un programme est toujours de l'UTF-8 valide, mais un texte lu dans un fichier ou sur le réseau
contient les octets qu'on lui a envoyés, quels qu'ils soient, et [text.FromBytes] en fabrique de n'importe lesquels.
[text.IsUtf8] dit si un texte est de l'UTF-8 valide au sens où le définit la [RFC 3629](references.md#textes-et-formats).
Un caractère prend de un à quatre octets ; le premier dit combien en suivent, et chacun de ceux qui suivent commence par
les bits `10`. Un texte est invalide s'il contient un octet qui ne peut ni commencer ni continuer un caractère, un
caractère coupé avant sa fin, un caractère écrit avec plus d'octets qu'il ne lui en faut (une *overlong form*, comme `0xC0
0x80` pour le caractère 0, qui peut tromper les programmes qui vérifient les textes octet par octet), un des
*surrogates* U+D800 à U+DFFF, que UTF-16 garde pour lui, ou un nombre au-delà de U+10FFFF, le dernier d'Unicode :

```cesia
text.IsUtf8("héllo") -->
text.IsUtf8(text.FromBytes([0xC3, 0xA9])) -->
text.IsUtf8(text.FromBytes([0xC0, 0x80])) -->
text.IsUtf8(text.FromBytes([0xED, 0xA0, 0x80])) -->
text.IsUtf8(text.FromBytes([0xE9, 0x74, 0xE9])) -->
```

Le dernier est `été` en Latin-1, un encodage plus ancien d'un octet par caractère, comme en contiennent de vieux
fichiers. La vérification lit huit octets d'ASCII à la fois, par un seul test de leurs bits de poids fort, et ne décode
un caractère que là où un octet n'est pas de l'ASCII.

## Unicode : une seule forme, et l'ordre d'une langue

Un même texte peut s'écrire avec des octets différents. `é` est un caractère, U+00E9, ou deux, `e` suivi de l'accent
aigu combinant U+0301 : ils se ressemblent, mais `==`, une clé de map, une recherche ou un index unique d'une base de
données les disent différents. Un Mac écrit les noms de fichiers sous la seconde forme, un clavier sous la première.
[text.Normalize] met un texte dans l'une des quatre *formes de normalisation* d'Unicode,
[UAX #15](references.md#textes-et-formats) : `"NFC"` compose, comme écrivent les claviers et la plus grande part du web ;
`"NFD"` décompose, chaque accent après sa lettre, dans un ordre qu'Unicode fixe :

```cesia
decomposed = text.FromBytes([101, 204, 129])
decomposed == "é" -->
text.Normalize("NFC", decomposed) == "é" -->
text.Bytes(text.Normalize("NFD", "é")) -->
text.IsNormalized("NFC", "été") -->
```
`"NFKC"` et `"NFKD"` remplacent aussi les caractères qu'Unicode garde par *compatibilité* avec d'anciens encodages par
ce qu'ils représentent : la ligature `ﬁ` par `fi`, `²` par `2`, un `Ａ` pleine chasse par `A`. Cela convient à une
recherche ou à un nom d'utilisateur, où `ﬁle` doit trouver `file`, mais perd la mise en forme : gardez NFC pour ce que
les gens lisent :

```cesia
text.Normalize("NFKC", "ﬁle n°２") -->
text.Normalize("NFC", "ﬁle n°２") -->
```
Mettez les textes en NFC quand ils entrent, d'un formulaire, d'un fichier ou du réseau, et le reste du programme compare
des octets.

### Trier comme les gens

[list.Sort] ordonne les textes par leurs octets, ce qui met toutes les majuscules avant toutes les minuscules et toute
lettre accentuée après `z` : `Zoé` avant `apple`, `Émile` après `Zoé`. [text.SortKey] donne à chaque texte une *clé de
tri*, un texte ASCII dont les octets trient les textes comme le fait un dictionnaire, par l'*Unicode Collation
Algorithm*, [UTS #10](references.md#textes-et-formats), sur l'ordre racine de [CLDR](references.md#textes-et-formats) :
les lettres d'abord, puis les accents, puis la casse. [list.SortBy] trie par elle :

```cesia
use std/list
names = ["Zoé", "apple", "Émile", "zoe", "émile", "Eve", "Œdipe"]
list.Sort(names) -->
list.SortBy(x -> text.SortKey(x), names) -->
```
La clé est un texte, elle peut donc être gardée : dans une colonne d'une table qu'une requête trie, ou comme clé d'une
map triée. [text.Collate] compare deux textes de la même façon et donne `-1`, `0` ou `1`. *strength* dit combien de
niveaux comptent : `1`, les lettres seules, donc `e`, `é` et `E` sont égaux ; `2`, les accents aussi ; `3`, par défaut,
la casse aussi :

```cesia
text.Collate("Émile", "emile", strength = 1) -->
text.Collate("Émile", "emile", strength = 2) -->
text.Collate("apple", "Apple") -->
```
*shifted* fait que les espaces et la ponctuation ne comptent pour rien à ces niveaux, comme un dictionnaire range
`de-luge` avec `deluge` ; avec `strength = 4`, ils comptent après la casse, pour départager :

```cesia
text.Collate("de-luge", "deluge") -->
text.Collate("de-luge", "deluge", shifted = true) -->
text.Collate("de luge", "deluge", shifted = true, strength = 4) -->
```
### Le français

Pour le français, l'ordre de CLDR est l'ordre racine : `locale = "fr"` trie comme le défaut, `Émile` avec les `E`,
`Œdipe` avec les `O`. Le français canadien, `locale = "fr-CA"`, lit les accents depuis la fin du mot, comme le faisaient
longtemps les dictionnaires français : `cote`, `côte`, `coté`, `côté`, là où l'ordre racine met `coté` avant `côte`,
puisque le premier accent qu'il rencontre est sur la dernière lettre :

```cesia
words = ["côté", "coté", "côte", "cote"]
list.SortBy(x -> text.SortKey(x, locale = "fr"), words) -->
list.SortBy(x -> text.SortKey(x, locale = "fr-CA"), words) -->
```
`"root"`, `"en"` et `"fr"` donnent l'ordre racine, `"fr-CA"` l'ordre canadien ; une autre locale est une erreur, puisque
son ordre, le suédois avec `å` après `z` ou l'annuaire allemand, n'est pas connu ici.

### Comment ça marche

Les deux sont en Cesia, dans [std/unicode], sur l'Unicode Character Database 16.0 et le `allkeys_CLDR.txt` de CLDR 46,
que `tools/unicode-tables.py` écrit à la fin du fichier et vérifie contre le `unicodedata` de Python pour chaque code
point ; les tables sont lues une fois, au premier appel qui en a besoin. La normalisation décompose chaque caractère
entièrement (une syllabe hangul par la formule d'Unicode), trie les accents qui suivent une lettre par leur *classe de
combinaison*, et pour NFC et NFKC compose chaque accent avec la lettre qui le précède quand aucun autre accent de sa
classe ne se tient entre eux. La collation met le texte en NFD, puis trouve à chaque place la plus longue suite de
caractères que la table connaît (certaines langues trient deux lettres comme une seule), y ajoute les accents qui la
suivent quand ils en font une plus longue, et donne à chaque caractère qu'elle ignore, un caractère chinois par exemple,
les *poids implicites* d'UTS #10, dans l'ordre de son code point. Chaque caractère devient quelques *éléments de
collation* de trois poids, un par niveau ; la clé écrit tous les premiers poids, puis `!` et tous les deuxièmes, puis
`!` et les troisièmes, chaque poids en un nombre fixe de chiffres pris parmi `-`, `0`-`9`, `A`-`Z`, `a`-`z` et `~`, dont
les octets sont dans cet ordre, et `!` vient avant tous. Ainsi une clé qui finit la première trie la première, et deux
clés se comparent octet par octet comme leurs textes. Les deux passent les tests de conformité d'Unicode,
`NormalizationTest.txt` et les `CollationTest_CLDR_NON_IGNORABLE` et `_SHIFTED` de CLDR, dont `tests/unicode` garde un
échantillon.

## Pour aller plus loin

- F. Yergeau, *UTF-8, a transformation format of ISO 10646*, RFC 3629, 2003 : ce qu'est l'UTF-8 valide. Randall J.
  Fisher et Henry G. Dietz, *Compiling for SIMD Within a Register*, 1999, et Henry S. Warren, *Hacker's Delight*, 2013,
  section 6–1 : le travail sur huit octets à la fois de [text.Count], [text.IsUtf8] et [text.ByteFind]. Maxime
  Crochemore et Dominique Perrin, *Two-way string-matching*, 1991 : la recherche d'une longue partie.
- Mark Davis et Ken Whistler, *Unicode Normalization Forms*, UAX #15, et *Unicode Collation Algorithm*, UTS #10,
  version 16.0, 2024 ; *Unicode Locale Data Markup Language, Part 5: Collation*, UTS #35, et CLDR 46 : les formes,
  l'algorithme et l'ordre racine de [text.Normalize] et [text.SortKey].
- Ken Thompson, *Regular expression search algorithm*, 1968, et Russ Cox, *Regular Expression Matching Can Be Simple
  And Fast*, 2007, et *the Virtual Machine Approach*, 2009 : la méthode de [std/regex]. Voyez
  [Références](references.md#textes-et-formats).

## La suite

Vous savez couper et construire des textes. Le chapitre suivant, [Listes et arrays](lists.md), travaille avec beaucoup
de valeurs à la fois.
