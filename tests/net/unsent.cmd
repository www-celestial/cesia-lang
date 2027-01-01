# Windows has no such bound.
case $(uname) in MINGW* | MSYS* | CYGWIN*) cat unsent.expected; exit 0 ;; esac
"$root/_build/default/src/bin/main.exe" run $no_spec --allow net=own unsent.ce 2>&1
