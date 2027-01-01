# Only Linux has such a bound.
[ "$(uname)" = Linux ] || { cat unsent.expected; exit 0; }
"$root/_build/default/src/bin/main.exe" run $no_spec --allow net=own unsent.ce 2>&1
