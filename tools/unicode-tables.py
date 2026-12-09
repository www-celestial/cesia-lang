#!/usr/bin/env python3
"""Writes the tables at the end of src/std/unicode.ce, the data of std/text's normalization and collation, from the
Unicode Character Database 16.0.0 and the root collation of CLDR 46 (UCA 16.0.0), as Cepheus's tools/unicode/gen.py
writes the tables of its text analyzer. Run it by hand when Unicode gives a new version:

  python3 -I tools/unicode-tables.py UCD_DIR CLDR_DIR src/std/unicode.ce

UCD_DIR holds UnicodeData.txt, DerivedNormalizationProps.txt and PropList.txt of
https://www.unicode.org/Public/16.0.0/ucd/; CLDR_DIR holds allkeys_CLDR.txt of CLDR's common/uca (release 46), the
root collation of CLDR in the format of the UCA's allkeys.txt. Every file must say its version, and Python's
unicodedata must be the same version as the UCD: the script checks the normalization it writes against Python's own,
for every code point (NFD, NFKD, and NFC and NFKC as unicode.ce composes), and stops at the first difference. It
replaces what follows the line MARK in the file; the layout of the data is told there (DATA_NOTE).
"""

import base64
import json
import re
import sys
import unicodedata

VERSION = "16.0.0"
NCP = 0x110000
SBASE, SCOUNT = 0xAC00, 11172


def die(msg):
    sys.stderr.write("unicode-tables.py: " + msg + "\n")
    sys.exit(1)


def read_lines(path):
    with open(path, encoding="utf-8") as f:
        return f.read().split("\n")


def property_file(path):
    lines = read_lines(path)
    if VERSION not in "\n".join(lines[:8]):
        die("%s does not say version %s" % (path, VERSION))
    out = []
    for line in lines:
        line = line.split("#", 1)[0]
        if not line.strip():
            continue
        fields = [x.strip() for x in line.split(";")]
        a, _, b = fields[0].partition("..")
        out.append((int(a, 16), int(b or a, 16), fields[1:]))
    return out


def canonical_order(cps, ccc):
    out = list(cps)
    for i in range(1, len(out)):
        c = out[i]
        j = i
        while j > 0 and ccc[c] != 0 and ccc[out[j - 1]] > ccc[c]:
            out[j] = out[j - 1]
            j -= 1
        out[j] = c
    return out


def b3(n):
    return bytes([(n >> 16) & 255, (n >> 8) & 255, n & 255])


MARK = "(* ---- The tables, written by tools/unicode-tables.py: don't edit them, run it again. ---- *)"
DATA_NOTE = """(* A JSON array of eight lists of whole numbers, read once by tables(): the code points whose
   Canonical_Combining_Class isn't 0, each and its class; the full canonical decompositions, each code point, the count
   of its decomposition and its code points (Hangul syllables are decomposed by the algorithm); the same of the full
   decompositions of compatibility, where they differ; the primary composites, first, second and composite; the ranges
   of Unified_Ideograph, first and last; the assigned ranges of Tangut, Nushu and Khitan, first, last, the base of
   their implicit weights and the code point their offsets count from (UCA, section 10.1.3); the collation elements of
   allkeys_CLDR.txt, the count of code points, the code points, the count of elements and the elements; and runs of
   single code points of one element each whose primary grows by a step, first, last, the element of the first and the
   step. An element is variable * 2^30 + primary * 2^14 + secondary * 2^5 + tertiary, or -primary when it is variable
   0, secondary 32 and tertiary 2, as most are. Unicode data files are Copyright (c) 1991-2024 Unicode, Inc., under the
   Unicode License v3 (https://www.unicode.org/license.txt). *)
"""


