# cesia pkg and the engine of a native package: fetched from the release that [native] engines names, checked against the
# list of fingerprints beside it, its lines in cesia.lock for every system, installed again from the cache; a release
# that changed an engine, an engine that its list doesn't name, a release with no engine for this Cesia (the rest
# installed, and an engine built here kept and locked), and an address without encryption.
top=$(mktemp -d)
trap 'rm -rf "$top"' EXIT
export XDG_CACHE_HOME="$top/cache" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 LC_ALL=C
g() { git -C "$1" -c user.name=test -c user.email=test@example.com -c commit.gpgsign=false -c tag.gpgsign=false "${@:2}"; }
clean() { sed -e "s|$top|TOP|g" -e "s|$tag|TAG|g" -E -e 's/blake2:[0-9a-f]{64}/blake2:PRINT/g' -e 's/[0-9a-f]{40}/HASH/g'; }
printf 'use std/cesia\nuse std/io\nio.Print(cesia.Native())\n' > "$top/tag.ce"
tag=$(cesia run "$top/tag.ce")
print() { printf 'use std/cesia\nuse std/io\nuse std/sys\nio.Print(cesia.Fingerprint(sys.Read("%s").Value))\n' "$1" > "$top/print.ce"; cesia run --allow read "$top/print.ce"; }
db="$top/repos/bob/db"
mkdir -p "$db/cesia/db" "$top/releases/v1.0.0" "$top/releases/v1.1.0" "$top/releases/v2.0.0" && git init -q "$db"
release() { # version, engines of the cesia.toml: the package, its natives, and the release folder
  printf '[project]\nname = "db"\nsrc = ["cesia"]\n\n[native]\npackage = "cesia/db"\nnatives = ["open"]\nengines = "%s"\n' "$2" > "$db/cesia.toml"
  printf '(** A database. *)\nName = "db %s"\n' "$1" > "$db/cesia/db/db.ce"
  g "$db" add -A; g "$db" commit -q -m "$1"; g "$db" tag "$1"
}
release v1.0.0 "file://$top/releases/{version}/"
printf 'the engine of db v1.0.0 for this Cesia' > "$top/releases/v1.0.0/db-$tag.cmxs"
printf 'the engine of db v1.0.0 for another system' > "$top/releases/v1.0.0/db-1-ocaml9.0.0-linux-riscv64.cmxs"
for f in "$top"/releases/v1.0.0/db-*.cmxs; do t=${f##*/db-}; echo "${t%.cmxs} $(print "$f")"; done > "$top/releases/v1.0.0/db-engines.txt"
mkdir -p "$top/proj" && cd "$top/proj"
printf '[project]\nname = "proj"\n' > cesia.toml
echo "== add: the engine of this Cesia comes from the release, the lock names every system's"
cesia pkg add "file://$db@v1.0.0" 2>&1 | clean
find deps -type f | sort | clean
cat deps/bob/db/native/db-"$tag".cmxs; echo
sed -n '/^engines/,/^]/p' cesia.lock | clean
cesia pkg | clean
echo "== install again from the cache, the release gone"
rm -rf deps && mv "$top/releases/v1.0.0" "$top/releases/gone"
cesia pkg install 2>&1 | clean
cat deps/bob/db/native/db-"$tag".cmxs; echo
mv "$top/releases/gone" "$top/releases/v1.0.0"
echo "== an engine that isn't the one its list names: nothing is installed"
release v1.1.0 "file://$top/releases/{version}/"
printf 'an engine' > "$top/releases/v1.1.0/db-$tag.cmxs"
echo "$tag blake2:0000000000000000000000000000000000000000000000000000000000000000" > "$top/releases/v1.1.0/db-engines.txt"
cesia pkg update db --to v1.1.0 2>&1 | clean
cat deps/bob/db/cesia/db/db.ce
echo "== a list that isn't one"
printf 'one two three\n' > "$top/releases/v1.1.0/db-engines.txt"
cesia pkg update db --to v1.1.0 2>&1 | clean
echo "== a release with no engine for this Cesia: the rest is installed, and what to do is said"
release v2.0.0 "file://$top/releases/{version}/"
printf 'the engine of db v2.0.0 for another system' > "$top/releases/v2.0.0/db-1-ocaml9.0.0-linux-riscv64.cmxs"
echo "1-ocaml9.0.0-linux-riscv64 $(print "$top/releases/v2.0.0/db-1-ocaml9.0.0-linux-riscv64.cmxs")" > "$top/releases/v2.0.0/db-engines.txt"
cesia pkg update db --to v2.0.0 2>&1 | clean
find deps -type f | sort | clean
cesia pkg | clean
echo "== an engine built here, put in deps/, is kept and locked"
mkdir -p deps/bob/db/native && printf 'an engine built here' > deps/bob/db/native/db-"$tag".cmxs
cesia pkg | clean
cesia pkg install 2>&1 | clean
sed -n '/^engines/,/^]/p' cesia.lock | clean
cesia pkg | clean
echo "== an engine fetched without encryption is refused"
release v3.0.0 "http://example.com/db/{version}/"
cesia pkg update db --to v3.0.0 2>&1 | clean
cat deps/bob/db/cesia/db/db.ce
echo "== a list whose tag would leave native/ is refused"
release v4.0.0 "file://$top/releases/{version}/"
mkdir -p "$top/releases/v4.0.0"
echo "../../../evil $(print "$top/tag.ce")" > "$top/releases/v4.0.0/db-engines.txt"
cesia pkg update db --to v4.0.0 2>&1 | clean
echo "== a native package whose name would leave native/ is refused"
printf '[project]\nname = "../../evil"\nsrc = ["cesia"]\n\n[native]\npackage = "cesia/db"\nnatives = ["open"]\nengines = "file://%s/releases/{version}/"\n' "$top" > "$db/cesia.toml"
g "$db" add -A; g "$db" commit -q -m v5.0.0; g "$db" tag v5.0.0
cesia pkg update db --to v5.0.0 2>&1 | clean
find "$top" -name 'evil*' | clean
cat deps/bob/db/cesia/db/db.ce
