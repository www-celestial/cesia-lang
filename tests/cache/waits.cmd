# A package whose top level does nothing a program sees waits, once its entry is there, for the first code that names it:
# the run prints the same as without a cache, in the same order, the packages with effects load where they did, and an
# error of a use or of a name still stops the start, with the same message. CESIA_LOAD_SHOW says, on the errors, what
# waits and what loads.
top=$(mktemp -d)
trap 'rm -rf "$top"' EXIT
export XDG_CACHE_HOME="$top/cache"
p="$top/p"
mkdir -p "$p/src/loud" "$p/src/quiet" "$p/src/rare" "$p/src/shapes" "$p/src/typed"
printf '[project]\nname = "waits"\n' > "$p/cesia.toml"
# A long comment: below 512 bytes, a package is parsed again rather than kept.
pad='(* This comment makes the package long enough to be kept in the cache of loaded packages, which keeps none of fewer
   than 512 bytes: those parse faster than their entry is found, read and checked. It says nothing else, and it is long,
   so that the files of this test are kept, each of them, as the packages of a real program are, which are longer. A
   package of a real program has comments of its own, which say what each of its names gives, and what it costs; this
   one has only this comment, which is long enough for that, and the few lines of code below it. *)'
cat > "$p/src/loud/loud.ce" <<EOF
use std/io

$pad

io.Print("loud: its top level runs at the start")

Value() = 1   (** One. *)
EOF
cat > "$p/src/quiet/quiet.ce" <<EOF
use src/loud
use std/io
use std/value

$pad

Gutter = 62   (** A number. *)
Width = 6 * 1024 * 1024   (** A product of numbers. *)
Ratio = -0.5   (** A negative number. *)
Name = "quiet"   (** A text. *)
Sizes = [1, 2, 3]   (** A list. *)
Dark = {Ground: 0x0E1013, Code: 0x1C1E22}   (** A record. *)
Codes = {1: "one", 2: "two"}   (** A map. *)
Twice = x -> 2 * x   (** A function in a variable. *)
Same = Sizes   (** A variable given before. *)
Sum = Value   (** A function of the package. *)

defn Value()
  (** What the package gives, with a value of src/loud, which loaded at the start. *)
  Gutter + loud.Value() + Width + Twice(Same[2]) + value.Len(Codes)
end

Say() = io.Print("quiet: \$(Name), \$(Ratio), \$(Dark.Code), \$(Codes[2])")   (** Prints. *)
EOF
cat > "$p/src/rare/rare.ce" <<EOF
use std/io

$pad

Word = "rare"   (** A word. *)

Said() = io.Print("rare: \$(Word), at its first call")   (** Prints. *)
EOF
cat > "$p/src/shapes/shapes.ce" <<EOF
$pad

struct Point { X, Y }

interface Sized { Area() }

struct Square { Side }

(s Square) Area() = s.Side * s.Side   (** The area of a square. *)

Origin = Point(0, 0)   (** A call: this package loads at the start. *)
EOF
cat > "$p/src/typed/typed.ce" <<EOF
$pad

struct Point { X, Y }

interface Sized { Area() }

struct Square { Side }

(s Square) Area() = s.Side * s.Side   (** The area of a square. *)

Unit = 1   (** One. *)
EOF
cat > "$p/main.ce" <<'EOF'
use src/quiet
use src/rare
use src/shapes
use src/typed
use std/io
use std/sys
use std/value

io.Print("main: starts")

(* A type of a waiting package, the one place this file names it: it loads when this function is compiled. *)
area(a typed.Sized) = a.Area()

defn rarely()
  (** The one function that names src/rare: the package loads at its first call, as the code of a function is compiled
      then, whatever branch of it runs. *)
  rare.Said()
end

defn kind(v)
  (** A pattern of a struct of a waiting package. *)
  match v
    typed.Point(a, b) -> "point $a $b"
    else -> "other"
  end
end

io.Print("main: $(quiet.Value())")
quiet.Say()
io.Print("main: $(area({Area: () -> 9})) $(kind(1))")
io.Print("main: $(shapes.Origin.X) $(shapes.Square(2).Area())")
if value.Equal(sys.Args, ["rare"])
  rarely()
