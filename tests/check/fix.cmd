# cesia check --fix: the safe fixes made in the file, in as many rounds as they need, then what is left.
fix_dir=$(mktemp -d)
cp fixme.txt "$fix_dir/fixme.ce"
cd "$fix_dir" && cesia check --fix fixme.ce
cat fixme.ce
cesia check --fix --stdin fixme.ce < /dev/null
cd - > /dev/null && rm -r "$fix_dir"
