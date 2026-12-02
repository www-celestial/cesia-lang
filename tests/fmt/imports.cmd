# cesia fmt on a copy of a file whose uses import names out of order and over several lines: --check names it, fmt
# sorts each brace list and wraps the long one, the file runs as before, and fmt on its own output changes nothing.
top=$(mktemp -d)
trap 'rm -rf "$top"' EXIT
cp imports.ce "$top/"
cd "$top"
cesia run imports.ce
cesia fmt --check imports.ce
echo "check: $?"
cesia fmt imports.ce
echo "fmt: $?"
cat imports.ce
cesia run imports.ce
cesia fmt --check imports.ce
echo "check again: $?"
