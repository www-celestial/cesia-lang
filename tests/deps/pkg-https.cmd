# cesia pkg and the engine of a native package over https, as from a GitHub release: the engine and its list fetched from
# a server of this machine whose certificate the system trusts (SSL_CERT_FILE), a redirect to another https:// address
# followed; refused, nothing installed: a redirect to http://, a server whose certificate the system doesn't trust, a
# release without its list.
top=$(mktemp -d)
server=""
trap 'if [ -n "$server" ]; then kill "$server" 2>/dev/null; wait "$server" 2>/dev/null; fi; rm -rf "$top"' EXIT
export XDG_CACHE_HOME="$top/cache" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 LC_ALL=C
g() { git -C "$1" -c user.name=test -c user.email=test@example.com -c commit.gpgsign=false -c tag.gpgsign=false "${@:2}"; }
port=$(cesia run --allow net=own "$root/tests/free-port.ce")
here="127.0.0.1:$port"
clean() { sed -e "s|$top|TOP|g" -e "s|$tag|TAG|g" -e "s|$here|HERE|g" -E -e 's/blake2:[0-9a-f]{64}/blake2:PRINT/g' -e 's/[0-9a-f]{40}/HASH/g'; }
printf 'use std/cesia\nuse std/io\nio.Print(cesia.Native())\n' > "$top/tag.ce"
tag=$(cesia run "$top/tag.ce")
print() { printf 'use std/cesia\nuse std/io\nuse std/sys\nio.Print(cesia.Fingerprint(sys.Read("%s").Value))\n' "$1" > "$top/print.ce"; cesia run --allow read "$top/print.ce"; }
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -subj /CN=127.0.0.1 -addext subjectAltName=IP:127.0.0.1 -days 2 -keyout "$top/key.pem" -out "$top/cert.pem" 2> /dev/null
mkdir -p "$top/releases"
# The binary itself, not the function cesia of golden.sh: $! is then the server, which the trap stops (TERM).
"$root/_build/default/src/bin/main.exe" run --allow "read=$top,net=:$port,ffi=ssl,ffi=crypto" serve-https.ce "$top/cert.pem" "$top/key.pem" "$top/releases" "$port" > "$top/server.log" 2>&1 &
server=$!
for _ in $(seq 1 500); do (exec 3<> "/dev/tcp/127.0.0.1/$port") 2> /dev/null && break; sleep 0.01; done
export SSL_CERT_FILE="$top/cert.pem"
db="$top/repos/bob/db"
mkdir -p "$db/cesia/db" && git init -q "$db"
release() { # version, where its engines are: the package, its native, the engine for this Cesia and its list
  printf '[project]\nname = "db"\nsrc = ["cesia"]\n\n[native]\npackage = "cesia/db"\nnatives = ["open"]\nengines = "%s"\n' "$2" > "$db/cesia.toml"
  printf '(** A database. *)\nName = "db %s"\n' "$1" > "$db/cesia/db/db.ce"
  g "$db" add -A; g "$db" commit -q -m "$1"; g "$db" tag "$1"
  mkdir -p "$top/releases/$1"
  printf 'the engine of db %s for this Cesia' "$1" > "$top/releases/$1/db-$tag.cmxs"
  echo "$tag $(print "$top/releases/$1/db-$tag.cmxs")" > "$top/releases/$1/db-engines.txt"
}
release v1.0.0 "https://$here/files/{version}/"
mkdir -p "$top/proj" && cd "$top/proj"
printf '[project]\nname = "proj"\n' > cesia.toml
echo "== add: the engine of this Cesia and its list come from the release over https"
cesia pkg add "file://$db@v1.0.0" 2>&1 | clean
cat deps/bob/db/native/db-"$tag".cmxs; echo
sed -n '/^engines/,/^]/p' cesia.lock | clean
cesia pkg | clean
echo "== a release whose engines are sent on to another https:// address: followed"
release v1.1.0 "https://$here/moved/{version}/"
cesia pkg update db --to v1.1.0 2>&1 | clean
cat deps/bob/db/native/db-"$tag".cmxs; echo
echo "== a release whose engines are sent on to an http:// address: refused, nothing installed"
release v1.2.0 "https://$here/plain/{version}/"
cesia pkg update db --to v1.2.0 2>&1 | clean
cat deps/bob/db/cesia/db/db.ce
echo "== a server whose certificate the system doesn't trust: refused, nothing installed"
release v1.3.0 "https://$here/files/{version}/"
SSL_CERT_FILE="$top/key.pem" cesia pkg update db --to v1.3.0 2>&1 | clean
cat deps/bob/db/cesia/db/db.ce
echo "== a release without its list: refused, nothing installed"
release v1.4.0 "https://$here/files/{version}/"
rm "$top/releases/v1.4.0/db-engines.txt"
cesia pkg update db --to v1.4.0 2>&1 | clean
cat deps/bob/db/cesia/db/db.ce
cesia pkg | clean
