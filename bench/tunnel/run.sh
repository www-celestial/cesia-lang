#!/usr/bin/env bash
# What a byte relay written in Cesia carries: relay.ce alone on the first core, far.ce and the visitors on others.
#   bench/tunnel/run.sh MODE...     modes: direct (TCP to TCP), tls (TCP to TLS), quic (TCP to QUIC streams)
# SECONDS_EACH (3), IDLE (2000), CESIA (the build of this repository), RELAY_CPU, FAR_CPU and LOAD_CPU set the rest.
set -eu
cd "$(dirname "$0")"
root=$PWD/../..
cesia=${CESIA:-$root/_build/default/src/bin/main.exe}
ulimit -n "$(ulimit -Hn)"
dir=$root/_build/tunnel-bench
mkdir -p "$dir"
jobs=()
trap 'kill "${jobs[@]}" 2> /dev/null || true' EXIT
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -subj /CN=127.0.0.1 -days 2 -keyout "$dir/key.pem" -out "$dir/cert.pem" 2> /dev/null
port_of() {
  for _ in $(seq 100); do
    [ -s "$1" ] && { head -1 "$1"; return; }
    sleep 0.05
  done
  echo "no port in $1" >&2
  exit 1
}
for mode in "$@"; do
  : > "$dir/far"
  : > "$dir/relay"
  taskset -c "${FAR_CPU:-1,5}" "$cesia" run --allow net,ffi=ssl,ffi=crypto far.ce "$mode" "$dir/cert.pem" "$dir/key.pem" > "$dir/far" &
  jobs+=($!)
  far=$(port_of "$dir/far")
  taskset -c "${RELAY_CPU:-0}" "$cesia" run --allow net,ffi=ssl,ffi=crypto relay.ce "$mode" "$far" > "$dir/relay" &
  relay=$!
  jobs+=("$relay")
  port=$(port_of "$dir/relay")
  taskset -c "${LOAD_CPU:-2,3,6,7}" python3 -I load.py "$mode" "$port" "$relay" "${SECONDS_EACH:-3}" "${IDLE:-2000}"
done
