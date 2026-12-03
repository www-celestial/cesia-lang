# SQL servers: PostgreSQL, MySQL and MariaDB

In this chapter your program talks to a database server: PostgreSQL, MySQL or MariaDB. [std/sql] is the same as in
[SQLite](sqlite.md): the same calls, rows, transactions and errors; only the URL given to [sql.Open] changes. You will
open a server, read and write rows, retry a transaction that a conflict stopped, load many rows at once, stream a large
result, hear the server's notifications, and see what keeps the connection safe. What is each server's own, its logins
and its types, is on the pages [PostgreSQL](postgresql.md) and [MySQL and MariaDB](mysql.md).

![One program, one API: sql.Open reads the URL; sqlite: goes to SQLite in the process, postgres:// to PostgreSQL's driver, mysql:// to MySQL's and MariaDB's, each over its own protocol, with a pool of connections between the fibers and the server.](images/sql-backends.svg)

## Opening a server

The URL names the server, the user and the database:

```cesia norun
use std/sql
use std/result
db = sql.Open("postgres://shop:secret@db.example.com:5432/shop")!
db = sql.Open("mysql://shop:secret@db.example.com:3306/shop")!
```

`postgres://` (or `postgresql://`) is PostgreSQL; `mysql://` is MySQL 8 and later, and MariaDB, which speaks the same
protocol. The port is 5432 or 3306 when it is left out. A character of the user, the password or the database that a URL
can't hold is written in `%` and two hexadecimal digits: `@` is `%40`, `:` is `%3A`, `/` is `%2F`.

The program needs the permission of the network for that server, and nothing else:

```bash
cesia run --allow net=db.example.com:5432 shop.ce
```

Options come after `?`, joined by `&`:

| Option | Values | What it does |
|---|---|---|
| `sslmode` | `disable`, `require`, `verify-ca`, `verify-full` | TLS: off; on without checking the certificate; on, signed by a known authority; on, signed and for the name of the host. |
| `sslrootcert` | a path | The authorities that sign the server's certificate, instead of the system's: needs `read=` on it. |
| `sslcert`, `sslkey` | two paths | A certificate of the client and its key, for a server that asks who connects: needs `read=` on both. |
| `connect_timeout` | seconds, 10 by default | How long a new connection may take, its login included. |
| `timeout` | seconds | How long a statement may run: past it, the server is asked to cancel it (below). |
| `application_name` | a name | PostgreSQL shows it in `pg_stat_activity`: `cesia` by default. |
| `host` | a folder, from `/` | PostgreSQL through its Unix socket in that folder, `.s.PGSQL.PORT`: needs `write=` on the folder. |
| `socket` | a file, from `/` | MySQL through its Unix socket: needs `write=` on the file. |

An option it doesn't know is an `Err` with the code `url`, rather than a setting silently ignored. Cesia reads no
password file, no environment variable and no service file: what connects is what the URL says, so a program does only
what its permissions show.

[sql.Open] also takes `max`, the number of connections, 8 by default, and `wait`, how long a call may wait for one. A
connection is opened when a call first needs one, so opening never fails because the server is down: the first call says
it. Which server answers, and its version, is a question of SQL, as everything a server has beyond SQLite:

```cesia norun
sql.One("select version() as v", [], db) --> result.Ok({V: "PostgreSQL 18.1 on x86_64-pc-linux-gnu, ..."})
```

## The same calls

Everything of [SQLite](sqlite.md) works the same: [sql.Exec], [sql.Query], [sql.One], [sql.Each], [sql.Table],
[sql.Script], [sql.Transaction], rows as dictionaries whose keys are the columns as public names, `as = Note.From` for
structs. Parameters are always `?`, on every server; Cesia writes them `$1`, `$2` for PostgreSQL. A `?` inside quotes or
a comment is no parameter, and `??` is a `?` itself, for PostgreSQL's operators of `jsonb`, as `tags ?? 'red'`:

```cesia norun
sql.Script("create table notes (id bigint generated always as identity primary key, title text not null unique)", db)!
sql.Exec("insert into notes (title) values (?)", ["buy bread"], db) --> result.Ok({Changed: 1, LastId: missing})
sql.One("select id, title from notes where title = ?", ["buy bread"], db) --> result.Ok({Id: 1, Title: "buy bread"})
```

On PostgreSQL `LastId` is `missing`: ask for the id with `returning id`, which works for any column and any number of
rows. On MySQL and MariaDB, `LastId` is the id of the row inserted, as on SQLite.

Each statement is prepared once per connection, the first time it runs, and kept: its later runs send only the
parameters, and read the answer in binary, so a number is never written out in text and parsed back.

### Values

| On the server | In Cesia |
|---|---|
| `boolean`; MySQL's `tinyint(1)` and `bit(1)` | `true`, `false` |
| `smallint`, `integer`, `bigint` | an `Int`; one past 63 bits is an `Err` with code `22003`, never a wrong number |
| `real`, `double precision`, `float`, `double` | a `Float` |
| `numeric`, `decimal` | by the column's declared scale, never by the value: an `Int` for a scale of 0, `numeric(p)` or `decimal(p, 0)` (a value past 63 bits is an `Err` with Code `22003`, as for any integer: cast it to text in the statement); a `Text`, exact, for any other, `numeric(10, 2)` and a `numeric` without precision included |
| `text`, `varchar`, `char`, `uuid`, `inet`, enums | a `Text` |
| `bytea`, `blob` | a `Text` of the bytes |
| `date`, `timestamp`, `timestamptz`, `datetime` | a `date.Date`, in UTC; `infinity` is a `Text` |
| `time`, `interval` | a `Text` |
| `json`, `jsonb` | the value of the JSON: dictionaries, lists, numbers, texts |
| PostgreSQL's arrays, as `integer[]` | lists |
| NULL | `missing` |

A parameter is `missing`, a Bool, a number, a `Text`, a `date.Date` (sent as its UTC time), a list or a dictionary (sent
as JSON, or as an array to a PostgreSQL column of an array type). PostgreSQL gives each parameter the type of where it
goes: `select ? as n` alone in a select is a text, as in every driver of PostgreSQL; write `select ?::int as n`.

## Errors, the same on every server

A server's error is an `Err` of `{Kind: "sql", Code, Message}`, and `Constraint` when the error names one. The codes are
PostgreSQL's, the five characters of SQL's standard *SQLSTATE*; MySQL's and MariaDB's numbers are turned into the same
codes, so a program checks one code whatever the server:

| Code | What happened | MySQL and MariaDB |
|---|---|---|
| `23505` | a value that must be unique is taken | 1062, 1586 |
| `23503` | a row points nowhere, or is pointed at | 1451, 1452 |
| `23502` | a value that can't be NULL is missing | 1048, 1364 |
| `23514` | a `check` failed | 3819, 4025 |
| `40001` | serialization failure: the transaction must start again | 1020 |
| `40P01` | deadlock: the transaction must start again | 1213 |
| `55P03` | a lock not obtained in time | 1205 |
| `57014` | the statement was cancelled, past its timeout | 3024, 1969, 1317 |
| `42P01`, `42703`, `42601` | no such table, no such column, a syntax error | 1146, 1054, 1064 |
| `28P01` | wrong password | 1045 |
| `08001`, `08006` | can't connect, the connection was lost | |

```cesia norun
sql.Exec("insert into notes (title) values (?)", ["buy bread"], db) then result.MapErr(it.Code) --> result.Err("23505")
```

## Transactions

[sql.Transaction] works as on SQLite, savepoints included; `read = true` opens it `READ ONLY`, and a write in it is an
`Err`. Its isolation is the server's own, *read committed* on PostgreSQL, *repeatable read* on MySQL and MariaDB, unless
its first statement sets another, in SQL: `set transaction isolation level` and `serializable`, `repeatable read`,
`read committed` or `read uncommitted`. Cesia sends the `BEGIN` of a transaction with its first statement that runs, so
that this one can still set the level, which MySQL wants before `START TRANSACTION`, and so that the `BEGIN` costs
PostgreSQL no round trip of its own. SQLite takes the statement and does nothing: each of its transactions is
serializable already.

At *serializable*, the server lets transactions run side by side but stops one whose result no order of them could give:
an `Err` with the code `40001`. A deadlock, two transactions each waiting for the other, ends one of them with `40P01`.
Both mean: nothing was kept, start the whole transaction again, and both codes are the same on every server:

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

![Two serializable transactions each read the row the other writes; the server lets the first commit and stops the second with 40001, which says to run it again, and the second try commits.](images/sql-retry.svg)

A connection given back to the pool with its transaction still open, as after a panic, is rolled back first: the next
call never inherits half a transaction.

## Many rows

### In

A list of statements, with a list of their parameters, one for each, runs all or none, and on a server in one round
trip. [sql.Exec] gives the `{Changed, LastId}` of each, [sql.Query] the rows of each:

```cesia norun
use std/value
rows = [["note $k"] for k in 1..1000]
add = "insert into notes (title) values (?)"
done = sql.Exec([add for r in rows], rows, db)!
value.Len(done) --> 1000
```

The server gets them without waiting for each answer: on PostgreSQL a *pipeline*, every statement sent, then one `Sync`,
read in one round trip; on MySQL and MariaDB the statements sent one after another before the answers are read. A round
trip to a server in another building costs about a millisecond, so 1,000 rows that each wait for their answer take a
second, and a pipeline a few milliseconds.

![On the left, each insert waits for its answer: 1,000 round trips. On the right, the pipeline sends the 1,000 inserts, then reads the 1,000 answers: one round trip.](images/sql-pipeline.svg)

The statements may differ, as pgx's `Batch` does in Go: an order and its lines in one round trip, then what they made:

```cesia norun
order = ["insert into orders (id, customer) values (?, ?)", "insert into order_lines (order_id, item, price) values (?, ?, ?)", "insert into order_lines (order_id, item, price) values (?, ?, ?)"]
sql.Exec(order, [[7, "Ana"], [7, "tea", 4], [7, "cups", 12]], db) then result.MapOk(l -> [s.Changed for s in l]) --> result.Ok([1, 1, 1])
sql.Query(["select sum(price) as total from order_lines where order_id = ?", "select count(*) as n from orders"], [[7], []], db) --> result.Ok([[{Total: 16}], [{N: 1}]])
```

On PostgreSQL the statements this connection never ran are prepared first, together, in one round trip of their own,
then all of them go with one `Sync`: outside a transaction they make one of their own, inside one a savepoint, so a
failure undoes this call alone. MySQL and MariaDB get them inside a transaction or a savepoint, sent before their answers
are read; MySQL runs those after a failure too, before the rollback undoes them all. SQLite runs them one after the other
in a transaction, or in a savepoint inside one. Their values are converted as for one statement: a `date.Date` is its
time in UTC, a list or a dictionary its JSON on MySQL, MariaDB and SQLite. For the most rows, on PostgreSQL, `COPY` is
faster still (below).

### Out

[sql.Each] streams a result of any size: on PostgreSQL through a *portal*, which sends 1,024 rows each time Cesia asks;
on MySQL the rows are read from the connection as the function takes them, so memory holds one batch at a time.

### COPY, on PostgreSQL

`COPY` is PostgreSQL's fastest way in and out, and takes the same calls. [sql.Exec] of `COPY ... FROM STDIN` takes its
data where the parameters go: a text in COPY's format, a list of texts or of rows, or a function that gives these one
after the other, then `missing`. A row is a list of values: `missing` is NULL, a list an array, a dictionary its JSON, a
`date.Date` its time in UTC. [sql.Each] of `COPY ... TO STDOUT` gives its output as rows `{Data}`, each about 64 kB of
whole lines, as a file or an HTTP response takes them:

```cesia norun
use std/date
use std/sys
sql.Exec("copy notes (title) from stdin", "pack\ngo\n", db) --> result.Ok({Changed: 2, LastId: missing})
sql.Exec("copy notes (title, due) from stdin", [["pay rent", date.Date(2026, 12, 5)], ["call Bo", missing]], db) --> result.Ok({Changed: 2, LastId: missing})
sql.Each(r -> sys.Append("notes.csv", r.Data), "copy (select title from notes) to stdout (format csv)", [], db)
```

A value that no row can hold, an `Err` or a panic of the function sends `CopyFail`: nothing of the data is kept.

## Notifications, on PostgreSQL

`NOTIFY` tells every connection that listens to a channel that something changed, without a query to ask again and again.
[sql.Each] of `LISTEN` takes a connection of the pool and gives the function each notification as a row `{Channel,
Payload, Sender}`, of the channels the statement names and of those its parameters give, as they come, until the
function gives an `Err`: then `UNLISTEN *`, and the connection goes back to the pool. `pg_notify` sends one, delivered
when its transaction commits:

```cesia norun
use std/fiber
use std/io
heard(n) = io.Print("$(n.Channel): $(n.Payload)")
listener = fiber.Spawn(() -> sql.Each(heard, "listen orders", ["stock"], db))
sql.Exec("select pg_notify(?, ?)", ["orders", "42"], db)!
```

It prints `orders: 42`. The listener waits in its own fiber, holding one of the `max` connections while it listens;
[fiber.Cancel] stops it, and its connection then closes. When the connection is lost, [sql.Each] gives an `Err` with the
code `08006`: listen again, then read what changed meanwhile, since notifications sent while nobody listened are gone.

## Waiting, timeouts and the pool

A call that waits for the server waits in its fiber: the other fibers run meanwhile, as with a request of [HTTP](http.md).
A pool of `max` connections serves them; a call that finds them all busy waits at most `wait` seconds, then gives an
`Err` with the code `pool`. A connection that the server closed while it waited in the pool is noticed when it is taken,
and replaced.

`timeout` in the URL stops a statement that runs too long: past it, Cesia asks the server to cancel it, PostgreSQL's
`CancelRequest` or MySQL's `KILL QUERY` on a connection of their own, reads what the server answers so the connection stays
usable, and gives an `Err` with the code `57014`:

```cesia norun
db = sql.Open("postgres://shop:secret@localhost/shop?timeout=2")!
sql.One("select pg_sleep(10)", [], db) then result.MapErr(it.Code) --> result.Err("57014")
```

## Safe connections

What a man in the middle, a forged server or a value from a user can try, and what each driver does:

- **TLS by default off this machine.** A host other than `localhost`, `127.x` or `::1` gets `sslmode=verify-full`: TLS 1.2
  at least, and a certificate signed by an authority of the system, or of `sslrootcert`, for the name of the host. A
  server that refuses TLS is refused, never answered in clear: a man in the middle can't downgrade the connection.
  `sslmode=disable` is written out when it is meant.
- **No bytes before TLS.** PostgreSQL's server answers `S` to the request of TLS; a byte that follows it, before the
  handshake, is refused, since it would be read as the server's once TLS began (CVE-2021-23222).
- **The password never in clear on a network.** PostgreSQL logs in with *SCRAM-SHA-256* (RFC 5802, 7677): the password
  never leaves the program, the server proves it knows it too, and over TLS the login is bound to the server's
  certificate (*channel binding*, RFC 5929), so a man in the middle with another certificate can't relay it. A server
  that asks for fewer than 4,096 rounds of PBKDF2, or whose proof is wrong, is refused. MySQL logs in with
  *caching_sha2_password*: its full login sends the password only over TLS, or sealed with the server's RSA key. A
  server that asks for the password in clear without TLS, on a network, is refused.
- **Values never in the text.** A parameter goes in its own field of the protocol, never into the SQL, and each call runs
  one statement: a text that hides a second one is an `Err` with the code `statements`, on every server.
- **Bounded.** A message that announces more than 1 GB is refused at once, and a connection takes no longer than
  `connect_timeout` to open.

Cesia's tests run these attacks with fake servers written in Cesia, inside the test itself, so they run everywhere,
without a database: a server that refuses TLS, one that sends bytes before it, a forged SCRAM proof, too few rounds, a
nonce that isn't the client's, a message of 2 GB, MySQL without TLS, and MySQL asking for the password in clear.

## How it is built

Both protocols are written in Cesia's OCaml, in a plugin, `cesia_sqlnet.cmxs`, that SQLite's plugin loads at the first
URL of a server or list of statements, so that a program that doesn't use one never pays for it, not even at its start.
[std/sql] runs the same Cesia code on every database and has no call of its own for servers: the natives of
[std/sqlite3] that it calls hand a server's pool, connection or cursor, or a list of statements, to that plugin, at the
places where they already tell a handle or a text of SQLite's from a wrong value. A program of SQLite loads no line of a
server's code, and runs the instructions it ran before servers came. It needs no client library: TLS goes through the OpenSSL that
Cesia already uses. Two other ways were built first and measured on the same three paths, a row by its key, 1,000 rows,
and 1,000 inserts: libpq, PostgreSQL's own C library, called from OCaml, and the protocol written in Cesia over
[std/net]. How fast each was, the medians of 11 runs each, alternated, on PostgreSQL 18 on the same machine, the client pinned to four
cores and the server to four others:

| | libpq from OCaml | the protocol in Cesia | the protocol in OCaml, kept |
|---|---|---|---|
| a row by its key | 56.8 µs | 77.2 µs | 50.7 µs |
| 1,000 rows | 1,850 µs | 3,721 µs | 1,101 µs |
| 1,000 inserts, pipelined | 16.4 ms | 28.0 ms | 17.4 ms |
| memory of the process | 16 MB | 21 to 27 MB | 12 MB |

The protocol in OCaml reads 1,000 rows 40 % faster than libpq (p < 0.001), since it decodes the binary format straight
into Cesia's values, where libpq gives texts to convert again; a row by its key and the inserts are as fast (the
differences, 11 % and 6 %, are within the noise: p = 0.10 and 0.60). It needs no library that a system may lack, reads no
password file nor environment variable behind the program's permissions, and waits in the fiber on the socket itself:
libpq, waited for the same way, hung in 2 of its 11 runs of 1,000 rows, waiting for data it had already read ahead.

