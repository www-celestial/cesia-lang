# Files

In this chapter your program works with the machine: it reads and writes files, makes and lists folders, takes apart their
paths, takes arguments and flags from its command line, runs other programs, and reads the clock. Most of it is in [std/sys]. Each of these is a [side effect](glossary.md#side-effect), a change outside the
program, so each function says the permission it needs. The examples run with `--allow read,write`, in a folder that holds
`todo.txt`:

```text
buy bread
call Bo
water the plants
```

## Reading a file

[sys.Read] gives the text of a file in an `Ok`, or an `Err` if it can't: the file isn't there, or it is a folder.

```cesia allow=read
use std/sys
sys.Read("todo.txt") -->
sys.Read("nothing.txt") -->
```

### Inside a function

A script at the top of its file can't use `?`, which leaves a function. Inside a function, `?` passes the error on, as the
chapter [Errors](errors.md) showed:

```cesia allow=read
use std/result
use std/text
defn tasks(file)
  body = sys.Read(file)?
  result.Ok(text.Lines(body))
end
tasks("todo.txt") -->
```

For a file that comes with your program, where an `Err` would be a bug, [result.Unwrap] is enough:

```cesia allow=read
use std/value
value.Len(text.Lines(sys.Read("todo.txt")!)) -->
```

## Writing

[sys.Write] replaces the content of a file, and makes the file if it isn't there. [sys.Append] adds at its end. Both give
`Ok(missing)` when all went well, since there is nothing more to say:

```cesia allow=read,write
sys.Write("done.txt", "buy bread\n") -->
sys.Append("done.txt", "call Bo\n") -->
text.Lines(sys.Read("done.txt")!) -->
```

A text of several lines is written as it is: end each line with `\n`, or join them with [text.Join].

### Replacing a file safely

[sys.Write] empties the file, then writes the text. If the program or the machine stops in between, the file is left cut
short. To replace a file that must never be seen half written, as a configuration or a saved state, write the new text
to another file, then [sys.Rename] it over the old one: on Linux and macOS a rename within one file system is *atomic*,
done all at once, so a reader finds either the old file or the new one, never a mix.

```cesia allow=read,write
sys.Write("todo.txt.new", "buy bread\ncall Bo\nwater the plants\n") -->
sys.Rename("todo.txt.new", "todo.txt") -->
```

### Surviving a power cut

A rename is atomic for the programs that run, but not yet on the disk: the system keeps what a program writes in memory,
in its [page cache](glossary.md#page-cache), and writes it out later, Linux within about 30 seconds by default. A power
cut in that time can lose it, even after [sys.Write] and [sys.Rename] said `Ok`: the file can be found empty or cut
short. With `sync = true`, [sys.Write] gives its `Ok` only once the text is on the disk. It calls
[fsync](glossary.md#fsync), the system call that returns once the disk holds a file's data, on the file, then on the
folder, which holds the file's name (on Windows, the file's is enough). A save that must survive a power cut writes the
new file so, then renames it:

```cesia allow=read,write
sys.Write("todo.txt.new", "buy bread\ncall Bo\nwater the plants\n", sync = true) -->
sys.Rename("todo.txt.new", "todo.txt") -->
```

After a power cut, the whole new text is in `todo.txt`, or still in `todo.txt.new` beside the old `todo.txt` when the
rename didn't reach the disk: never a part of it, on the *journaling* filesystems of today (ext4, XFS, btrfs, APFS,
NTFS), which write each change of a folder to a journal first, so that it is done whole or not at all. The price is the
time the disk takes: on the machine of [Speed](speed.md#texts-and-files), 2.6 ms for a file of one line against 0.04 ms
without, and 44 ms for 16 MB against 3.5, as Python, Node and Go take with their own fsync, since all wait for the same
disk. A crash of the program alone, without `sync`, loses nothing: what it wrote is in the
system's memory, which goes on to the disk; only the system or the power going down can lose it.

### Keeping its rights

The file renamed over the old one is a new file: it has the mode of a new file, 0644 less the umask, and the group of
the person, not those of the file it replaces. [sys.Write] gives it those of the old one with `mode` and `group`, which
[sys.Stat] tells as `Mode` and `Group`. It sets them on the file as soon as it is open, before the text is in, so the
text is never in a file with other rights, and the rename puts at the old name a file with the old rights: this is how
an editor saves. Only a group the person is in can be given, as with `chgrp`; another gives an `Err`, and a file that
was there keeps its text. With `new = true`, [sys.Write] makes only a new file: a file or a link already at the path is
an `Err`, and stays as it was, so no one can put a link at the name of the new file first for the save to write
through.

```cesia allow=read,write
old = sys.Stat("todo.txt")!
sys.Write("todo.txt.new", "buy bread\ncall Bo\nwater the plants\n", sync = true, mode = old.Mode, group = old.Group, new = true) -->
sys.Rename("todo.txt.new", "todo.txt") -->
sys.Stat("todo.txt")!.Mode == old.Mode -->
```

## Folders

[sys.Mkdir] makes a folder and the folders above it. [sys.List] gives the names in a folder, sorted. [sys.Rename] moves a file
or a folder, and [sys.Remove] deletes a file or an empty folder:

```cesia allow=read,write
sys.Mkdir("archive/2026") -->
sys.Rename("done.txt", "archive/2026/done.txt") -->
sys.List(".") -->
sys.List("archive/2026") -->
sys.Remove("archive/2026/done.txt") -->
```

[sys.RemoveTree] deletes a folder and all it holds, as `rm -r` does. It never follows a symbolic link: one inside is
deleted itself, never what it points to, and a path that is a link deletes the link alone. It walks by the folders it
holds open, never by paths made again, so that another program that swaps a folder for a link while it runs can't lead it
out of the folder: on Linux and macOS, nothing out of it is touched. The first file it can't remove stops it, with an
`Err` that names that file:

```cesia allow=read,write
sys.Mkdir("old/2025") -->
sys.Write("old/2025/notes.txt", "done") -->
sys.RemoveTree("old") -->
sys.Exists("old") -->
```

[sys.CopyTree] copies a folder and all it holds, as `cp -rp` does: each file with its mode and its times, each symbolic
link made again, never followed. A folder that is there takes in what it copies, each of its files replaced whole, under
a name of its own until its copy is complete; in a folder that it makes, which no one else can enter while it fills,
each file is made at its own name at once. It walks both folders by the folders it holds open, as [sys.RemoveTree]
does, so a folder swapped for a link while it runs, in either, leads no read and no write out of them. [sys.Copy]
copies one file; with `new = true` it makes only a new one, and something already at the path, a link too, is an `Err`,
so that no one can put a link there for it to write through:

```cesia allow=read,write
sys.Mkdir("photos/2026") -->
sys.Write("photos/2026/beach.jpg", "jpg") -->
sys.CopyTree("photos", "backup") -->
sys.Read("backup/2026/beach.jpg") -->
sys.Copy("photos/2026/beach.jpg", "backup/2026/beach.jpg", new = true) then result.IsErr() -->
sys.RemoveTree("backup") -->
sys.RemoveTree("photos") -->
```

On Linux, both copy the bytes of a file inside the kernel, as `cp` does, with the system call `copy_file_range`: they
never pass through the program, and on btrfs or XFS the copy is a *clone*, which shares the blocks of the file on the
disk until one of the two changes, so a file of 100 MB copies in about 0.1 ms. What the kernel can't copy so, a file of
`/proc`, which says it is empty, or a copy to another file system, is read and written piece by piece, as on macOS and
Windows.

### Yours alone

A new folder can be entered and listed by everyone on the machine, and a new file read by everyone: only their owner can
change them (their *modes*, 0755 and 0644, say so). For what is no one else's business, such as keys, a session or a
browser's profile, `private = true` makes them their owner's alone, 0700 and 0600: no one else can list the folder,
enter it, or read the file. [sys.Mkdir] makes so every folder it creates, and the last one if it was there already
(a program that had opened it before can still list the names in it). [sys.Write] puts the text in a new file made so,
beside the old one, then gives it the old one's name: whoever had the old file open keeps the old text, and a symbolic
link at that name is replaced, what it pointed to left as it was. A folder or a file that belongs to someone else gives
an `Err` and stays as it was.

```cesia allow=read,write
sys.Mkdir("keys", private = true) -->
sys.Write("keys/token", "s3cret", private = true) -->
```

On Windows a file takes the rights of the folder that holds it, and the folder of each person is theirs alone:
`private` changes nothing there, so keep such files in it.

### Exists and Stat

[sys.Exists] asks whether a path is there, and [sys.Stat] tells more: the size in bytes, the time of the last change,
whether it is a folder, a file or a link, its mode, and whose it is: `Owner` and `Group`, the numbers of its user and of
its group (0 on Windows, where a file has no such numbers).

```cesia allow=read
sys.Exists("todo.txt") -->
info = sys.Stat("todo.txt")!
info.Size -->
info.IsDir -->
```

## Paths

[std/path] takes a path apart without touching the disk: [path.Base] is its last part, [path.Dir] the folder that holds it,
[path.Ext] the extension with its dot, [path.Stem] the last part without it. [path.Join] puts a name after a folder:

```cesia
use std/path
path.Base("photos/2026/beach.JPG") -->
path.Dir("photos/2026/beach.JPG") -->
path.Ext("photos/2026/beach.JPG") -->
path.Stem("photos/2026/beach.JPG") -->
path.Join("photos/2026", "beach.jpg") -->
```

A path is written with `/`, on Windows too, which takes it as well as `\`. [path.IsAbsolute] tells a path that starts
from the top, `/` or a drive as `C:`, from one relative to the current folder:

```cesia
path.IsAbsolute("/tmp/a.txt") -->
path.IsAbsolute("photos/a.jpg") -->
```

[path.Abs] gives the absolute path of a path: the current folder before it, its `.` and `..` taken away. It reads
nothing on the disk, so a symbolic link stays as it is written. As it tells where the program runs, it needs the read
permission on the path:

```cesia allow=read
path.IsAbsolute(path.Abs("todo.txt")) -->
path.Abs("archive/../todo.txt") == path.Abs("todo.txt") -->
```

### Every file under a folder

[sys.List] gives the names of one folder. [sys.Walk] goes down into the folders inside it, and gives the path of every file,
in order. A symbolic link is listed, never followed, so a link can't make it loop:

```cesia allow=read,write
use std/list
sys.Write("archive/2026/june.txt", "sold 3\n") -->
sys.Walk("archive") -->
list.Filter(p -> path.Ext(p) == ".txt", sys.Walk(".")!) -->
```

Together they rename a whole tree. This one gives every photo of a folder the extension `.jpg`, in lower case:

```cesia norun
use std/path
use std/sys
use std/text
use std/list
defn renamePhotos(folder)
  for p in list.Filter(p -> text.Lower(path.Ext(p)) == ".jpeg", sys.Walk(folder)?)
    sys.Rename(p, path.Join(path.Dir(p), "$(path.Stem(p)).jpg"))?
  end
  result.Ok(missing)
end
```

## Arguments

[sys.Args] holds the words written after the file on the command line, as texts:

```bash
cesia run --allow read count.ce todo.txt done.txt
```

```cesia norun
(* count.ce *)
use std/sys
use std/io
use std/result
use std/text
use std/value

for file in sys.Args
  n = value.Len(text.Lines(sys.Read(file)!))
  io.Print(file, n)
end
```

### Flags

The flags of a command line, `-v` or `--max 5`, are read by [flags.Parse]. It takes the defaults, which say what each flag
takes, and the words; it gives the flags and the other words. `false` makes a switch, a number or a text takes a value, and
a flag that the defaults don't name is an `Err` that says which flags there are:

```cesia
use std/flags
args = ["-i", "--max", "2", "bread", "todo.txt"]
a = flags.Parse({i: false, max: 0}, args)!
a.Flags -->
a.Words -->
flags.Parse({i: false, max: 0}, ["--min", "2"]) -->
```

A name of one letter is written with one dash, a longer one with two: `maxCount` is `--max-count`, which [flags.Name]
gives: `flags.Name("maxCount")` is `"--max-count"`. In a program, the words
are [sys.Args]: `flags.Parse({i: false, max: 0}, sys.Args)`.

## Standard input and the exit code

[sys.ReadInput] gives all that the program receives on its
[standard input](glossary.md#standard-input-and-output), so that it can sit in a pipe of the shell; `sys.ReadInput(10)` gives
the next 10 bytes only, for a program that answers each message as it comes. [sys.Exit] ends the
program at once with an [exit code](glossary.md#exit-code): 0 says that all went well, another number that something failed,
for the shell or the script that ran it.

```bash
cat sales.csv | cesia run lines.ce
```

```cesia norun
(* lines.ce: how many lines came in, and code 1 when none did *)
use std/sys
use std/io
use std/result
use std/text
use std/value

input = sys.ReadInput()!
n = value.Len(text.Lines(input))
io.Print(n, "lines")
if n == 0
  io.PrintError("lines: nothing came in")
  sys.Exit(1)
end
```

[io.PrintError] writes as [io.Print] does, on the
[standard error](glossary.md#standard-input-and-output): what went wrong reaches the screen even when the output goes to a
file or a pipe, as in `cesia run lines.ce < sales.csv > count.txt`.

![A terminal: lines.ce of the chapter Files counts the lines of sales.csv in a pipe and ends with the code 0; with nothing on its input it prints 0 lines, writes lines: nothing came in on the standard error, and ends with the code 1; with its output sent to count.txt, only the file gets the count.](images/files-streams.svg)

## The environment

[sys.Env] reads an environment variable, or gives `missing`. It needs `--allow env`, or `env=PORT` for that one:

```cesia norun
use std/text
use std/value
given = sys.Env("PORT")
port = if value.IsMissing(given) 8080 else text.Number(given) end
```

## Other programs

[sys.Run] runs a program to its end and gives its exit code, what it wrote, and its errors. It needs `--allow exec`, or
`exec=git` for one program. The arguments are a list: no shell reads them, so a name with a space or a `;` stays one
argument. This rules out *shell injection*: with a shell, as Python's `os.system`, a file named `x; touch owned` given as
an argument would run the `touch`, a second command that nobody wrote.

```cesia norun
use std/io
use std/result
r = sys.Run("git", args = ["log", "--oneline", "-3"])!
if r.Code == 0
  io.Print(r.Out)
else
  io.Print("git failed:", r.Err)
end
```

### Programs that keep running

`input` gives the program a text to read, `dir` the folder it runs in, and `timeout` stops it after a number of seconds,
with every program it started, as the commands of a shell. A program named by its path, as `./build.sh`, is the one of this
program's folder, the one that `exec=./build.sh` allows, even when `dir` names another folder. For a
program that keeps running, a server or a shell, [sys.Start] gives a process to write to and read from while it runs, with
[sys.WriteInput], [sys.ReadOutput] and [sys.WaitExit]; [sys.CloseInput] closes its input, as the end of a file, and
[sys.Stop] asks it to end, with the TERM signal. Its `dir` is the folder it runs in, as for [sys.Run].

The programs started this way follow their program when it gets a stop signal. TERM, which a service manager sends to
this program alone, goes on to each of them. INT and HUP come from a terminal, which sends them to every program it runs:
they reach the programs started by themselves, but a [sys.Run] with a `timeout`, which runs apart, gets them from Cesia.
A program that doesn't serve then ends at once, as it would without having started any; one that serves stops as the
chapter [HTTP](http.md#stopping) says. Under `cesia test`, they also end with the test that started them, as the chapter
[Tests](tests.md) says.

Under `--watch`, a program that must save its state before it ends takes the signals itself: [sys.TakeStops]`(true)` makes
TERM and INT no longer end it, and [sys.StopAsked] tells whether one came since its last call, for the program to end by
itself; [sys.TakeStops]`(false)` gives them back.

## The clock

[sys.Now] gives the time in seconds since 1970, in UTC, as a float with microseconds: the *wall clock* of the system,
which the system may set forward or back, as when it corrects itself over the network. The difference of two of them
times a piece of code, as long as the clock isn't set in between. [sys.Sleep] waits, and lets the other fibers run
meanwhile:

```cesia
start = sys.Now()
sys.Sleep(0.05)
sys.Now() - start >= 0.05 -->
```

### Dates

For dates, [std/date] has a [date.Date] struct, in UTC unless its `Offset` says otherwise, and the functions that go with it:

```cesia
use std/date
d = date.Date(2026, 11, 6, 14, 30)
date.Format(d) -->
date.Weekday(d) -->
date.AddDays(30, d) then date.FormatDate() -->
date.DaysBetween(d, date.Date(2026, 12, 25)) -->
date.Parse("2026-12-25") -->
```

### Here and now

[date.Local] gives the date of an instant on the clock of this machine, with the `Offset` of its time zone, in seconds ahead
of UTC; [date.Format] writes it, and [date.Parse] reads it back. [date.Utc] gives the same instant in UTC, and [date.ToUnix] of
both is the same:

```cesia
here = date.Local(sys.Now())
date.Format(here) -->
date.ToUnix(here) == date.ToUnix(date.Utc(here)) -->
date.Parse("2026-11-06T14:30:00+03:00") then result.MapOk(date.Utc) then result.MapOk(date.Format) -->
```

The time zone is the system's: `TZ=Asia/Tokyo cesia run app.ce` runs a program on the clock of Tokyo.

[date.FromUnix] gives the date in UTC of a number of seconds since 1970, [date.AddSeconds] moves a date by seconds on its
own clock, [date.DaysInMonth] and [date.IsLeap] answer for the calendar. The calendar is the *proleptic Gregorian* one,
today's rules carried back before 1582, with days counted by Howard Hinnant's algorithms:

```cesia
date.FromUnix(86400) then date.FormatDate() -->
date.AddSeconds(90, date.Date(2026, 1, 1)).Minute -->
date.DaysInMonth(2024, 2) -->
date.IsLeap(1900) -->
```

### Time zones

An offset says where a clock stood at one instant, not where it will stand: Paris is one hour ahead of UTC in winter
and two in summer, and the day it changes is the law's, which changes too. The IANA *time zone database* (tzdata) keeps
the history and the rules of every place, by names as `Europe/Paris` or `America/New_York`, and every system has a copy
of it in `/usr/share/zoneinfo`, which it updates. [date.Zone] reads one, and needs `--allow read=/usr/share/zoneinfo`;
[date.In] gives the date an instant shows on its clocks, [date.AtZone] the instant of a time on them,
[date.ZoneOffset] and [date.ZoneAbbreviation] the offset and the letters at an instant:

```cesia norun
paris = date.Zone("Europe/Paris")!
york = date.Zone("America/New_York")!
noon = date.Date(2026, 7, 1, 12)
date.In(paris, noon) then date.Format()   (* "2026-07-01T14:00:00+02:00" *)
date.In(york, noon) then date.Format()   (* "2026-07-01T08:00:00-04:00" *)
date.AtZone(paris, date.Date(2026, 12, 24, 20)) then date.Format()   (* "2026-12-24T20:00:00+01:00" *)
date.ZoneAbbreviation(date.ToUnix(noon), paris)   (* "CEST" *)
```

Twice a year a clock skips an hour or shows one twice. 02:30 doesn't exist in Paris on 29 March 2026: [date.AtZone]
moves it later by the hour skipped, to 03:30. 02:30 on 25 October comes twice, in summer time then in winter time: it
gives the first, as Java's `ZonedDateTime` and Python's `zoneinfo` do. [date.NextChange] gives the instant of the next
change, and [date.IsSummerTime] tells whether summer time is on:

```cesia norun
date.AtZone(paris, date.Date(2026, 3, 29, 2, 30)) then date.Format()   (* "2026-03-29T03:30:00+02:00" *)
date.AtZone(paris, date.Date(2026, 10, 25, 2, 30)) then date.Format()   (* "2026-10-25T02:30:00+02:00" *)
date.NextChange(date.ToUnix(noon), paris) then date.FromUnix() then date.Format()   (* "2026-10-25T01:00:00Z" *)
```

The examples of this section don't run when the book is built, since its pages may read only their own folder; the
same examples run in the reference of each function, under `cesia test`.

A file of the database (the format TZif, [RFC 9636](references.md#texts-and-formats)) lists the changes of a place
up to a few decades ahead, then ends with a rule in the form of the variable `TZ` of POSIX, `CET-1CEST,M3.5.0,M10.5.0/3`,
which [date.Zone] applies to every year after, as Go's `time` package does: the clocks of 2150 are those of the law of
today. [date.PosixZone] makes a zone of such a rule, [date.FixedZone] one of a fixed offset, [date.UtcZone] is UTC,
and [date.ZoneNames] lists the names the system knows. A name is letters, digits and `/ _ - +`, and never leaves the
folder, so a name that a user gave is safe to read.

## Compressing

[std/compress] compresses and decompresses bytes in the three formats of the web: gzip and deflate (zlib, RFC 1950 to
1952), brotli (RFC 7932) and zstd (RFC 8878), with the system's libraries, which a release brings with it.
[compress.Open] loads them, and needs `--allow ffi=z,ffi=brotlienc,ffi=brotlidec,ffi=zstd`, or the part of it for the
formats you ask; [compress.Encode] and [compress.Decode] work on a whole text:

```cesia norun
use std/compress
z = compress.Open()!
packed = compress.Encode("gzip", text.Repeat(1000, "abc"), z)
text.ByteLength(packed) < 100   (* true: 3,000 bytes in a few dozen *)
compress.Decode("gzip", packed, z)! == text.Repeat(1000, "abc")   (* true *)
```

[compress.Decode] stops at `most` bytes out (256 MiB unless you say), with an `Err`: a file of a few kilobytes can
decode to gigabytes (a *zip bomb*), so a program that decodes what it was sent bounds it. It reads a gzip file of
several members, as `cat a.gz b.gz` makes, and zstd frames one after the other. [compress.Encoder] and
[compress.Decoder] work piece by piece, for a body or a file larger than memory, `Flush` giving what can be decoded so
far: what [http.Compress](http.md#compression) does to a streamed response.

## Next

Your programs read and write the machine's files. The next chapter, [Data](data.md), works on many values at once: lists of records,
groups, counts, tables of columns.
