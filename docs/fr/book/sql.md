# Serveurs SQL : PostgreSQL, MySQL et MariaDB

Dans ce chapitre, votre programme parle à un serveur de base de données : PostgreSQL, MySQL ou MariaDB. [std/sql] est le
même que dans [SQLite](sqlite.md) : les mêmes appels, les mêmes lignes, transactions et erreurs ; seule l'URL donnée à
[sql.Open] change. Vous allez ouvrir un serveur, lire et écrire des lignes, relancer une transaction qu'un conflit a
arrêtée, charger beaucoup de lignes d'un coup, lire un grand résultat au fil de l'eau, entendre les notifications du
serveur, et voir ce qui protège la connexion. Ce qui est propre à chaque serveur, ses logins et ses types, est sur les
pages [PostgreSQL](postgresql.md) et [MySQL et MariaDB](mysql.md).

![Un programme, une API : sql.Open lit l'URL ; sqlite: va à SQLite dans le processus, postgres:// au driver de PostgreSQL, mysql:// à celui de MySQL et MariaDB, chacun par son propre protocole, avec un pool de connexions entre les fibres et le serveur.](../../book/images/sql-backends-fr.svg)

## Ouvrir un serveur

L'URL nomme le serveur, l'utilisateur et la base :

```cesia norun
use std/sql
use std/result
db = sql.Open("postgres://shop:secret@db.example.com:5432/shop")!
db = sql.Open("mysql://shop:secret@db.example.com:3306/shop")!
```

`postgres://` (ou `postgresql://`) est PostgreSQL ; `mysql://` est MySQL 8 et suivants, et MariaDB, qui parle le même
protocole. Le port est 5432 ou 3306 quand il est omis. Un caractère de l'utilisateur, du mot de passe ou de la base
qu'une URL ne peut pas contenir s'écrit `%` suivi de deux chiffres hexadécimaux : `@` est `%40`, `:` est `%3A`, `/` est
`%2F`.

Le programme a besoin de la permission du réseau pour ce serveur, et de rien d'autre :

```bash
cesia run --allow net=db.example.com:5432 shop.ce
```

Les options viennent après `?`, séparées par `&` :

| Option | Valeurs | Ce qu'elle fait |
|---|---|---|
| `sslmode` | `disable`, `require`, `verify-ca`, `verify-full` | TLS (le chiffrement de la connexion) : coupé ; actif sans vérifier le certificat ; actif, signé par une autorité connue ; actif, signé et au nom de l'hôte. |
| `sslrootcert` | un chemin | Les autorités qui signent le certificat du serveur, à la place de celles du système : demande `read=` sur ce fichier. |
| `sslcert`, `sslkey` | deux chemins | Un certificat du client et sa clé, pour un serveur qui demande qui se connecte : demande `read=` sur les deux. |
| `connect_timeout` | des secondes, 10 par défaut | Le temps que peut prendre une nouvelle connexion, login compris. |
| `timeout` | des secondes | Le temps qu'une instruction peut tourner : passé ce délai, le serveur doit l'annuler (plus bas). |
| `application_name` | un nom | PostgreSQL l'affiche dans `pg_stat_activity` : `cesia` par défaut. |
| `host` | un dossier, depuis `/` | PostgreSQL par son socket Unix dans ce dossier, `.s.PGSQL.PORT` : demande `write=` sur le dossier. |
| `socket` | un fichier, depuis `/` | MySQL par son socket Unix : demande `write=` sur ce fichier. |

Une option inconnue est une `Err` de code `url`, plutôt qu'un réglage ignoré en silence. Cesia ne lit aucun fichier de
mots de passe, aucune variable d'environnement, aucun fichier de service : ce qui se connecte est ce que dit l'URL, donc
un programme ne fait que ce que montrent ses permissions.

[sql.Open] prend aussi `max`, le nombre de connexions, 8 par défaut, et `wait`, le temps qu'un appel peut attendre une
connexion libre. Une connexion s'ouvre quand un appel en a besoin pour la première fois, donc l'ouverture n'échoue jamais
parce que le serveur est arrêté : c'est le premier appel qui le dit. Quel serveur répond, et sa version, est une question
de SQL, comme tout ce qu'un serveur a de plus que SQLite :

```cesia norun
sql.One("select version() as v", [], db) --> result.Ok({V: "PostgreSQL 18.1 on x86_64-pc-linux-gnu, ..."})
```

## Les mêmes appels

Tout ce que fait [SQLite](sqlite.md) marche pareil : [sql.Exec], [sql.Query], [sql.One], [sql.Each], [sql.Table],
[sql.Script], [sql.Transaction], les lignes comme dictionnaires dont les clés sont les colonnes en noms publics,
`as = Note.From` pour les structs. Les paramètres sont toujours `?`, sur chaque serveur ; Cesia les écrit `$1`, `$2`
pour PostgreSQL. Un `?` entre guillemets ou dans un commentaire n'est pas un paramètre, et `??` est un `?` lui-même,
pour les opérateurs du `jsonb` de PostgreSQL, comme `tags ?? 'red'` :

```cesia norun
sql.Script("create table notes (id bigint generated always as identity primary key, title text not null unique)", db)!
sql.Exec("insert into notes (title) values (?)", ["buy bread"], db) --> result.Ok({Changed: 1, LastId: missing})
sql.One("select id, title from notes where title = ?", ["buy bread"], db) --> result.Ok({Id: 1, Title: "buy bread"})
```

Sur PostgreSQL, `LastId` est `missing` : demandez l'id avec `returning id`, qui marche pour n'importe quelle colonne et
n'importe quel nombre de lignes. Sur MySQL et MariaDB, `LastId` est l'id de la ligne insérée, comme sur SQLite.

Chaque instruction est *préparée* (analysée une fois par le serveur) une fois par connexion, à sa première exécution, et
gardée : les suivantes n'envoient que les paramètres, et lisent la réponse en binaire, donc un nombre n'est jamais écrit
en texte puis relu.

### Les valeurs

| Sur le serveur | En Cesia |
|---|---|
| `boolean` ; `tinyint(1)` et `bit(1)` de MySQL | `true`, `false` |
| `smallint`, `integer`, `bigint` | un `Int` ; au-delà de 63 bits, une `Err` de code `22003`, jamais un nombre faux |
| `real`, `double precision`, `float`, `double` | un `Float` |
| `numeric`, `decimal` | un `Text`, exact ; un `Int` quand il n'a pas de partie décimale et tient, comme le `sum` d'entiers |
| `text`, `varchar`, `char`, `uuid`, `inet`, les enums | un `Text` |
| `bytea`, `blob` | un `Text` des octets |
| `date`, `timestamp`, `timestamptz`, `datetime` | une `date.Date`, en UTC ; `infinity` est un `Text` |
| `time`, `interval` | un `Text` |
| `json`, `jsonb` | la valeur du JSON : dictionnaires, listes, nombres, textes |
| les tableaux de PostgreSQL, comme `integer[]` | des listes |
| NULL | `missing` |

Un paramètre est `missing`, un Bool, un nombre, un `Text`, une `date.Date` (envoyée en heure UTC), une liste ou un
dictionnaire (envoyés en JSON, ou en tableau vers une colonne PostgreSQL d'un type tableau). PostgreSQL donne à chaque
paramètre le type de l'endroit où il va : `select ? as n` seul dans un select est un texte, comme avec tout driver de
PostgreSQL ; écrivez `select ?::int as n`.

## Les erreurs, les mêmes sur chaque serveur

Une erreur du serveur est une `Err` de `{Kind: "sql", Code, Message}`, et `Constraint` quand l'erreur en nomme une. Les
codes sont ceux de PostgreSQL, les cinq caractères du *SQLSTATE* de la norme SQL ; les numéros de MySQL et MariaDB
deviennent les mêmes codes, donc un programme teste un seul code, quel que soit le serveur :

| Code | Ce qui s'est passé | MySQL et MariaDB |
|---|---|---|
| `23505` | une valeur qui doit être unique est prise | 1062, 1586 |
| `23503` | une ligne pointe vers rien, ou quelque chose pointe vers elle | 1451, 1452 |
| `23502` | une valeur qui ne peut pas être NULL manque | 1048, 1364 |
| `23514` | un `check` a échoué | 3819, 4025 |
| `40001` | *serialization failure* (échec de sérialisation) : la transaction doit recommencer | 1020 |
| `40P01` | *deadlock* (interblocage) : la transaction doit recommencer | 1213 |
| `55P03` | un verrou non obtenu à temps | 1205 |
| `57014` | l'instruction a été annulée, après son timeout | 3024, 1969, 1317 |
| `42P01`, `42703`, `42601` | pas de telle table, pas de telle colonne, une erreur de syntaxe | 1146, 1054, 1064 |
| `28P01` | mauvais mot de passe | 1045 |
| `08001`, `08006` | connexion impossible, connexion perdue | |

```cesia norun
sql.Exec("insert into notes (title) values (?)", ["buy bread"], db) then result.MapErr(it.Code) --> result.Err("23505")
```

## Les transactions

[sql.Transaction] marche comme sur SQLite, savepoints compris ; `read = true` l'ouvre en `READ ONLY`, et une écriture
dedans est une `Err`. Son isolation est celle du serveur, *read committed* sur PostgreSQL, *repeatable read* sur MySQL
et MariaDB, sauf si sa première instruction en fixe une autre, en SQL : `set transaction isolation level` et
`serializable`, `repeatable read`, `read committed` ou `read uncommitted`. Cesia envoie le `BEGIN` d'une transaction avec
sa première instruction qui tourne, pour que celle-ci puisse encore fixer le niveau, ce que MySQL veut avant
`START TRANSACTION`, et pour que le `BEGIN` ne coûte à PostgreSQL aucun aller-retour à lui. SQLite prend l'instruction et
ne fait rien : chacune de ses transactions est déjà serializable.

En *serializable*, le serveur laisse les transactions tourner côte à côte, mais arrête celle dont le résultat ne pourrait
venir d'aucun ordre entre elles : une `Err` de code `40001`. Un *deadlock*, deux transactions qui s'attendent l'une
l'autre, finit l'une des deux par `40P01`. Les deux veulent dire : rien n'a été gardé, recommencez toute la transaction,
et les deux codes sont les mêmes sur chaque serveur :

```cesia norun
defn transfer(from, to, amount, tx)
  sql.Exec("set transaction isolation level serializable", [], tx)?
  sql.Exec("update accounts set balance = balance - ? where id = ?", [amount, from], tx)?
  sql.Exec("update accounts set balance = balance + ? where id = ?", [amount, to], tx)
end

defn retried(f, db)
  r = sql.Transaction(f, db)
  tries = 1
  while result.IsErr(r) and r.Error.Code in ["40001", "40P01"] and tries < 5
    r = sql.Transaction(f, db)
    tries += 1
  end
  r
end

retried(tx -> transfer(1, 2, 25, tx), db)
```

![Deux transactions serializable lisent chacune la ligne que l'autre écrit ; le serveur laisse la première faire son commit et arrête la seconde avec 40001, ce qui dit de la relancer, et le second essai fait son commit.](../../book/images/sql-retry-fr.svg)

Une connexion rendue au pool avec sa transaction encore ouverte, comme après une panique, est d'abord annulée par un
rollback : l'appel suivant n'hérite jamais d'une moitié de transaction.

## Beaucoup de lignes

### En entrée

Une liste d'instructions, avec une liste de leurs paramètres, une pour chacune, s'exécute tout ou rien, et sur un serveur
en un aller-retour. [sql.Exec] donne le `{Changed, LastId}` de chacune, [sql.Query] les lignes de chacune :

```cesia norun
use std/value
rows = [["note $k"] for k in 1..1000]
add = "insert into notes (title) values (?)"
done = sql.Exec([add for r in rows], rows, db)!
value.Len(done) --> 1000
```

Le serveur les reçoit sans attendre chaque réponse : sur PostgreSQL un *pipeline* (toutes les instructions envoyées à la
suite, puis un seul `Sync`, lues en un aller-retour) ; sur MySQL et MariaDB les instructions envoyées l'une après l'autre
avant de lire les réponses. Un aller-retour vers un serveur dans un autre bâtiment coûte environ une milliseconde, donc
1 000 lignes qui attendent chacune leur réponse prennent une seconde, et un pipeline quelques millisecondes.

![À gauche, chaque insert attend sa réponse : 1 000 allers-retours. À droite, le pipeline envoie les 1 000 inserts, puis lit les 1 000 réponses : un seul aller-retour.](../../book/images/sql-pipeline-fr.svg)

Les instructions peuvent différer, comme le `Batch` de pgx en Go : une commande et ses lignes en un aller-retour, puis
ce qu'elles ont fait :

```cesia norun
order = ["insert into orders (id, customer) values (?, ?)", "insert into order_lines (order_id, item, price) values (?, ?, ?)", "insert into order_lines (order_id, item, price) values (?, ?, ?)"]
sql.Exec(order, [[7, "Ana"], [7, "tea", 4], [7, "cups", 12]], db) then result.MapOk(l -> [s.Changed for s in l]) --> result.Ok([1, 1, 1])
sql.Query(["select sum(price) as total from order_lines where order_id = ?", "select count(*) as n from orders"], [[7], []], db) --> result.Ok([[{Total: 16}], [{N: 1}]])
```

Sur PostgreSQL, les instructions que cette connexion n'a jamais exécutées sont d'abord préparées ensemble, en un
aller-retour à elles, puis toutes partent avec un seul `Sync` : hors d'une transaction elles en font une à elles, dans
une transaction un savepoint, donc un échec n'annule que cet appel. MySQL et MariaDB les reçoivent dans une transaction
ou un savepoint, envoyées avant de lire leurs réponses ; MySQL exécute aussi celles qui suivent un échec, avant que le
rollback les annule toutes. SQLite les exécute l'une après l'autre dans une transaction, ou dans un savepoint à
l'intérieur d'une transaction. Leurs valeurs sont converties comme pour une seule instruction : une `date.Date` devient
son heure en UTC, une liste ou un dictionnaire son JSON sur MySQL, MariaDB et SQLite. Pour le plus de lignes, sur
PostgreSQL, `COPY` va plus vite encore (plus bas).

### En sortie

[sql.Each] lit un résultat de n'importe quelle taille au fil de l'eau : sur PostgreSQL par un *portal* (un curseur du
serveur), qui envoie 1 024 lignes à chaque demande de Cesia ; sur MySQL les lignes sont lues sur la connexion à mesure
que la fonction les prend, donc la mémoire ne tient qu'un lot à la fois.

### COPY, sur PostgreSQL

`COPY` est le moyen le plus rapide d'entrer et de sortir des données de PostgreSQL, et passe par les mêmes appels.
[sql.Exec] d'un `COPY ... FROM STDIN` prend ses données à la place des paramètres : un texte au format de COPY, une liste
de textes ou de lignes, ou une fonction qui les donne l'un après l'autre, puis `missing`. Une ligne est une liste de
valeurs : `missing` est NULL, une liste un tableau, un dictionnaire son JSON, une `date.Date` son heure en UTC.
[sql.Each] d'un `COPY ... TO STDOUT` donne sa sortie en lignes `{Data}`, chacune d'environ 64 ko de lignes entières,
comme un fichier ou une réponse HTTP les prend :

```cesia norun
use std/date
use std/sys
sql.Exec("copy notes (title) from stdin", "pack\ngo\n", db) --> result.Ok({Changed: 2, LastId: missing})
sql.Exec("copy notes (title, due) from stdin", [["pay rent", date.Date(2026, 12, 5)], ["call Bo", missing]], db) --> result.Ok({Changed: 2, LastId: missing})
sql.Each(r -> sys.Append("notes.csv", r.Data), "copy (select title from notes) to stdout (format csv)", [], db)
```

Une valeur qu'aucune ligne ne peut tenir, une `Err` ou une panique de la fonction envoie `CopyFail` : rien des données
n'est gardé.

## Les notifications, sur PostgreSQL

`NOTIFY` prévient chaque connexion qui écoute un canal que quelque chose a changé, sans requête à refaire sans cesse.
[sql.Each] d'un `LISTEN` prend une connexion du pool et donne à la fonction chaque notification en ligne `{Channel,
Payload, Sender}`, des canaux que nomme l'instruction et de ceux que donnent ses paramètres, à mesure qu'elles arrivent,
jusqu'à ce que la fonction donne une `Err` : alors `UNLISTEN *`, et la connexion retourne au pool. `pg_notify` en envoie
une, livrée quand sa transaction fait son commit :

```cesia norun
use std/fiber
use std/io
heard(n) = io.Print("$(n.Channel): $(n.Payload)")
listener = fiber.Spawn(() -> sql.Each(heard, "listen orders", ["stock"], db))
sql.Exec("select pg_notify(?, ?)", ["orders", "42"], db)!
```

Il affiche `orders: 42`. L'écoute attend dans sa propre fibre, et tient une des `max` connexions tant qu'elle écoute ;
[fiber.Cancel] l'arrête, et sa connexion se ferme alors. Quand la connexion est perdue, [sql.Each] donne une `Err` de
code `08006` : écoutez de nouveau, puis relisez ce qui a changé entre-temps, car les notifications envoyées pendant que
personne n'écoutait sont perdues.

## Attendre, les timeouts et le pool

Un appel qui attend le serveur attend dans sa fibre : les autres fibres tournent pendant ce temps, comme avec une requête
[HTTP](http.md). Un pool de `max` connexions les sert ; un appel qui les trouve toutes occupées attend au plus `wait`
secondes, puis donne une `Err` de code `pool`. Une connexion que le serveur a fermée pendant qu'elle attendait dans le
pool est repérée quand on la prend, et remplacée.

`timeout` dans l'URL arrête une instruction qui dure trop : passé ce délai, Cesia demande au serveur de l'annuler, par le
`CancelRequest` de PostgreSQL ou le `KILL QUERY` de MySQL sur une connexion à part, lit ce que le serveur répond pour que
la connexion reste utilisable, et donne une `Err` de code `57014` :

```cesia norun
db = sql.Open("postgres://shop:secret@localhost/shop?timeout=2")!
sql.One("select pg_sleep(10)", [], db) then result.MapErr(it.Code) --> result.Err("57014")
```

## Des connexions sûres

Ce que peut tenter un *man in the middle* (un attaquant placé entre le programme et le serveur), un faux serveur ou une
valeur venue d'un utilisateur, et ce que fait chaque driver :

- **TLS par défaut hors de cette machine.** Un hôte autre que `localhost`, `127.x` ou `::1` reçoit
  `sslmode=verify-full` : TLS 1.2 au moins, et un certificat signé par une autorité du système, ou de `sslrootcert`, pour
  le nom de l'hôte. Un serveur qui refuse TLS est refusé, jamais servi en clair : un *man in the middle* ne peut pas
  rabaisser la connexion (un *downgrade*). `sslmode=disable` s'écrit quand on le veut.
- **Pas d'octets avant TLS.** Le serveur PostgreSQL répond `S` à la demande de TLS ; un octet qui suit, avant la poignée
  de main (le *handshake*), est refusé, car il serait lu comme venant du serveur une fois TLS commencé (CVE-2021-23222).
- **Le mot de passe jamais en clair sur un réseau.** PostgreSQL se connecte par *SCRAM-SHA-256* (RFC 5802, 7677) : le
  mot de passe ne quitte jamais le programme, le serveur prouve qu'il le connaît aussi, et sous TLS le login est lié au
  certificat du serveur (le *channel binding*, RFC 5929), donc un *man in the middle* avec un autre certificat ne peut
  pas le relayer. Un serveur qui demande moins de 4 096 tours de PBKDF2, ou dont la preuve est fausse, est refusé. MySQL
  se connecte par *caching_sha2_password* : son login complet n'envoie le mot de passe que sous TLS, ou scellé avec la
  clé RSA du serveur. Un serveur qui demande le mot de passe en clair sans TLS, sur un réseau, est refusé.
- **Les valeurs jamais dans le texte.** Un paramètre va dans son propre champ du protocole, jamais dans le SQL, et chaque
  appel exécute une seule instruction : un texte qui en cache une seconde est une `Err` de code `statements`, sur chaque
  serveur.
- **Borné.** Un message qui annonce plus de 1 Go est refusé tout de suite, et une connexion ne met pas plus de
  `connect_timeout` à s'ouvrir.

Les tests de Cesia jouent ces attaques avec de faux serveurs écrits en Cesia, dans le test lui-même, donc ils tournent
partout, sans base de données : un serveur qui refuse TLS, un qui envoie des octets avant, une preuve SCRAM forgée, trop
peu de tours, un *nonce* (un nombre à usage unique) qui n'est pas celui du client, un message de 2 Go, MySQL sans TLS, et
MySQL qui demande le mot de passe en clair.

## Comment c'est fait

Les deux protocoles sont écrits dans l'OCaml de Cesia, dans un *plugin* (un module chargé à la demande),
`cesia_sqlnet.cmxs`, que le plugin de SQLite charge à la première URL d'un serveur ou liste d'instructions, donc un
programme qui n'en utilise pas n'en paie jamais rien, pas même à son démarrage. [std/sql] exécute le même code Cesia sur
chaque base et n'a aucun appel à lui pour les serveurs : les fonctions natives de [std/sqlite3] qu'il appelle passent à
ce plugin le pool, la connexion ou le curseur d'un serveur, ou une liste d'instructions, aux endroits où elles
distinguent déjà un handle ou un texte de SQLite d'une mauvaise valeur. Un programme de SQLite ne charge aucune ligne
du code d'un serveur, et exécute les mêmes instructions qu'avant l'arrivée des serveurs. Il ne demande aucune
bibliothèque cliente : TLS passe par l'OpenSSL que Cesia utilise déjà. Deux autres façons ont d'abord été
construites et mesurées sur les trois mêmes chemins, une ligne par sa clé, 1 000 lignes, et 1 000 inserts : libpq, la
bibliothèque C de PostgreSQL, appelée depuis OCaml, et le protocole écrit en Cesia par-dessus [std/net]. La vitesse de
chacune, médianes de 11 mesures chacune, alternées, sur PostgreSQL 18 sur la même machine, le client épinglé sur quatre
cœurs et le serveur sur quatre autres :

| | libpq depuis OCaml | le protocole en Cesia | le protocole en OCaml, gardé |
|---|---|---|---|
| une ligne par sa clé | 56,8 µs | 77,2 µs | 50,7 µs |
| 1 000 lignes | 1 850 µs | 3 721 µs | 1 101 µs |
| 1 000 inserts, en pipeline | 16,4 ms | 28,0 ms | 17,4 ms |
| mémoire du processus | 16 Mo | 21 à 27 Mo | 12 Mo |

Le protocole en OCaml lit 1 000 lignes 40 % plus vite que libpq (p < 0,001), car il décode le format binaire directement
en valeurs de Cesia, là où libpq donne des textes à convertir à nouveau ; une ligne par sa clé et les inserts vont aussi
vite (les écarts, 11 % et 6 %, sont dans le bruit : p = 0,10 et 0,60). Il ne demande aucune bibliothèque qu'un système
pourrait ne pas avoir, ne lit ni fichier de mots de passe ni variable d'environnement en dehors des permissions du
programme, et attend dans la fibre sur la socket elle-même : libpq, attendue de la même façon, s'est bloquée dans 2 de
ses 11 mesures de 1 000 lignes, à attendre des données qu'elle avait déjà lues d'avance.

## Pour aller plus loin

- PostgreSQL Global Development Group. « Frontend/Backend Protocol », *PostgreSQL 18 Documentation*, chapitre 54.
  <https://www.postgresql.org/docs/18/protocol.html>. Les messages du démarrage, de la requête étendue, des pipelines, de
  COPY et de l'annulation.
- Oracle. « MySQL Client/Server Protocol ». <https://dev.mysql.com/doc/dev/mysql-server/latest/PAGE_PROTOCOL.html>, et
  MariaDB. « Clients & Utilities: MariaDB protocol ». <https://mariadb.com/kb/en/clientserver-protocol/>. Les paquets de
  MySQL et ce qu'y ajoute MariaDB.
- C. Newman, A. Menon-Sen, A. Melnikov, N. Williams. « Salted Challenge Response Authentication Mechanism (SCRAM) ». RFC
  5802, 2010, et T. Hansen. « SCRAM-SHA-256 and SCRAM-SHA-256-PLUS ». RFC 7677, 2015. Le login de PostgreSQL.
- J. Altman, N. Williams, L. Zhu. « Channel Bindings for TLS ». RFC 5929, 2010. `tls-server-end-point`, qui lie le login
  au certificat du serveur.
- Hal Berenson et d'autres. « A Critique of ANSI SQL Isolation Levels ». *SIGMOD 1995*. Ce que permet chaque niveau
  d'isolation.
- Dan R. K. Ports, Kevin Grittner. « Serializable Snapshot Isolation in PostgreSQL ». *Proceedings of the VLDB
  Endowment* 5(12):1850–1861, 2012. Pourquoi les transactions serializable de PostgreSQL échouent avec 40001, et pourquoi
  les relancer est juste.

Chacun avec son lien dans [Références](references.md#bases-de-données).

## La suite

Vos programmes gardent leurs données, dans un fichier ou sur un serveur. Le chapitre suivant, [Tests](tests.md), vérifie
qu'ils continuent de faire ce qu'ils doivent.
