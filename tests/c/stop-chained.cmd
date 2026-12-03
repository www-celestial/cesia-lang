# The program gets TERM twice from itself, after a sys.Run: it goes on, and the library's handler counts both.
f="$root/_build/default/tests/c/libfixture.so"
"$root/_build/default/src/bin/main.exe" run $no_spec --allow "ffi=$f,exec=true" stop-chained.ce "$f" 2>&1
