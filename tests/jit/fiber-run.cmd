# fiber.Run in native code: what ../wasm/fiber-run.ce prints is the same from the interpreter, from native code at the first
# call, whose natives wait in place, and from native code once hot.
cd ../wasm
for mode in off always hot; do
  CESIA_JIT=$mode cesia run $no_spec fiber-run.ce 2>&1 | diff - <(head -n -1 fiber-run.expected) > /dev/null && echo "$mode: same"
done
