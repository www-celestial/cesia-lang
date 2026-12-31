dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
for n in a b; do
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -subj "/CN=$n" -addext subjectAltName=IP:127.0.0.1 -days 2 -keyout "$dir/$n.key" -out "$dir/$n.pem" 2>/dev/null
done
"$root/_build/default/src/bin/main.exe" run $no_spec --allow ffi=ssl,ffi=crypto,net=own reload.ce "$dir" 2>&1
