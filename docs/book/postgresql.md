# PostgreSQL

This page gathers what [std/sql] does on PostgreSQL, to look up. The chapter [SQL servers](sql.md) teaches the calls,
which are the same on every database; here is what is PostgreSQL's own: its URL, its logins, its types, and what only it
has.

## A server to try things on

On a machine with Docker, one command starts PostgreSQL 18, with the user `shop`, the password `secret` and a database
`shop`:

```bash
docker run -d --name shop-db -p 127.0.0.1:5432:5432 -e POSTGRES_USER=shop -e POSTGRES_PASSWORD=secret postgres:18
cesia run --allow net=localhost:5432 shop.ce
```

with, in `shop.ce`, `db = sql.Open("postgres://shop:secret@localhost/shop")!`. On this machine the connection needs no
TLS; any other host gets TLS checked by default. `docker rm -f shop-db` removes it with its data.

## The URL

`postgres://USER:PASSWORD@HOST:PORT/DATABASE`, or `postgresql://`; the port is 5432 when it is left out. The options of
[SQL servers](sql.md#opening-a-server) apply, and `host=/run/postgresql` goes through the Unix socket of that folder:
the login is then the server's `local` line of `pg_hba.conf`, often `peer` or `trust`, and needs no TLS.

| `sslmode` | What it checks | When |
|---|---|---|
| `disable` | nothing: no TLS | a server on this machine, by default |
| `require` | TLS, any certificate | a network you trust, against eavesdropping only |
| `verify-ca` | TLS, a certificate signed by a known authority | a server whose name isn't in its certificate |
| `verify-full` | TLS, signed, and for the name of the host | any other host, by default |

`prefer` and `allow`, two other modes of PostgreSQL's URLs, are refused: they would fall back to no TLS when a man in the middle says the
server doesn't do it.

## Logins

| What the server asks | What Cesia does |
|---|---|
| `scram-sha-256` | SCRAM-SHA-256; over TLS SCRAM-SHA-256-PLUS, bound to the server's certificate, when the server offers it |
| `md5` | the MD5 of the password and a salt, as asked: weak, kept for old servers; prefer `scram-sha-256` |
| `password` | the password in clear: only over TLS, or to this machine; otherwise refused before anything is sent |
| `trust`, `peer` | nothing to send |
| `cert` | the certificate of `sslcert` and `sslkey`, whose name is the user |

A SCRAM login checks the server's proof: a server that doesn't know the password can't pretend it does. One that asks
for fewer than 4,096 rounds, or sends a nonce that doesn't start with the client's, is refused.

## Types

Results come in binary for the types below, and as text, decoded, for the others:

| PostgreSQL | Cesia | PostgreSQL | Cesia |
|---|---|---|---|
| `boolean` | `true`, `false` | `text`, `varchar`, `char`, `name` | `Text` |
| `smallint`, `integer`, `bigint` | `Int` | `uuid`, `inet`, `cidr`, an enum | `Text` |
| `real`, `double precision` | `Float` | `bytea` | `Text` of the bytes |
| `numeric` | `Int` for a scale of 0; else `Text`, exact | `json`, `jsonb` | the value |
| `date`, `timestamp`, `timestamptz` | `date.Date`, in UTC | `time`, `interval` | `Text` |
| arrays, as `text[]` | lists | `NULL` | `missing` |

A parameter takes the type of the place it goes: `where id = ?` sends an `Int` for an `integer` column. Where nothing
says the type, as `select ? as n`, PostgreSQL makes it `text`, as with every driver: write `select ?::int as n`. A list
sent to a column of an array type becomes an array; sent elsewhere, JSON.

## What only PostgreSQL has

- `returning`: `insert ... returning id` gives the rows written, through [sql.One] or [sql.Query]. `LastId` is `missing`.
- `??` in a statement is the operator `?` of `jsonb`, since `?` alone is a parameter.
- `COPY ... FROM STDIN` through [sql.Exec], its data where the parameters go, and `COPY ... TO STDOUT` through
  [sql.Each], as rows `{Data}`: the fastest way in and out ([SQL servers](sql.md#copy-on-postgresql)).
- `LISTEN` through [sql.Each], each notification a row `{Channel, Payload, Sender}`; `NOTIFY` is `select pg_notify(?, ?)`
  ([SQL servers](sql.md#notifications-on-postgresql)).
- [sql.Each] reads through a portal, 1,024 rows at a time: a result of any size in little memory.
- A list of statements given to [sql.Exec] or [sql.Query] goes in a pipeline, then all the answers are read: one round
  trip; those a connection never ran are prepared together first, Parse and Describe of each and one Sync.
- A transaction's `BEGIN` goes with its first statement, in the same round trip, and with the isolation a `set
  transaction isolation level` before it asked.
- `numeric` is read by its declared scale, from the type modifier of RowDescription: `numeric(p)` and `numeric(p, s)`
  with `s` ≤ 0 are `Int` (past 63 bits, an `Err` with Code `22003`); `numeric(10, 2)` and a `numeric` without
  precision, as `sum(bigint)` and `avg` give, are `Text`, exact, whatever the value: `5.00` stays `"5.00"`.

## Statements kept

Each connection keeps up to 256 prepared statements, by their text; past that, the half used least recently is closed.
A statement whose result changed shape, as after `alter table`, is prepared again at its next run outside a
transaction; inside one, PostgreSQL has already failed the transaction, and its `Err` (code `0A000`) is the
transaction's, to run again. A connection whose statements the server forgot, as after `DISCARD ALL`, prepares them
again. Behind PgBouncer in `transaction` mode, version 1.21 or later keeps prepared statements by itself
(`max_prepared_statements`); an older one needs `session` mode.

## Errors

The codes are PostgreSQL's own SQLSTATE, unchanged: the table of [SQL servers](sql.md#errors-the-same-on-every-server)
lists those a program checks most. `Constraint` names the constraint of a `23xxx` error, as `notes_title_key`.

## Further reading

- PostgreSQL Global Development Group. "Frontend/Backend Protocol", *PostgreSQL 18 Documentation*, chapter 54.
  <https://www.postgresql.org/docs/18/protocol.html>.
- PostgreSQL Global Development Group. "Client Authentication", chapter 20.
  <https://www.postgresql.org/docs/18/client-authentication.html>. The methods of `pg_hba.conf`.
- PostgreSQL Global Development Group. "PostgreSQL Error Codes", appendix A.
  <https://www.postgresql.org/docs/18/errcodes-appendix.html>.
