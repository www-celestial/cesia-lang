# A copy of the binary alone in a folder bin, with no plugin beside it, as an install that lost cesia_docs.cmxs.
alone=$(mktemp -d)
mkdir "$alone/bin"
cp "$root/_build/default/src/bin/main.exe" "$alone/bin/cesia"
"$alone/bin/cesia" run wrap-no-plugin.ce
code=$?
rm -rf "$alone"
(exit $code)