def main():
    if len(sys.argv) != 4:
        die("usage: unicode-tables.py UCD_DIR CLDR_DIR src/std/unicode.ce")
    ucd, cldr, target = sys.argv[1], sys.argv[2], sys.argv[3]
    if unicodedata.unidata_version != VERSION:
        die("Python's unicodedata is %s, not %s" % (unicodedata.unidata_version, VERSION))

    # ---- UnicodeData.txt: combining classes, decompositions, assigned code points ----
    ccc = [0] * NCP
    decomp = {}
    assigned = [False] * NCP
    first = None
    for line in read_lines(ucd + "/UnicodeData.txt"):
        if not line:
            continue
        f = line.split(";")
        cp = int(f[0], 16)
        if f[1].endswith(", First>"):
            first = cp
            continue
        lo = first if f[1].endswith(", Last>") else cp
        for c in range(lo, cp + 1):
            ccc[c] = int(f[3])
            assigned[c] = True
        first = None
        if f[5]:
            parts = f[5].split()
            tag = parts[0] if parts[0].startswith("<") else None
            decomp[cp] = (tag, [int(x, 16) for x in parts[1 if tag else 0:]])
    for cp in range(NCP):
        if unicodedata.combining(chr(cp)) != ccc[cp]:
            die("the combining class of U+%04X differs from Python's" % cp)

    fce = set()
    for a, b, f in property_file(ucd + "/DerivedNormalizationProps.txt"):
        if f[0] == "Full_Composition_Exclusion":
            fce.update(range(a, b + 1))

    def full(cp, compat):
        d = decomp.get(cp)
        if d is None or (d[0] is not None and not compat):
            return [cp]
        return [y for x in d[1] for y in full(x, compat)]

    nfd, nfkd = {}, {}
    for cp in range(NCP):
        if 0xD800 <= cp <= 0xDFFF or SBASE <= cp < SBASE + SCOUNT:
            continue
        d = canonical_order(full(cp, False), ccc)
        k = canonical_order(full(cp, True), ccc)
        if unicodedata.normalize("NFD", chr(cp)) != "".join(map(chr, d)):
            die("the canonical decomposition of U+%04X differs from Python's NFD" % cp)
        if unicodedata.normalize("NFKD", chr(cp)) != "".join(map(chr, k)):
            die("the compatibility decomposition of U+%04X differs from Python's NFKD" % cp)
        if d != [cp]:
            nfd[cp] = d
        if k != d:
            nfkd[cp] = k
    pairs = {}
    for cp, (tag, ds) in decomp.items():
        if tag is None and len(ds) == 2 and cp not in fce:
            pairs[(ds[0], ds[1])] = cp
    # every code point's NFC and NFKC, as unicode.ml computes them from these tables, against Python's
    def compose(cps):
        out, starter, last = [], -1, 0
        for c in cps:
            cc = ccc[c]
            if starter >= 0 and (len(out) - 1 == starter or (last != 0 and last < cc)):
                s = out[starter]
                if 0x1100 <= s < 0x1113 and 0x1161 <= c < 0x1176:
                    out[starter] = SBASE + ((s - 0x1100) * 21 + c - 0x1161) * 28
                    continue
                if SBASE <= s < SBASE + SCOUNT and (s - SBASE) % 28 == 0 and 0x11A7 < c < 0x11C3:
                    out[starter] = s + c - 0x11A7
                    continue
                if (s, c) in pairs:
                    out[starter] = pairs[(s, c)]
                    continue
            if cc == 0:
                starter = len(out)
            last = cc
            out.append(c)
        return out
    for cp in range(NCP):
        if 0xD800 <= cp <= 0xDFFF:
            continue
        ch = chr(cp)
        for form, table in (("NFC", nfd), ("NFKC", nfkd)):
            d = table.get(cp) or nfd.get(cp) or [cp]
            if SBASE <= cp < SBASE + SCOUNT:
                d = [ord(x) for x in unicodedata.normalize("NFD", ch)]
            if unicodedata.normalize(form, ch) != "".join(map(chr, compose(d))):
                die("the %s of U+%04X differs from Python's" % (form, cp))

    # ---- PropList.txt: Unified_Ideograph ----
    ideographs = []
    for a, b, f in property_file(ucd + "/PropList.txt"):
        if f[0] == "Unified_Ideograph":
            if ideographs and ideographs[-1][1] + 1 == a:
                ideographs[-1] = (ideographs[-1][0], b)
            else:
                ideographs.append((a, b))

    # ---- allkeys_CLDR.txt ----
    lines = read_lines(cldr + "/allkeys_CLDR.txt")
    if "UCA Version: " + VERSION not in "\n".join(lines[:10]):
        die("allkeys_CLDR.txt does not say UCA Version: %s" % VERSION)
    entries = []
    element = re.compile(r"\[([.*])([0-9A-F]{4})\.([0-9A-F]{4})\.([0-9A-F]{4})\]")
    for line in lines:
        line = line.split("#", 1)[0].strip()
        if not line or line.startswith("@"):
            continue
        k, v = line.split(";")
        cps = [int(x, 16) for x in k.split()]
        ces = []
        for m in element.findall(v):
            var, p, s, t = m[0] == "*", int(m[1], 16), int(m[2], 16), int(m[3], 16)
            if s >= 512 or t >= 32:
                die("a weight too large for 9 and 5 bits: %s" % line)
            ces.append((int(var) << 30) | (p << 14) | (s << 5) | t)
        if not ces:
            die("no collation element: %s" % line)
        entries.append((cps, ces))
    # siniform scripts (UCA 16.0.0, section 10.1.3): their assigned code points, the base and the first of each
    siniform = []
    for lo, hi, base, origin in ((0x17000, 0x18AFF, 0xFB00, 0x17000), (0x18D00, 0x18D7F, 0xFB00, 0x17000),
                                 (0x1B170, 0x1B2FF, 0xFB01, 0x1B170), (0x18B00, 0x18CFF, 0xFB02, 0x18B00)):
        c = lo
        while c <= hi:
            if assigned[c]:
                d = c
                while d + 1 <= hi and assigned[d + 1]:
                    d += 1
                siniform.append((c, d, base, origin))
                c = d
            c += 1

    # the keys: runs of single code points of one element each whose primaries grow by one step, then the other
    # single code points and the contractions
    def short(ce):
        return -(ce >> 14) if ce & ~(0xFFFF << 14) == (32 << 5) | 2 and ce >> 14 else ce

    singles = sorted((c[0], e) for c, e in entries if len(c) == 1)
    keys, runs = [], []
    i = 0
    while i < len(singles):
        cp, ces = singles[i]
        j, step = i, 0
        if len(ces) == 1:
            while j + 1 < len(singles):
                n_cp, n_ces = singles[j + 1]
                if n_cp != cp + (j + 1 - i) or len(n_ces) != 1:
                    break
                d = (n_ces[0] >> 14) - (singles[j][1][0] >> 14)
                if (n_ces[0] & ~(0xFFFF << 14)) != (ces[0] & ~(0xFFFF << 14)) or d < 0 or (j > i and d != step):
                    break
                step = d
                j += 1
        if j > i:
            runs += [cp, singles[j][0], short(ces[0]), step]
        else:
            keys += [1, cp, len(ces)] + [short(e) for e in ces]
        i = j + 1
    for cps, ces in entries:
        if len(cps) > 1:
            keys += [len(cps)] + cps + [len(ces)] + [short(e) for e in ces]

    def flat(table):
        return [x for c, d in sorted(table.items()) for x in [c, len(d)] + d]

    tables = [
        [x for c in range(NCP) if ccc[c] for x in (c, ccc[c])],
        flat(nfd), flat(nfkd),
        [x for (a, b), c in sorted(pairs.items()) for x in (a, b, c)],
        [x for r in ideographs for x in r],
        [x for r in siniform for x in r],
        keys, runs,
    ]
    text = json.dumps(tables, separators=(",", ":"))
    with open(target, encoding="utf-8") as f:
        source = f.read()
    at = source.index(MARK)
    lines, line = [], ""
    for part in text.split(","):
        if len(line) + len(part) > 116:
            lines.append(line)
            line = ""
        line += part + ","
    lines.append(line[:-1])
    source = source[:at] + MARK + "\n" + DATA_NOTE + "data = \"" + "\n".join(lines) + "\"\n"
    with open(target, "w", encoding="utf-8") as f:
        f.write(source)
    sys.stderr.write("unicode-tables.py: %d bytes; %d canonical and %d compatibility decompositions, %d pairs, %d keys,"
                     " %d of them in %d runs\n" % (len(text), len(nfd), len(nfkd), len(pairs), len(entries),
                                                  sum(r - f + 1 for f, r in zip(runs[0::4], runs[1::4])), len(runs) // 4))

main()
