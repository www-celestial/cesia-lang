# On Linux only: 1000 sockets are past the 256 files that macOS allows a program, and past what its select takes.
if [ ! -d /proc/self ]; then sed "/^exit /d" idle.expected; exit 0; fi
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -subj /CN=127.0.0.1 -days 2 -keyout "$dir/key.pem" -out "$dir/cert.pem" 2>/dev/null
"$root/_build/default/src/bin/main.exe" run $no_spec --allow ffi=ssl,ffi=crypto,net=own idle.ce "$dir/cert.pem" "$dir/key.pem" 2>/dev/null