end
io.Print("main: ends")
EOF
# A run, then the end of the copy of it that writes its entries once it has ended. Its errors, past the run's output.
# Its grant names the folder of the test, which tells its copy among the processes.
run() {
  (cd "$p" && CESIA_LOAD_SHOW=1 cesia run $no_spec --allow "read=$p" main.ce "$@" 2> "$top/err"; echo "exit $?")
  for i in $(seq 1 500); do pgrep -f -- "read=$p" > /dev/null || break; sleep 0.01; done
  sed 's/^/  /' "$top/err"
}
echo "== the first run, nothing in the cache: everything loads at its use"
run
echo "== the second: what does nothing at its top level waits"
run
echo "== a rare branch: its package loads at its first call"
run rare
echo "== without a cache, the same"
XDG_CACHE_HOME=/proc/none run rare
echo "== a use of a waiting package gone: the start stops, as without a cache"
mv "$p/src/loud" "$top/loud"
run
XDG_CACHE_HOME=/proc/none run
mv "$top/loud" "$p/src/loud"
echo "== a name it reads gone: the start stops, as without a cache"
cp "$p/src/loud/loud.ce" "$top/loud.ce"
sed -i.bak 's/^Value() = 1/Other() = 1/' "$p/src/loud/loud.ce" && rm "$p/src/loud/loud.ce.bak"
run
XDG_CACHE_HOME=/proc/none run
cp "$top/loud.ce" "$p/src/loud/loud.ce"
echo "== back: the start as before"
run
run
echo "== an entry changed while its package waits, before its first use: the same output"
cat > "$p/pause.ce" <<'CE'
use src/quiet
use std/io
use std/sys

io.Print("pause: placed")
_ = sys.ReadInput(1)
io.Print("pause: $(quiet.Value())")
quiet.Say()
CE
load="$top/cache/cesia/load"
entries() { for f in "$load"/*; do [ "${f##*/}" = total ] || printf '%s\n' "$f"; done; }
pause() {
  (cd "$p" && cesia run $no_spec --allow "read=$p" pause.ce 2>&1; echo "exit $?")
  for i in $(seq 1 500); do pgrep -f -- "read=$p" > /dev/null || break; sleep 0.01; done
}
expected=$(echo x | pause | cksum)
echo x | pause
# Every byte of the tail of an entry changed in place, the same file: its head's length is in its bytes 16 to 24.
records() {
  local head=$((24 + $(od -An -td8 -j16 -N8 "$1" | tr -d ' '))) size
  size=$(wc -c < "$1" | tr -d ' ')
  { head -c "$head" "$1"; head -c $((size - head)) /dev/zero; } > "$top/changed"
  cat "$top/changed" > "$1"
}
unlinked() { rm "$1"; }
replaced() { printf 'another file' > "$top/other"; mv "$top/other" "$1"; }
under() {
  rm -f "$top/fifo" "$top/out"
  mkfifo "$top/fifo"
  pause < "$top/fifo" > "$top/out" &
  exec 9> "$top/fifo"
  for i in $(seq 1 500); do [ -s "$top/out" ] && break; sleep 0.01; done
  for f in $(entries); do "$1" "$f"; done
  echo x >&9
  exec 9>&-
  wait
  [ "$(cksum < "$top/out")" = "$expected" ] && echo "$1: the same output" || { echo "$1: another output"; cat "$top/out"; }
  [ "$(echo x | pause | cksum)" = "$expected" ] && echo "$1: the next run, the same output" || echo "$1: the next run, another output"
}
under records
under unlinked
under replaced
# A plugin that reads the cells of a package of std/ by its name, as std/sql's servers read std/date's Date, loads it
# first when it waits: the same output with the entries there.
printf 'use std/sql\nuse std/io\nio.Print(sql.Open("postgres://u:p@127.0.0.1:1/db"))\n' > "$p/sql.ce"
for run in first again; do (cd "$p" && cesia run $no_spec --allow net sql.ce 2>&1; echo "$run: exit $?"); done
