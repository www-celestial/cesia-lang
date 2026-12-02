# A tool of Cesia, as cesia fmt, is kept in the cache of loaded packages as a program is: its first run writes as many
# entries as a run of a copy of its program, which keeps the packages it loads and itself, and the runs after it read
# them, write nothing, and give the same output. Before, the tool was read from its source at each run: one entry less.
top=$(mktemp -d)
trap 'rm -rf "$top"' EXIT
cp "$root/src/tools/fmt.ce" "$top/copy.ce"
printf 'use std/io\n\nio.Print(1)\n' > "$top/one.ce"
# The entries of a folder of caches, without its count of bytes and the files being written.
entries() { for f in "$1"/cesia/load/*; do case "${f##*/}" in total | *.tmp | '*') ;; *) printf '%s\n' "$f" ;; esac; done; }
# The end of the copy of a run that writes its entries once the run has ended.
written() { for i in $(seq 1 500); do pgrep -f -- "$top/" > /dev/null || return 0; sleep 0.01; done; echo "the entries were not written in 5 s"; }
XDG_CACHE_HOME="$top/run" cesia run $no_spec --allow read,write "$top/copy.ce" --check "$top/one.ce"
echo "the copy: exit $?"
written
check() { XDG_CACHE_HOME="$top/fmt" cesia fmt --check "$top/one.ce"; echo "fmt: exit $?"; written; }
check
[ "$(entries "$top/fmt" | wc -l)" = "$(entries "$top/run" | wc -l)" ] && echo "fmt: as many entries as the copy of its program"
ls -i $(entries "$top/fmt") > "$top/first"
check
ls -i $(entries "$top/fmt") | cmp -s - "$top/first" && echo "fmt again: the same entries, none written again"
