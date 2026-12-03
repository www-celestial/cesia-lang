# MySQL and MariaDB

This page gathers what [std/sql] does on MySQL and MariaDB, to look up. The chapter [SQL servers](sql.md) teaches the
calls, which are the same on every database; here is what is theirs: the URL, the logins, the types, and where the two
servers differ.

## A server to try things on

On a machine with Docker, one command starts MySQL 8.4, or MariaDB 11.8, with the user `shop`, the password `secret` and
a database `shop`:

```bash
docker run -d --name shop-db -p 127.0.0.1:3306:3306 -e MYSQL_ROOT_PASSWORD=root-secret -e MYSQL_DATABASE=shop \
  -e MYSQL_USER=shop -e MYSQL_PASSWORD=secret mysql:8.4
docker run -d --name shop-db -p 127.0.0.1:3306:3306 -e MARIADB_ROOT_PASSWORD=root-secret -e MARIADB_DATABASE=shop \
  -e MARIADB_USER=shop -e MARIADB_PASSWORD=secret mariadb:11.8
cesia run --allow net=localhost:3306 shop.ce
```

with, in `shop.ce`, `db = sql.Open("mysql://shop:secret@localhost/shop")!`, the same URL for both. `docker rm -f shop-db`
removes it with its data.

## The URL

`mysql://USER:PASSWORD@HOST:PORT/DATABASE`, the port 3306 when it is left out; the options of
[SQL servers](sql.md#opening-a-server) apply, `sslmode` as on [PostgreSQL](postgresql.md#the-url). `socket=/run/mysqld/mysqld.sock`
goes through the Unix socket of the server, which needs no TLS. Each connection speaks `utf8mb4`, every character of
Unicode, and UTC, so that a `date.Date` means the same time whatever the server's zone.

## Logins

| What the server asks | What Cesia does |
|---|---|
| `caching_sha2_password`, MySQL's default | its fast path, a hash of the password and a nonce; its full path, the first login after a restart, sends the password over TLS, or sealed with the server's RSA key (OAEP) without TLS |
| `mysql_native_password`, MariaDB's default | the SHA-1 hash of the password and a nonce: weak, kept for old servers |
| `sha256_password` | the password over TLS, or sealed with the server's RSA key |
| `mysql_clear_password` | the password in clear: only over TLS or a Unix socket; on a network without TLS, refused before it is sent |
| `client_ed25519`, `parsec` of MariaDB | not spoken: an `Err` that names the method, with the code `28000` |

A server may switch the login to another method once; a second switch is refused.

## Types

Results come in MySQL's binary protocol, each cell decoded by its column's type:

| MySQL and MariaDB | Cesia | MySQL and MariaDB | Cesia |
|---|---|---|---|
| `tinyint(1)`, `bool`, `bit(1)` | `true`, `false` | `char`, `varchar`, `text`, `enum`, `set` | `Text` |
| `tinyint` to `bigint`, `year` | `Int` | `binary`, `varbinary`, `blob` | `Text` of the bytes |
| `bigint unsigned` past 63 bits | an `Err` with code `22003` | `json`, MariaDB's `json` | the value |
| `float`, `double` | `Float` | `date`, `datetime`, `timestamp` | `date.Date`, in UTC |
| `decimal` | `Int` for a scale of 0; else `Text`, exact | `time` | `Text`, as `-12:30:00` |
| `0000-00-00` | the `Text` `0000-00-00` | `NULL` | `missing` |

## Where they differ

- A list of statements given to [sql.Exec] or [sql.Query] goes one statement after another inside a transaction or a
  savepoint, sent before their answers are read; MySQL runs the statements after a failure too, before the rollback
  undoes them. A statement that commits by itself, as `create table` does on MySQL, commits what came before it. A list
  or a dictionary in its parameters goes as JSON, as for one statement.
- `decimal` is read by its declared scale: `decimal(p, 0)` is an `Int`, `sum(...)` of integers included (a
  `decimal(32, 0)` or wider), past 63 bits an `Err` with Code `22003`; `decimal(10, 2)` and `avg(...)` are `Text`, exact,
  whatever the value: `5.00` stays `"5.00"`.
- MariaDB sends the columns of a prepared statement once, and not again with each result: fewer bytes for each run.
- `LastId` of [sql.Exec] is the id of the row inserted, the first of them for an insert of several rows.
- `timeout` in the URL cancels a statement with `KILL QUERY` on a connection of its own; it ends the statement only, not the
  connection, which stays in the pool.
- [sql.Script] runs several statements, separated by `;`, in one round trip: Cesia turns on MySQL's multiple statements
  for that call alone, so that no other call can carry a second statement.
- No `COPY` and no `LISTEN`: the server refuses them as any statement it doesn't know, `42601`.
- The isolation is *repeatable read* by default on both. A `set transaction isolation level` as the first statement of a
  transaction goes before its `START TRANSACTION`, as MySQL wants it, and `release` of [sql.Transaction]'s savepoints
  goes as `release savepoint`. MySQL's *serializable* takes locks rather than failing with `40001`: two transactions
  that would conflict wait for each other, and one of them ends with a deadlock, `40P01`, run again the same way.

## Errors

A server's error number becomes the SQLSTATE of PostgreSQL that means the same, as the table of
[SQL servers](sql.md#errors-the-same-on-every-server) shows. One without an equivalent keeps the SQLSTATE that MySQL
sends with it, or, when that is only the general `HY000`, becomes `mysql-` and its number, as `mysql-1290`: a program can
still tell it from the others. `Message` is the server's.

## Further reading

- Oracle. "MySQL Client/Server Protocol". <https://dev.mysql.com/doc/dev/mysql-server/latest/PAGE_PROTOCOL.html>.
- Oracle. "Caching SHA-2 Pluggable Authentication", *MySQL 8.4 Reference Manual*.
  <https://dev.mysql.com/doc/refman/8.4/en/caching-sha2-pluggable-authentication.html>.
- MariaDB. "Clients & Utilities: MariaDB protocol". <https://mariadb.com/kb/en/clientserver-protocol/>.
- Oracle. "Server Error Message Reference". <https://dev.mysql.com/doc/mysql-errors/8.4/en/server-error-reference.html>.