## Further reading

- PostgreSQL Global Development Group. "Frontend/Backend Protocol", *PostgreSQL 18 Documentation*, chapter 54.
  <https://www.postgresql.org/docs/18/protocol.html>. The messages of the startup, the extended query, pipelines, COPY and
  the cancel.
- Oracle. "MySQL Client/Server Protocol". <https://dev.mysql.com/doc/dev/mysql-server/latest/PAGE_PROTOCOL.html>, and
  MariaDB. "Clients & Utilities: MariaDB protocol". <https://mariadb.com/kb/en/clientserver-protocol/>. The packets of
  MySQL and what MariaDB adds.
- C. Newman, A. Menon-Sen, A. Melnikov, N. Williams. "Salted Challenge Response Authentication Mechanism (SCRAM)". RFC
  5802, 2010, and T. Hansen. "SCRAM-SHA-256 and SCRAM-SHA-256-PLUS". RFC 7677, 2015. The login of PostgreSQL.
- J. Altman, N. Williams, L. Zhu. "Channel Bindings for TLS". RFC 5929, 2010. `tls-server-end-point`, which binds the
  login to the server's certificate.
- Hal Berenson and others. "A Critique of ANSI SQL Isolation Levels". *SIGMOD 1995*. What each isolation level allows.
- Dan R. K. Ports, Kevin Grittner. "Serializable Snapshot Isolation in PostgreSQL". *Proceedings of the VLDB Endowment*
  5(12):1850–1861, 2012. Why PostgreSQL's serializable transactions fail with 40001, and why trying again is right.

Each with its link in [References](references.md#databases).

## Next

Your programs keep their data, in a file or on a server. The next chapter, [Tests](tests.md), checks that they keep
doing what they should.
