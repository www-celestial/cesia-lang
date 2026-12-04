# MySQL et MariaDB

Cette page rassemble ce que fait [std/sql] sur MySQL et MariaDB, pour s'y reporter. Le chapitre
[Serveurs SQL](sql.md) enseigne les appels, qui sont les mêmes sur chaque base de données ; voici ce qui leur est
propre : l'URL, les logins, les types, et là où les deux serveurs diffèrent.

## Un serveur pour essayer

Sur une machine avec Docker, une seule commande démarre MySQL 8.4, ou MariaDB 11.8, avec l'utilisateur `shop`, le mot
de passe `secret` et une base `shop` :

```bash
docker run -d --name shop-db -p 127.0.0.1:3306:3306 -e MYSQL_ROOT_PASSWORD=root-secret -e MYSQL_DATABASE=shop \
  -e MYSQL_USER=shop -e MYSQL_PASSWORD=secret mysql:8.4
docker run -d --name shop-db -p 127.0.0.1:3306:3306 -e MARIADB_ROOT_PASSWORD=root-secret -e MARIADB_DATABASE=shop \
  -e MARIADB_USER=shop -e MARIADB_PASSWORD=secret mariadb:11.8
cesia run --allow net=localhost:3306 shop.ce
```

avec, dans `shop.ce`, `db = sql.Open("mysql://shop:secret@localhost/shop")!`, la même URL pour les deux.
`docker rm -f shop-db` le supprime avec ses données.

## L'URL

