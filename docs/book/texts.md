# Texts

In this chapter you take texts apart, search them, and build new ones: the daily work of a script that reads files and writes
reports.

A text is a value like a number, [immutable](glossary.md#immutability): no function changes it, each one gives a new
text. In every function of this chapter, the
text you work on comes last. The part that says what to do comes first.

## Length and case

[value.Len] counts the characters of a text, accents included. [text.Upper] and [text.Lower] change the case, and [text.Trim] takes away the spaces
and line ends at both ends:

```cesia
use std/text
use std/value
value.Len("café") -->
text.Upper("hello") -->
text.Lower("SHOUT") -->
text.Trim("   padded   ") -->
```

Upper and Lower change A to Z only, as the texts of protocols want: header names, hosts, tokens. To search and compare
what people write, `text.Fold` folds the case of every script, Unicode's own way: `text.Fold("ÉLODIE")` and
`text.Fold("Élodie")` both give `"élodie"`, and `text.Fold("ΣΊΣΥΦΟΣ")` gives `"σίσυφοσ"`. Its entry in the reference
says why Lower stays ASCII: two different texts may fold to one.

## Cutting

[text.Split] cuts a text at each separator, and gives a list of the pieces. Two separators in a row leave an empty piece between
them:

```cesia
text.Split(",", "red,green,blue") -->
text.Split(",", "a,,b") -->
```

### Lines

[text.Lines] gives the lines of a text, without their line ends. A last line end opens no empty line, and a Windows line end counts
as one:

```cesia
text.Lines("first\nsecond\n") -->
text.Lines("one\r\ntwo") -->
```

### Characters

[text.Slice] takes the characters from one position to another, both included, from 1. [text.Chars] gives each character as a text:

```cesia
text.Slice(1, 4, "Cesia is small") -->
text.Chars("abc") -->
```

## Joining

[text.Join] puts a separator between the texts of a list. [text.Repeat] writes a text several times. And [text.Str] joins any values, which is
handy for numbers:

```cesia
text.Join(", ", ["red", "green", "blue"]) -->
text.Repeat(3, "ab") -->
text.Str("page ", 3, " of ", 10) -->
```

### With $

Most of the time, a text with `$` reads best:

```cesia
done = 3
total = 10
"page $done of $total" -->
```

### Padding

[text.PadLeft] and [text.PadRight] fill a text up to a width, for columns that line up:

```cesia
text.PadLeft(5, "0", "42") -->
text.PadRight(8, ".", "name") -->
```

## Searching

[text.Contains], [text.StartsWith] and [text.EndsWith] answer yes or no. [text.Find] gives the position of a part, from 1, or `missing` when it
isn't there:

```cesia
text.Contains("ell", "hello") -->
text.StartsWith("http", "https://example.com") -->
text.EndsWith(".csv", "data.csv") -->
text.Find("lo", "hello") -->
text.Find("z", "hello") -->
```

[text.Count] tells how many times a part occurs, without overlaps: once one is found, the search goes on after it, so
`"aa"` occurs twice in `"aaaa"`, not three times. It is the number of pieces [text.Split] would give, less one, without
making them:

```cesia
text.Count("\n", "one\ntwo\nthree\n") -->
text.Count("aa", "aaaa") -->
```

A part of one byte, as a line end, is counted eight bytes at a time, a trick called *SWAR*, SIMD within a register: the
eight bytes are read as one 64-bit word, and a few operations on the word find all the bytes equal to the part at once.

### Replacing

[text.Replace] changes every occurrence of a part:

```cesia
text.Replace("cat", "dog", "cat and cat") -->
```

For patterns, such as "every number in this text", [std/regex] has regular expressions, the section
[Regular expressions](#regular-expressions) below.

## Numbers and texts

[text.Number] reads a number from a text: an integer or a float. It gives `missing` for a text that isn't a number, so the program
decides what to do instead of stopping:

```cesia
text.Number("42") -->
text.Number("3.5") -->
text.Number("12 apples") -->
```

### The text of a value

[value.Text] goes the other way: the text of any value, as [io.Print] shows it. `"$x"` is `value.Text(x)`.

```cesia
value.Text(42) -->
value.Text([1, 2]) -->
```

For a preview, a second argument, `most`, stops the text at that many characters (code points, as [value.Len] counts
them): the whole text when it has at most `most` characters, else its first `most - 1` characters and an ellipsis, `…`,
so `most` characters in all.

```cesia
value.Text([1, 2, 3], 9) -->
value.Text([1, 2, 3], 5) -->
value.Text("héllo", 3) -->
```

Written plainly, with [value.Len] and [text.Slice], the rule is this; `value.Text(x, most)` gives the same text:

```cesia
t = "$([1, 2, 3])"
most = 5
if value.Len(t) <= most t else "$(text.Slice(1, most - 1, t))…" end -->
```

But the plain form makes the whole text first, and `value.Text(x, most)` makes only its start: the work stops once the
text is full, so a preview of a list of a million numbers, of a long text read from the network or of a deeply nested
value takes what its first `most` characters take, not what the whole value would. `value.Text(xs, 80)` of a list of
10^6 floats takes 12 µs, where `"$xs"` takes 0.94 s. A text that isn't valid UTF-8 (see [Valid UTF-8](#valid-utf-8)) can
hold bytes that count no character; its text stops at 4 × `most` bytes as well, which a UTF-8 text never reaches before
`most` characters.

### Decimals

[text.Decimals] writes a number with so many digits after the point, rounded to the nearest, for a price or a measure. A
half goes away from zero, as [math.Round] does:

```cesia
text.Decimals(2, 3.14159) -->
text.Decimals(2, 42) -->
text.Decimals(0, 2.5) -->
"$(text.Decimals(1, 1155.25)) hours" -->
```

## A small report

Put together, these functions turn raw lines into something readable. Here, each line of a text holds a name and a score:

```cesia
use std/io
raw = "ana,12\nbo,7\ncyril,15\n"
for line in text.Lines(raw)
  parts = text.Split(",", line)
  io.Print(text.PadRight(8, " ", parts[1]), text.PadLeft(3, " ", parts[2]))
end
```

`for` runs its body once for each line; the chapter [Choices and loops](choices.md) shows it in full. `parts[1]` is the first
piece: lists start at 1.

## Regular expressions

A *regular expression*, a regex, is a small text that describes a set of texts: `\d+` is "one digit or more", so it
matches `42` in `"aisle 42"`. [std/regex] searches with them. [regex.Test] asks whether a pattern matches somewhere,
[regex.Find] gives the first match, with its `Text`, its `Start` and `Stop` in characters from 1, and the `Groups`, the
parts that the parentheses of the pattern caught; [regex.FindAll] gives every match, left to right, without overlap:

```cesia
use std/regex
regex.Find("(\\d+)-(\\d+)", "call 555-1234 now") -->
value.Len(regex.FindAll("\\w+", "one two, three")) --> 3
regex.Test("^b", "abc") -->
```

A pattern is a Cesia text, so its `\` is written `\\`: the pattern `\d+` is the text `"\\d+"`. [regex.Replace] changes
every match, `$1` to `$9` standing for the groups and `$$` for a dollar, and [regex.Split] cuts at each match:

```cesia
regex.Replace("(\\w+)@(\\w+)", "$2 at $1", "ana@home") -->
regex.Split("\\s*;\\s*", "a ; b;c") -->
```

### What a pattern can say

| Pattern | Matches |
|---|---|
| `a`, `é` | that character; `\.`, `\(`, `\\`... the character after the `\`, for those that mean something |
| `.` | any character but a line end; any at all with `(?s)` |
| `[abc]`, `[a-z]`, `[^0-9]` | one character of the set, of a range, or out of the set |
| `\d`, `\w`, `\s` | a digit `0-9`; a letter, digit or `_` of ASCII; a space, tab or line end. `\D`, `\W`, `\S` are the others |
| `\n`, `\t`, `\r` | a line end, a tab, a carriage return |
| `^`, `$` | the start and the end of the text; of each line with `(?m)` |
| `\b`, `\B` | a boundary between a word character and another, or no boundary |
| `x*`, `x+`, `x?` | `x` 0 times or more, once or more, 0 or 1 time, as many as possible |
| `x{3}`, `x{2,}`, `x{2,5}` | `x` 3 times, 2 or more, 2 to 5 times |
| `x*?`, `x+?`, `x??`, `x{2,5}?` | the same, as few as possible: they are *lazy* |
| `x\|y` | `x` or `y` |
| `(x)` | `x`, caught as a group; `(?:x)` groups without catching |
| `(?i)`, `(?m)`, `(?s)` | from anywhere in the pattern, for the whole of it: case ignored for A to Z, `^` and `$` at each line, `.` takes line ends |

```cesia
regex.Find("a{2,3}", "aaaa").Text -->
regex.Find("a+?", "aaa").Text -->
regex.Test("(?i)hello", "Say HELLO") -->
regex.Test("(?m)^b", "a\nb") -->
```

A pattern that is wrong, as `"(a"`, is a bug, and its message says what is wrong: `Bad pattern: a parenthesis isn't
closed.` A count is at most 1,000, groups at most 1,000, and a pattern at most 100 levels deep. A pattern that a person
types, as an editor's search reads it while it grows, is asked first with [regex.Error], which gives that message, or
`missing` for a right pattern, without stopping the program; a right one is then compiled for the calls after it:

```cesia
regex.Error("(a") -->
regex.Error("(a)") -->
```

### From a place, by bytes

An editor keeps its text by bytes and searches it from the cursor, forward or back. [regex.ByteFind] gives the first match
that starts at a byte or after it, [regex.ByteFindBefore] the one that starts last before a byte, as Vim's `?` and Emacs's
`re-search-backward` find it, both with `Start` and `Stop` in bytes from 1: the text is searched where it is, with no copy
and no count of characters. [regex.Expand] makes the text that replaces one match, as [regex.Replace] would, for a replace
that asks at each place:

```cesia
s = "x=1, y=22, z=333"
regex.ByteFind("([a-z])=(\\d+)", 5, s) -->
regex.ByteFindBefore("([a-z])=(\\d+)", 6, s).Text -->
regex.Expand("$1 is $2", regex.ByteFind("([a-z])=(\\d+)", 5, s)) -->
```

### Why no pattern can hang a program

Many regex engines try the ways a pattern can match one after the other, *backtracking*, and a pattern such as `(a+)+$`
on a long line of `a`s then takes a time that doubles with each letter: a server that runs a pattern on what a user sends
can be stalled by one request. [std/regex] is a *Pike machine*: it runs every way the pattern can go at once, step by step
along the text, as Ken Thompson's method of 1968 does, and keeps each state once. Its time is at most the size of the
pattern times the length of the text, *linear* in the text, whatever the pattern. The price: no *backreference*, `\1`
inside a pattern for "the same text as group 1 again", which no linear engine can have, and no *lookahead* or
*lookbehind*, `(?=...)` and `(?<=...)`. Each byte searched counts steps, so `--limit steps` bounds a search too.

## Bytes

Underneath, a text is a sequence of bytes in [UTF-8](glossary.md#utf-8), where `é` takes two. Most programs never see them: [value.Len], [text.Slice] and
[text.Find] count characters. For a file format or a network protocol, [text.ByteLength], [text.ByteSlice] and [text.Bytes] work byte by byte:

```cesia
value.Len("é") -->
text.ByteLength("é") -->
text.Bytes("é") -->
```

![The text café as characters and as bytes: four characters counted from 1, c a f é, where é takes two of the five bytes of UTF-8, 195 and 169; value.Len gives 4, text.Slice(2, 3) gives af, text.ByteLength gives 5.](images/texts-positions.svg)

[text.Byte] gives one byte, by its position from 1, [text.ByteFind] the byte position of a part, from a byte on, and
[text.FromBytes] the text of a list of bytes. [text.Code] gives the code point of a character, its number in Unicode, and
[text.Char] the character of a code point:

```cesia
text.Byte(1, "é") -->
text.ByteFind("b", 1, "abc") -->
text.FromBytes([195, 169]) -->
text.Code("é") -->
text.Char(233) -->
```

A program reads a text in bytes when a format counts them, as HTTP's `content-length` does: a byte position is found at
once, where a character position must walk the text from its start, as UTF-8 gives each character one to four bytes.

### Searching bytes, with case or without

`fold = true` makes [text.ByteFind] match the ASCII letters in either case, in the part and in the text, as the search
of an editor that ignores case; other bytes, as the two of `é`, match only themselves:

```cesia
text.ByteFind("world", 1, "Hello World", fold = true) -->
text.ByteFind("é", 1, "É and é", fold = true) -->
```

The search first looks for the *rarest* byte of the part, by a table of how common each byte is in English text and in
code (`z` before `e`, a capital or a digit before any small letter), eight bytes at a time as [text.Count] does
([SWAR](glossary.md#swar)), and compares the part whole at each place where that byte is. With `fold`, when that byte is
a letter, the eight bytes are first or'ed with 32, `0x20`: a capital and its small letter differ by that one bit only,
so both become the small one, and no other byte becomes it. A part of 32 bytes or more is searched by the *two-way*
method of Crochemore and Perrin: the part is cut in two at a place found
once from its own bytes, each window of the text is compared with the right piece from left to right, then with the left
piece from right to left, and a mismatch moves the window on by as much as the part's repeats allow. Its time is linear
in the text whatever the part, and it keeps no table: a part of 10 MB costs no memory of its size, under
`--limit memory` or not, and a part that can't fit in what is left of the text costs no work at all. Where nothing of the
last window is known to match, it first skips to the next place of the part's rarest byte.

A search counts against `--limit steps` the bytes it read, from where it started to the end of what it found: finding
the next line end of a large text, line after line, costs each line once, not the whole text each time.

### Finding any of some bytes

[text.ByteFindAny] gives the byte position of the first byte, from a byte on, that is one of the bytes of a text, or
missing; with `not = true`, the first that is none of them. A lexer skips a word, a run of spaces or the inside of a text
with it:

```cesia
text.ByteFindAny("*)\"\\$", 1, "ab*c") -->
text.ByteFindAny("abc", 1, "aabxd", not = true) -->
text.ByteFindAny(" \t", 1, "let x") -->
```

Written plainly, it is a loop over the bytes, with [text.Byte] and `in`: for any `from` of 1 or more,
`text.ByteFindAny(bytes, from, s, not = out)` gives what `byteFindAny(bytes, from, s, out)` gives:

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

But the loop pays a call for each byte, about 45 ns, where [text.ByteFindAny] reads the text eight bytes at a time
through a table of the 256 bytes, made once for each of the last eight sets it was given: a word of a megabyte is
skipped in 0.86 ms, where a loop of [text.Byte] that stops at a space takes 45 ms, and a call on a word of 5 bytes takes
69 ns. It counts against `--limit steps` the bytes of its set and those it read, as [text.ByteFind] does.

### Valid UTF-8

A text written in a program is always valid UTF-8, but one read from a file or the network holds whatever bytes it was
sent, and [text.FromBytes] makes any. [text.IsUtf8] tells whether a text is valid UTF-8 as
[RFC 3629](references.md#texts-and-formats) defines it. A character takes one to four bytes; the first says how many follow,
and each that follows starts with the bits `10`. A text is invalid if it holds a byte that can't begin or continue a
character, a character cut short, a character written with more bytes than it needs (an *overlong form*, such as `0xC0
0x80` for the character 0, which programs that check texts byte by byte can be tricked by), one of the *surrogates*
U+D800 to U+DFFF, which UTF-16 keeps for itself, or a number past U+10FFFF, the last of Unicode:

```cesia
text.IsUtf8("héllo") -->
text.IsUtf8(text.FromBytes([0xC3, 0xA9])) -->
text.IsUtf8(text.FromBytes([0xC0, 0x80])) -->
text.IsUtf8(text.FromBytes([0xED, 0xA0, 0x80])) -->
text.IsUtf8(text.FromBytes([0xE9, 0x74, 0xE9])) -->
```

The last is `été` in Latin-1, an older encoding of one byte a character, as old files hold. The check reads eight bytes of
ASCII at a time, by one test of their high bits, and decodes a character only where a byte isn't ASCII.

## Unicode: one form, and the order of a language

The same text can be written with different bytes. `é` is one character, U+00E9, or two, `e` and the combining acute
accent U+0301 after it: they look the same, but `==`, a key of a map, a search or a unique index of a database say they
differ. A Mac writes file names in the second form, a keyboard in the first. [text.Normalize] puts a text in one of
the four *normalization forms* of Unicode, [UAX #15](references.md#texts-and-formats): `"NFC"` composes, as keyboards and
most of the web write; `"NFD"` decomposes, each accent after its letter, in an order that Unicode fixes:

```cesia
decomposed = text.FromBytes([101, 204, 129])
decomposed == "é" -->
text.Normalize("NFC", decomposed) == "é" -->
text.Bytes(text.Normalize("NFD", "é")) -->
text.IsNormalized("NFC", "été") -->
```

`"NFKC"` and `"NFKD"` also replace the characters that Unicode keeps for *compatibility* with older encodings by what
they stand for: the ligature `ﬁ` by `fi`, `²` by `2`, a full-width `Ａ` by `A`. That suits a search or a user name, where
`ﬁle` should find `file`, but it loses formatting, so keep NFC for what people read:

```cesia
text.Normalize("NFKC", "ﬁle n°２") -->
text.Normalize("NFC", "ﬁle n°２") -->
```

Put texts in NFC when they come in, from a form, a file or the network, and the rest of the program compares bytes.

### Sorting as people do

[list.Sort] orders texts by their bytes, which puts every capital before every small letter and every accented letter
after `z`: `Zoé` before `apple`, `Émile` after `Zoé`. [text.SortKey] gives each text a *sort key*, a text of ASCII whose
bytes sort the texts as a dictionary does, by the *Unicode Collation Algorithm*,
[UTS #10](references.md#texts-and-formats), on the root order of [CLDR](references.md#texts-and-formats): the letters
first, then the accents, then the case. [list.SortBy] sorts by it:

```cesia
use std/list
names = ["Zoé", "apple", "Émile", "zoe", "émile", "Eve", "Œdipe"]
list.Sort(names) -->
list.SortBy(x -> text.SortKey(x), names) -->
```

The key is a text, so it can be kept: in a column of a table that a query sorts by, or as the key of a sorted map.
[text.Collate] compares two texts the same way and gives `-1`, `0` or `1`. *strength* says how many levels count: `1`,
the letters alone, so `e`, `é` and `E` are equal; `2`, the accents too; `3`, the default, the case too:

```cesia
text.Collate("Émile", "emile", strength = 1) -->
text.Collate("Émile", "emile", strength = 2) -->
text.Collate("apple", "Apple") -->
```

*shifted* makes spaces and punctuation count for nothing at those levels, as a dictionary files `de-luge` with
`deluge`; with `strength = 4`, they count after the case, to break the ties:

```cesia
text.Collate("de-luge", "deluge") -->
text.Collate("de-luge", "deluge", shifted = true) -->
text.Collate("de luge", "deluge", shifted = true, strength = 4) -->
```

### French

For French, CLDR's order is the root one: `locale = "fr"` sorts as the default does, `Émile` with the `E`, `Œdipe`
with the `O`. Canadian French, `locale = "fr-CA"`, reads the accents from the end of the word, as French dictionaries
long did: `cote`, `côte`, `coté`, `côté`, where the root order puts `coté` before `côte`, since the first accent it
meets is on the last letter:

```cesia
words = ["côté", "coté", "côte", "cote"]
list.SortBy(x -> text.SortKey(x, locale = "fr"), words) -->
list.SortBy(x -> text.SortKey(x, locale = "fr-CA"), words) -->
```

`"root"`, `"en"` and `"fr"` give the root order, `"fr-CA"` the Canadian one; another locale is an error, since its
order, Swedish with `å` after `z` or German's phone book, isn't known here.

### How it works

Both are in Cesia, in [std/unicode], on the Unicode Character Database 16.0 and CLDR 46's `allkeys_CLDR.txt`, which
`tools/unicode-tables.py` writes at the end of the file and checks against Python's `unicodedata` for every code point;
the tables are read once, at the first call that needs them. Normalization decomposes each character fully (a Hangul
syllable by Unicode's formula), sorts the accents after a letter by their *combining class*, and for NFC and NFKC
composes each accent with the letter before it when no other accent of its class stands between them. Collation puts the
text in NFD, then finds at each place the longest sequence of characters that the table has (some languages sort two
letters as one), adds the accents after it that make a longer one, and gives each character it lacks, a Chinese one for
instance, the *implicit weights* of UTS #10, in the order of its code point. Each character becomes a few *collation
elements* of three weights, one per level; the key writes all the first weights, then `!` and all the second ones, then
`!` and the third ones, each weight in a fixed number of digits from `-`, `0`-`9`, `A`-`Z`, `a`-`z` and `~`, whose bytes
are in that order, and `!` is before all of them. So a key that ends first sorts first, and two keys compare byte by
byte as their texts do. Both pass the conformance tests of Unicode, `NormalizationTest.txt` and CLDR's
`CollationTest_CLDR_NON_IGNORABLE` and `_SHIFTED`, of which `tests/unicode` keeps a sample.

## Further reading

- F. Yergeau, *UTF-8, a transformation format of ISO 10646*, RFC 3629, 2003: what valid UTF-8 is. Randall J. Fisher and
  Henry G. Dietz, *Compiling for SIMD Within a Register*, 1999, and Henry S. Warren, *Hacker's Delight*, 2013, section
  6–1: the work on eight bytes at once of [text.Count], [text.IsUtf8] and [text.ByteFind]. Maxime Crochemore and
  Dominique Perrin, *Two-way string-matching*, 1991: the search of a long part.
- Mark Davis and Ken Whistler, *Unicode Normalization Forms*, UAX #15, and *Unicode Collation Algorithm*, UTS #10,
  version 16.0, 2024; *Unicode Locale Data Markup Language, Part 5: Collation*, UTS #35, and CLDR 46: the forms, the
  algorithm and the root order of [text.Normalize] and [text.SortKey].
- Ken Thompson, *Regular expression search algorithm*, 1968, and Russ Cox, *Regular Expression Matching Can Be Simple
  And Fast*, 2007, and *the Virtual Machine Approach*, 2009: the method of [std/regex]. See [References](references.md#texts-and-formats).

## Next

You can cut and build texts. The next chapter, [Lists and arrays](lists.md), works with many values at once.
