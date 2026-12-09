# Which packages wait for the first code that names them: those whose top level does nothing a program sees and nothing
# that can fail. One package a form of top level; the second run, with the entries there, shows those that wait, each on a
# line of CESIA_LOAD_SHOW, and the program prints the same as without a cache.
top=$(mktemp -d)
trap 'rm -rf "$top"' EXIT
export XDG_CACHE_HOME="$top/cache"
p="$top/p"
mkdir -p "$p/src"
printf '[project]\nname = "inert"\n' > "$p/cesia.toml"
pad='(* This comment makes the package long enough to be kept in the cache of loaded packages, which keeps none of fewer
   than 512 bytes: those parse faster than their entry is found, read and checked. It says nothing else, and it is long,
   so that the files of this test are kept, each of them, as the packages of a real program are, which are longer. A
   package of a real program has comments of its own, which say what each of its names gives, and what it costs; this
   one has only this comment, which is long enough for that, and the few lines of code below it. *)'
# name, then its top level past its functions
form() {
  mkdir -p "$p/src/$1"
  printf 'use std/io\n\n%s\n\nShown() = io.Print("%s")   (** Says its name. *)\n\n%s\n' "$pad" "$1" "$2" > "$p/src/$1/$1.ce"
}
form functions 'defn Twice(x)
  (** Twice. *)
  2 * x
end'
form literals 'Number = 1   (** A number. *)
Float = 2.5   (** A float. *)
Text = "a text"   (** A text. *)
Yes = true   (** A bool. *)
Nothing = missing   (** Nothing. *)
Negative = -3   (** Below zero. *)'
form lists 'Items = [1, "two", [3, 4]]   (** A list. *)
Grid = [1 2; 3 4]   (** A matrix. *)'
form records 'Colors = {Ground: 0x0E1013, Code: 0x1C1E22}   (** A record. *)
Codes = {1: "one", 2: "two"}   (** A map of numbers. *)'
form lambdas 'Twice = x -> 2 * x   (** A function in a variable. *)
Say = () -> io.Print("said")   (** Its effect waits for a call. *)'
form names 'Print = io.Print   (** A native of another package. *)
Own = Shown   (** A function of the package. *)
First = 1   (** A number. *)
Again = First   (** A variable given before. *)'
form sums 'Size = 1024 * 1024 * 1024   (** A product that fits. *)
Half = 1 - 0.5   (** A float. *)'
form big 'Big = 2147483648 * 4   (** Too large to tell at once that it fits: it runs at the start. *)'
form calls 'Upper = io.Print("calls: its top level runs at the start")   (** A call. *)'
form holes 'Hello = "hello $(1 + 1)"   (** A text with a hole. *)'
form loops 'Total = 0   (** A sum. *)
for i in 1..3
  Total = Total + i
end'
form branches 'Mode = if true "a" else "b" end   (** A test. *)'
form structs 'struct Point { X, Y }

interface Sized { Area() }

(p Point) Area() = p.X * p.Y   (** Its area. *)'
form fields 'Origin = {X: 0}.X   (** A field read: it can fail. *)'
form borrowed 'Seen = literals.Number   (** A variable of another package, which its top level gave once. *)'
sed -i.bak 's|^use std/io$|use src/literals\
use std/io|' "$p/src/borrowed/borrowed.ce" && rm "$p/src/borrowed/borrowed.ce.bak"
names=(functions literals lists records lambdas names sums big calls holes loops branches structs fields borrowed)
{
  for n in "${names[@]}"; do echo "use src/$n"; done
  echo "use std/io"
  echo
  echo 'io.Print("main")'
  for n in "${names[@]}"; do echo "$n.Shown()"; done
} > "$p/main.ce"
run() {
  (cd "$p" && CESIA_LOAD_SHOW=1 cesia run $no_spec --allow "read=$p" main.ce 2> "$top/err"; echo "exit $?")
  for i in $(seq 1 500); do pgrep -f -- "read=$p" > /dev/null || break; sleep 0.01; done
  sed 's/^/  /' "$top/err"
}
echo "== without the entries"
run
echo "== with them: these wait"
run