`mysql://USER:PASSWORD@HOST:PORT/DATABASE`, le port 3306 quand il est omis ; les options de
[Serveurs SQL](sql.md#ouvrir-un-serveur) s'appliquent, `sslmode` comme sur [PostgreSQL](postgresql.md#lurl).
`socket=/run/mysqld/mysqld.sock` passe par le socket Unix du serveur, qui n'a pas besoin de TLS. Chaque connexion parle
`utf8mb4`, tous les caractères d'Unicode, et son fuseau est UTC, pour qu'une `date.Date` désigne la même heure quel que
soit le fuseau du serveur.

## Les logins

| Ce que demande le serveur | Ce que fait Cesia |
|---|---|
| `caching_sha2_password`, celui de MySQL par défaut | son chemin rapide, un hash du mot de passe et d'un nonce (un nombre tiré au hasard pour ce seul login) ; son chemin complet, le premier login après un redémarrage, envoie le mot de passe par TLS, ou scellé avec la clé RSA du serveur (OAEP) sans TLS |
| `mysql_native_password`, celui de MariaDB par défaut | le hash SHA-1 du mot de passe et d'un nonce : faible, gardé pour les vieux serveurs |
| `sha256_password` | le mot de passe par TLS, ou scellé avec la clé RSA du serveur |
| `mysql_clear_password` | le mot de passe en clair : seulement par TLS ou par un socket Unix ; sur un réseau sans TLS, refusé avant d'être envoyé |
| `client_ed25519`, `parsec` de MariaDB | pas parlés : une `Err` qui nomme la méthode, avec le code `28000` |

Un serveur peut faire passer le login à une autre méthode une fois ; un second changement est refusé.

## Les types

Les résultats arrivent dans le protocole binaire de MySQL, chaque case décodée selon le type de sa colonne :

| MySQL et MariaDB | Cesia | MySQL et MariaDB | Cesia |
|---|---|---|---|
| `tinyint(1)`, `bool`, `bit(1)` | `true`, `false` | `char`, `varchar`, `text`, `enum`, `set` | `Text` |
| `tinyint` à `bigint`, `year` | `Int` | `binary`, `varbinary`, `blob` | `Text` des octets |
| `bigint unsigned` au-delà de 63 bits | une `Err` de code `22003` | `json`, le `json` de MariaDB | la valeur |
| `float`, `double` | `Float` | `date`, `datetime`, `timestamp` | `date.Date`, en UTC |
| `decimal` | `Int` pour une scale (le nombre de chiffres après la virgule) de 0 ; sinon `Text`, exact | `time` | `Text`, comme `-12:30:00` |
| `0000-00-00` | le `Text` `0000-00-00` | `NULL` | `missing` |

## Là où ils diffèrent

- Une liste d'instructions donnée à [sql.Exec] ou [sql.Query] part une instruction après l'autre dans une transaction ou
  un savepoint (un point de retour à l'intérieur d'une transaction), envoyées avant que leurs réponses soient lues ;
  MySQL exécute aussi les instructions qui suivent un échec, avant que le rollback (l'annulation) les défasse. Une
  instruction qui fait elle-même son commit, comme `create table` sur MySQL, fait aussi le commit de ce qui est venu
  avant elle. Une liste ou un dictionnaire dans ses paramètres part en JSON, comme pour une seule instruction.
- `decimal` est lu selon sa scale déclarée : `decimal(p, 0)` est un `Int`, `sum(...)` d'entiers compris (un
  `decimal(32, 0)` ou plus large), au-delà de 63 bits une `Err` de code `22003` ; `decimal(10, 2)` et `avg(...)` sont
  des `Text`, exacts, quelle que soit la valeur : `5.00` reste `"5.00"`.
- MariaDB envoie les colonnes d'une instruction préparée une seule fois, et plus avec chaque résultat : moins d'octets à
  chaque exécution.
- `LastId` de [sql.Exec] est l'id de la ligne insérée, la première d'entre elles pour un insert de plusieurs lignes.
- `timeout` dans l'URL annule une instruction avec `KILL QUERY` sur une connexion à part ; il ne termine que
  l'instruction, pas la connexion, qui reste dans le pool (les connexions gardées ouvertes pour les appels suivants).
- [sql.Script] exécute plusieurs instructions, séparées par `;`, en un seul aller-retour : Cesia active les instructions
  multiples de MySQL pour ce seul appel, pour qu'aucun autre appel ne puisse porter une seconde instruction.
- Pas de `COPY` ni de `LISTEN` : le serveur les refuse comme toute instruction qu'il ne connaît pas, `42601`.
- L'isolation est *repeatable read* par défaut sur les deux. Un `set transaction isolation level` en première
  instruction d'une transaction part avant son `START TRANSACTION`, comme MySQL le veut, et le `release` des savepoints
  de [sql.Transaction] part en `release savepoint`. Le *serializable* de MySQL prend des verrous plutôt que d'échouer
  avec `40001` : deux transactions qui entreraient en conflit s'attendent l'une l'autre, et l'une d'elles finit par un
  deadlock (un interblocage), `40P01`, à relancer de la même façon.

## Les erreurs

Le numéro d'erreur d'un serveur devient le SQLSTATE de PostgreSQL (le code de cinq caractères de la norme SQL) qui veut
dire la même chose, comme le montre la table de [Serveurs SQL](sql.md#les-erreurs-les-mêmes-sur-chaque-serveur). Un
numéro sans équivalent garde le SQLSTATE que MySQL envoie avec lui, ou, quand ce n'est que le `HY000` général, devient
`mysql-` suivi de son numéro, comme `mysql-1290` : un programme peut encore le distinguer des autres. `Message` est
celui du serveur.

## Pour aller plus loin

- Oracle. « MySQL Client/Server Protocol ». <https://dev.mysql.com/doc/dev/mysql-server/latest/PAGE_PROTOCOL.html>.
- Oracle. « Caching SHA-2 Pluggable Authentication », *MySQL 8.4 Reference Manual*.
  <https://dev.mysql.com/doc/refman/8.4/en/caching-sha2-pluggable-authentication.html>.
- MariaDB. « Clients & Utilities: MariaDB protocol ». <https://mariadb.com/kb/en/clientserver-protocol/>.
- Oracle. « Server Error Message Reference ». <https://dev.mysql.com/doc/mysql-errors/8.4/en/server-error-reference.html>.
