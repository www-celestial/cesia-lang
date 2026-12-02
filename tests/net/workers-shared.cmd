# Two workers share their tables by name: one rate limit for both, and a Forget or an Empty of one seen by the other.
port=$("$root/_build/default/src/bin/main.exe" run --allow net=own "$root/tests/free-port.ce")
dir=$(mktemp -d)
"$root/_build/default/src/bin/main.exe" run $no_spec --workers 2 --allow net=:$port,exec=sh,read=$dir,write=$dir workers-shared.ce $port "$dir" > "$dir/.out" 2>&1 &
pid=$!
for _ in $(seq 1 1000); do [ -f "$dir/epoch-seen" ] && break; sleep 0.01; done
total=0; for f in "$dir"/passed-*; do total=$((total + $(cat "$f"))); done
echo "passed in all: $total"
echo "the other worker, after the forget (gone, its own table kept): $(cat "$dir/after-forget")"
echo "epoch before the empty: $(cat "$dir/emptied"), seen by the first after it: $(cat "$dir/epoch-seen")"
kill -TERM $pid
wait $pid
code=$?
rm -rf "$dir"
(exit $code)
