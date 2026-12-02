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
# A use with braces on the first line of a file with no line end at its end, and one after a comment, its lines ended by
# \r\n: fmt finds each, sorts its braces and keeps the line ends.
printf 'use std/text {Upper, Lower}' > one.ce
printf '(* a *)\r\nuse std/text {Upper, Lower}\r\n\r\nx = Lower(Upper("a"))\r\n' > two.ce
cesia fmt --check one.ce two.ce
echo "check one, two: $?"
cesia fmt one.ce two.ce
cat one.ce
tr '\r' '~' < two.ce
