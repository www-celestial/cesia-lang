# PostgreSQL

Cette page rassemble ce que fait [std/sql] sur PostgreSQL, pour s'y reporter. Le chapitre [Serveurs SQL](sql.md)
enseigne les appels, qui sont les mêmes sur chaque base de données ; voici ce qui est propre à PostgreSQL : son URL, ses
logins, ses types, et ce que lui seul a.

## Un serveur pour essayer

Sur une machine avec Docker, une seule commande démarre PostgreSQL 18, avec l'utilisateur `shop`, le mot de passe
`secret` et une base `shop` :

```bash
docker run -d --name shop-db -p 127.0.0.1:5432:5432 -e POSTGRES_USER=shop -e POSTGRES_PASSWORD=secret postgres:18
cesia run --allow net=localhost:5432 shop.ce
```

avec, dans `shop.ce`, `db = sql.Open("postgres://shop:secret@localhost/shop")!`. Sur cette machine, la connexion n'a
pas besoin de TLS ; tout autre hôte a TLS, vérifié, par défaut. `docker rm -f shop-db` le supprime avec ses données.

## L'URL

`postgres://USER:PASSWORD@HOST:PORT/DATABASE`, ou `postgresql://` ; le port est 5432 quand il est omis. Les options de
[Serveurs SQL](sql.md#ouvrir-un-serveur) s'appliquent, et `host=/run/postgresql` passe par le socket Unix de ce dossier :
le login est alors celui de la ligne `local` du `pg_hba.conf` du serveur, souvent `peer` ou
`trust`, et n'a pas besoin de TLS.

| `sslmode` | Ce qu'il vérifie | Quand |
|---|---|---|
| `disable` | rien : pas de TLS | un serveur sur cette machine, par défaut |
| `require` | TLS, n'importe quel certificat | un réseau en qui vous avez confiance, contre l'écoute seulement |
| `verify-ca` | TLS, un certificat signé par une autorité connue | un serveur dont le nom n'est pas dans son certificat |
| `verify-full` | TLS, signé, et au nom de l'hôte | tout autre hôte, par défaut |

`prefer` et `allow`, deux autres modes des URL de PostgreSQL, sont refusés : ils retomberaient sur une connexion sans TLS dès qu'un *man in
the middle* (quelqu'un placé sur le chemin, qui lit et change ce qui passe) dirait que le serveur ne le fait pas.

## Les logins

| Ce que demande le serveur | Ce que fait Cesia |
|---|---|
| `scram-sha-256` | SCRAM-SHA-256 ; par TLS, SCRAM-SHA-256-PLUS, lié au certificat du serveur, quand le serveur le propose |
| `md5` | le MD5 du mot de passe et d'un sel, comme demandé : faible, gardé pour les vieux serveurs ; préférez `scram-sha-256` |
| `password` | le mot de passe en clair : seulement par TLS, ou vers cette machine ; sinon refusé avant que rien ne soit envoyé |
| `trust`, `peer` | rien à envoyer |
| `cert` | le certificat de `sslcert` et `sslkey`, dont le nom est l'utilisateur |

Un login SCRAM vérifie la preuve du serveur : un serveur qui ne connaît pas le mot de passe ne peut pas faire comme s'il
le connaissait. Un serveur qui demande moins de 4 096 tours, ou qui envoie un nonce (un nombre tiré au hasard pour ce
seul login) qui ne commence pas par celui du client, est refusé.

## Les types

Les résultats arrivent en binaire pour les types ci-dessous, et en texte, décodé, pour les autres :

| PostgreSQL | Cesia | PostgreSQL | Cesia |
|---|---|---|---|
| `boolean` | `true`, `false` | `text`, `varchar`, `char`, `name` | `Text` |
| `smallint`, `integer`, `bigint` | `Int` | `uuid`, `inet`, `cidr`, un enum | `Text` |
| `real`, `double precision` | `Float` | `bytea` | `Text` des octets |
| `numeric` | `Int` pour une scale (le nombre de chiffres après la virgule) de 0 ; sinon `Text`, exact | `json`, `jsonb` | la valeur |
| `date`, `timestamp`, `timestamptz` | `date.Date`, en UTC | `time`, `interval` | `Text` |
| les tableaux, comme `text[]` | des listes | `NULL` | `missing` |

Un paramètre prend le type de l'endroit où il va : `where id = ?` envoie un `Int` pour une colonne `integer`. Là où rien
ne dit le type, comme dans `select ? as n`, PostgreSQL en fait un `text`, comme avec tous les drivers : écrivez
`select ?::int as n`. Une liste envoyée à une colonne d'un type tableau devient un tableau ; envoyée ailleurs, du JSON.

## Ce que seul PostgreSQL a

- `returning` : `insert ... returning id` donne les lignes écrites, par [sql.One] ou [sql.Query]. `LastId` est
  `missing`.
- `??` dans une instruction est l'opérateur `?` de `jsonb`, puisque `?` seul est un paramètre.
- `COPY ... FROM STDIN` par [sql.Exec], ses données là où vont les paramètres, et `COPY ... TO STDOUT` par [sql.Each],
  en lignes `{Data}` : le moyen le plus rapide d'entrer et de sortir des données
  ([Serveurs SQL](sql.md#copy-sur-postgresql)).
- `LISTEN` par [sql.Each], chaque notification une ligne `{Channel, Payload, Sender}` ; `NOTIFY` s'écrit
  `select pg_notify(?, ?)` ([Serveurs SQL](sql.md#les-notifications-sur-postgresql)).
- [sql.Each] lit par un *portal* (un curseur du serveur), 1 024 lignes à la fois : un résultat de n'importe quelle
  taille dans peu de mémoire.
- Une liste d'instructions donnée à [sql.Exec] ou [sql.Query] part dans un *pipeline* (toutes envoyées à la suite),
  puis toutes les réponses sont lues : un seul aller-retour ; celles qu'une connexion n'a jamais exécutées sont d'abord
  préparées ensemble, le Parse et le Describe de chacune et un seul Sync.
- Le `BEGIN` d'une transaction part avec sa première instruction, dans le même aller-retour, et avec l'isolation qu'un
  `set transaction isolation level` placé avant elle a demandée.
- `numeric` est lu selon sa scale déclarée, d'après le type modifier (le complément du type) de RowDescription :
  `numeric(p)` et `numeric(p, s)` avec `s` ≤ 0 sont des `Int` (au-delà de 63 bits, une `Err` de code `22003`) ;
  `numeric(10, 2)` et un `numeric` sans précision, comme en donnent `sum(bigint)` et `avg`, sont des `Text`, exacts,
  quelle que soit la valeur : `5.00` reste `"5.00"`.

## Les instructions gardées

Chaque connexion garde jusqu'à 256 instructions préparées, par leur texte ; au-delà, la moitié la moins récemment
utilisée est fermée. Une instruction dont le résultat a changé de forme, comme après un `alter table`, est préparée à
nouveau à sa prochaine exécution hors d'une transaction ; dans une transaction, PostgreSQL a déjà fait échouer la
transaction, et l'`Err` qu'elle donne (code `0A000`) est celle de la transaction, à relancer. Une connexion dont le
serveur a oublié les instructions, comme après `DISCARD ALL`, les prépare à nouveau. Derrière PgBouncer (un pool de
connexions placé devant le serveur) en mode `transaction`, la version 1.21 ou plus garde elle-même les instructions
préparées (`max_prepared_statements`) ; une plus ancienne demande le mode `session`.

## Les erreurs

Les codes sont le SQLSTATE propre à PostgreSQL (le code de cinq caractères de la norme SQL), inchangé : la table de
[Serveurs SQL](sql.md#les-erreurs-les-mêmes-sur-chaque-serveur) liste ceux qu'un programme teste le plus. `Constraint`
nomme la contrainte d'une erreur `23xxx`, comme `notes_title_key`.

## Pour aller plus loin

- PostgreSQL Global Development Group. « Frontend/Backend Protocol », *PostgreSQL 18 Documentation*, chapitre 54.
  <https://www.postgresql.org/docs/18/protocol.html>.
- PostgreSQL Global Development Group. « Client Authentication », chapitre 20.
  <https://www.postgresql.org/docs/18/client-authentication.html>. Les méthodes de `pg_hba.conf`.
- PostgreSQL Global Development Group. « PostgreSQL Error Codes », annexe A.
  <https://www.postgresql.org/docs/18/errcodes-appendix.html>.
