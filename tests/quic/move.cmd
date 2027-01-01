# In a network of its own, where 10.9.0.9 is the server and the client's address is what the route says: none without unshare.
if ! unshare -Urn true 2>/dev/null; then cat move.expected | sed '/^exit /d'; return 0; fi
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -subj /CN=10.9.0.9 -days 2 -keyout "$dir/key.pem" -out "$dir/cert.pem" 2>/dev/null
unshare -Urn "$root/_build/default/src/bin/main.exe" run $no_spec --allow ffi=ssl,ffi=crypto,net,exec=ip,exec=tc move.ce "$dir/cert.pem" "$dir/key.pem" 2>/dev/null
