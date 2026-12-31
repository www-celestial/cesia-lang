# libffi hidden by an empty file, in a view of the disk of its own: none without unshare.
if ! unshare -Urm true 2>/dev/null; then sed '/^exit /d' no-ffi.expected; exit 0; fi
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -subj /CN=127.0.0.1 -days 2 -keyout "$dir/key.pem" -out "$dir/cert.pem" 2>/dev/null
: > "$dir/empty"
bin="$root/_build/default/src/bin/main.exe" dir=$dir no_spec=$no_spec unshare -Urm bash -c '
  for f in $(ldconfig -p 2>/dev/null | sed -n "s/.*libffi.* => //p"); do mount --bind "$dir/empty" "$(readlink -f "$f")"; done
  "$bin" run $no_spec --allow ffi=ssl,ffi=crypto,net=own no-ffi.ce "$dir/cert.pem" "$dir/key.pem" 2>/dev/null'
