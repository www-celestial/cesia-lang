# A byte relay: what the transports of std carry

`relay.ce` takes the connections of visitors over TCP and carries each to `far.ce`, over TCP (direct), over TLS on a
connection of its own (tls), or on a stream of one QUIC connection (quic). `run.sh` runs it alone on one core, the rest on
others; `load.py` is the visitors.

2026-12-31, Intel Core i7-4720HQ (2.6 GHz, 4 cores), Linux 7.3.11, OpenSSL 4.1.1, ngtcp2 1.27.1, everything on the machine's
own link. Medians of 5 runs of 1.5 s for each measure, each run started once the machine was quiet; the lowest and the
highest between brackets.

| | direct | tls | quic | target |
|---|---|---|---|---|
| Mbit/s, 32 connections | 10,524 (9,912 to 10,775) | 4,122 (3,636 to 4,157) | 1,413 (1,172 to 1,698) | tls 1,000, quic 500 |
| Mbit/s, 1 connection | 10,750 | 3,948 | 1,163 | |
| seconds of CPU for a GB | 0.66 | 1.82 | 5.09 | |
| round trip of a byte, median | 45 us | 79 us | 400 us | under 1 ms |
| the same, 99th percentile | 64 us | 125 us | 1.9 ms | |
| at rest | 10 MB | 15 MB | 25 MB | 64 MB |
| with 10,000 silent connections (one run) | 94 MB | 513 MB | 138 MB | 256 MB; about 430 taken for tls |

Over TLS each silent visitor holds a connection of OpenSSL, 34.5 KB at the least whatever its settings (measured in C), and
51 KB here in all. Over QUIC they share one connection.

Before the bursts of `std/quic` (the datagrams of a turn read and written in one call), in turn with the figures above:
443 Mbit/s (340 to 544) on 32 connections and 14.1 s of CPU for a GB, 2.8 times as much.

This machine isn't the small server of a real relay: a slower core carries less, and a real link has losses and delays
that the machine's own has not.
