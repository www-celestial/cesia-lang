# Two workers share a ring by name: numbered values of both, read back as plain data; a function refused.
port=$("$root/_build/default/src/bin/main.exe" run --allow net=own "$root/tests/free-port.ce")
dir=$(mktemp -d)
"$root/_build/default/src/bin/main.exe" run $no_spec --workers 2 --allow net=:$port,exec=sh,read=$dir,write=$dir workers-ring.ce $port "$dir" > "$dir/.out" 2>&1 &
pid=$!
for _ in $(seq 1 1000); do [ -s "$dir/seen" ] && break; sleep 0.01; done
cat "$dir/seen"; echo
for _ in $(seq 1 500); do grep -q "holds data" "$dir/.out" && break; sleep 0.01; done
grep -o "A ring that the workers share holds data, not [a-z <>]*" "$dir/.out" | head -1
# the worker that ended is started again: stopped once it is up
for _ in $(seq 1 500); do [ "$(ls "$dir" | grep -c '^ready-')" -ge 3 ] && break; sleep 0.01; done
kill -TERM $pid
wait $pid
code=$?
rm -rf "$dir"
(exit $code)
