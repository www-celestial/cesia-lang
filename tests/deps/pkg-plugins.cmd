# cesia pkg and the plugins of a native package, the files its engine loads beside it ([native] plugins): each fetched
# from the release that [native] engines names, by a list of its own beside it, checked and locked in cesia.lock as the
# engine is, the lines of every system its release has (macOS and Windows too), kept by an install and put back from the
# cache; a plugin that differs from its list, that the release lacks, or whose list is missing stops the install, and
# nothing is installed; a release whose plugin has no file for this Cesia where its engine has one installs the engine
# alone and says nothing (a plugin linked into the engine on that system), one with neither says what to do for each,
# naming its own systems; a plugin built here is kept and locked; [native] plugins that aren't names are refused.
top=$(mktemp -d)
trap 'rm -rf "$top"' EXIT
export XDG_CACHE_HOME="$top/cache" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 LC_ALL=C
g() { git -C "$1" -c user.name=test -c user.email=test@example.com -c commit.gpgsign=false -c tag.gpgsign=false "${@:2}"; }
clean() { sed -e "s|$top|TOP|g" -e "s|$tag|TAG|g" -E -e 's/blake2:[0-9a-f]{64}/blake2:PRINT/g' -e 's/[0-9a-f]{40}/HASH/g'; }
printf 'use std/cesia\nuse std/io\nio.Print(cesia.Native())\n' > "$top/tag.ce"
tag=$(cesia run "$top/tag.ce")
print() { printf 'use std/cesia\nuse std/io\nuse std/sys\nio.Print(cesia.Fingerprint(sys.Read("%s").Value))\n' "$1" > "$top/print.ce"; cesia run --allow read "$top/print.ce"; }
db="$top/repos/bob/db"
mkdir -p "$db/cesia/db" && git init -q "$db"
others="1-ocaml5.5.0-macos-arm64 1-ocaml5.5.0-windows-x86_64"
release() { # version, then the plugins of its [native]
  printf '[project]\nname = "db"\nsrc = ["cesia"]\n\n[native]\npackage = "cesia/db"\nnatives = ["open"]\nengines = "file://%s/releases/{version}/"\nplugins = %s\n' "$top" "$2" > "$db/cesia.toml"
  printf '(** A database. *)\nName = "db %s"\n' "$1" > "$db/cesia/db/db.ce"
  g "$db" add -A; g "$db" commit -q -m "$1"; g "$db" tag "$1"
  mkdir -p "$top/releases/$1"
}
publish() { # version, name, then tags: a file for each, and their list
  local dir="$top/releases/$1" name=$2 t
  shift 2
  for t in "$@"; do
    printf '%s %s for %s' "$name" "${dir##*/}" "$t" > "$dir/$name-$t.cmxs"
    echo "$t $(print "$dir/$name-$t.cmxs")"
  done > "$dir/$name-engines.txt"
}
release v1.0.0 '["db-search"]'
publish v1.0.0 db "$tag" $others
publish v1.0.0 db-search "$tag" $others
mkdir -p "$top/proj" && cd "$top/proj"
printf '[project]\nname = "proj"\n' > cesia.toml
echo "== add: the engine and its plugin come from the release; the lock names every system's, macOS and Windows too"
cesia pkg add "file://$db@v1.0.0" 2>&1 | clean
find deps -type f | sort | clean
cat deps/bob/db/native/db-search-"$tag".cmxs | clean; echo
sed -n '/^engines/,/^]/p' cesia.lock | clean
cesia pkg | clean
echo "== install again: the plugin stays; changed or taken away by hand, it comes back from the cache, the release gone"
cesia pkg install 2>&1 | clean
find deps -type f | sort | clean
mv "$top/releases/v1.0.0" "$top/releases/gone"
printf 'changed' > deps/bob/db/native/db-search-"$tag".cmxs
cesia pkg | clean
cesia pkg install 2>&1 | clean
cat deps/bob/db/native/db-search-"$tag".cmxs | clean; echo
rm deps/bob/db/native/db-search-"$tag".cmxs
cesia pkg | clean
cesia pkg install 2>&1 | clean
cat deps/bob/db/native/db-search-"$tag".cmxs | clean; echo
cesia pkg | clean
mv "$top/releases/gone" "$top/releases/v1.0.0"
echo "== a plugin that isn't the one its list names: nothing is installed"
release v1.1.0 '["db-search"]'
publish v1.1.0 db "$tag"
publish v1.1.0 db-search "$tag"
printf 'another plugin' > "$top/releases/v1.1.0/db-search-$tag.cmxs"
cesia pkg update db --to v1.1.0 2>&1 | clean
cat deps/bob/db/cesia/db/db.ce
echo "== a plugin that its list names and the release lacks: nothing is installed"
rm "$top/releases/v1.1.0/db-search-$tag.cmxs"
cesia pkg update db --to v1.1.0 2>&1 | clean
cat deps/bob/db/cesia/db/db.ce
echo "== a release without the list of its plugin: nothing is installed"
rm "$top/releases/v1.1.0/db-search-engines.txt"
cesia pkg update db --to v1.1.0 2>&1 | clean
cat deps/bob/db/cesia/db/db.ce
sed -n '/^engines/,/^]/p' cesia.lock | clean
echo "== a release whose plugin has no file for this Cesia, where its engine has one: the engine alone, nothing said"
release v2.0.0 '["db-search"]'
publish v2.0.0 db "$tag" $others
publish v2.0.0 db-search $others
cesia pkg update db --to v2.0.0 2>&1 | clean
find deps -type f | sort | clean
sed -n '/^engines/,/^]/p' cesia.lock | clean
cesia pkg | clean
echo "== a plugin built here, put in deps/, is kept and locked"
printf 'a plugin built here' > deps/bob/db/native/db-search-"$tag".cmxs
cesia pkg | clean
cesia pkg install 2>&1 | clean
sed -n '/^engines/,/^]/p' cesia.lock | clean
cesia pkg | clean
echo "== a release with neither for this Cesia: each says the systems it has"
release v2.1.0 '["db-search"]'
publish v2.1.0 db 1-ocaml5.5.0-macos-arm64
publish v2.1.0 db-search 1-ocaml5.5.0-windows-x86_64
cesia pkg update db --to v2.1.0 2>&1 | clean
find deps -type f | sort | clean
echo "== [native] plugins that aren't names, given twice, the engine's or no array are refused"
n=0
for plugins in '["../evil"]' '["db-search", "db-search"]' '["db"]' '"db-search"'; do
  release "v3.$n.0" "$plugins"
  cesia pkg update db --to "v3.$n.0" 2>&1 | clean
  n=$((n + 1))
done
find "$top" -name 'evil*' | clean
cat deps/bob/db/cesia/db/db.ce
