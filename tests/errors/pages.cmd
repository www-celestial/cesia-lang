# Each page of docs/errors/: the code of its wrong code gives the code of the page, at run when the block fails, else for
# cesia check; the code of its fix runs, unless norun, and doesn't give that code. Each runs alone in a folder of its own.
# A norun block has no error but the page's own, as the site checks it. A wrong code that a book takes (--> or a use
# after code) or that only a run with what a book can't hold shows (a C library, a server, files beside it) is norun, or
# a text block: the page only shows it. A toml block that doesn't read is norun too, as the site reads the others. A page of
# cesia.toml (E12, W03) has toml blocks: cesia check of a project with each as its cesia.toml. One line for each page
# that is wrong. PAGES=E01 tests only the pages whose code starts so.
pages_tmp=$(mktemp -d)
pages_total=0
for page in ../../docs/errors/${PAGES:-[EW]}*.md; do
  code=$(basename "$page" .md)
  pages_total=$((pages_total + 1))
  awk -v out="$pages_tmp/$code" '
    /^## / { sec = ($0 ~ /wrong/) ? "wrong" : (($0 ~ /fix/) ? "fix" : ""); next }
    /^```(cesia|toml|text)/ && sec != "" && !(sec in done) { inside = 1; print $0 > (out "." sec ".words"); next }
    /^```/ && inside { inside = 0; done[sec] = 1; next }
    inside { print > (out "." sec ".ce") }
  ' "$page"
  if [ ! -f "$pages_tmp/$code.wrong.words" ] || [ ! -f "$pages_tmp/$code.fix.words" ]; then
    echo "$code: a block is missing under The wrong code or The fix"
    continue
  fi
  found=$(grep -m1 '^- Found: ' "$page" | cut -c10-)
  level=$(grep -m1 '^- Level: ' "$page" | cut -c10-)
  (
    cd "$pages_tmp" || exit
    mkdir "$code-wrong" "$code-fix"
    cp "$code.wrong.ce" "$code-wrong/page.ce" 2> /dev/null
    cp "$code.fix.ce" "$code-fix/page.ce" 2> /dev/null
    # A file that isn't UTF-8 can't be a block of a page: its block says that its bytes are Latin-1, and so they become.
    [ "$code" = E0101 ] && iconv -f UTF-8 -t LATIN1 "$code.wrong.ce" > "$code-wrong/page.ce"
    # A check that is off unless cesia.toml turns it on: on, for its wrong code.
    [ "$level" = off ] && printf '[project]\nname = "page"\n\n[check]\n%s = "warning"\n' "$code" > "$code-wrong/cesia.toml"
    marks() { (cd "$1" && cesia check --json page.ce 2> /dev/null); }
    others() { grep '"severity":"error"' | grep -v "\"code\":\"$code\"" | head -1 | grep -o '"message":"[^"]*'; }
    if grep -q '^```toml' "$code.wrong.words"; then
      for part in wrong fix; do
        mv "$code-$part/page.ce" "$code-$part/cesia.toml" && printf 'use std/io\nio.Print(1)\n' > "$code-$part/page.ce"
        mkdir "$code-$part/src"
      done
      # What only cesia do reads, as the tasks, it shows when cesia check doesn't: its first error stops it before a task runs.
      marks "$code-wrong" | grep -q "\"code\":\"$code\"" || (cd "$code-wrong" && cesia do 2>&1) | grep -q "\[$code\]" ||
        echo "$code: cesia check or cesia do with its wrong cesia.toml doesn't give $code"
      marks "$code-fix" | grep -q "\"code\":\"$code\"" && echo "$code: its fixed cesia.toml gives $code too"
      exit
    fi
    if grep -q '^```text' "$code.wrong.words"; then
      echo shown >> shown.txt
    elif grep -q ' fails' "$code.wrong.words"; then
      allow=$(grep -o 'allow=[^ ]*' "$code.wrong.words" | head -1 | cut -c7-)
      (cd "$code-wrong" && cesia run ${allow:+--allow "$allow"} page.ce > ../out.txt 2>&1) && echo "$code: its wrong code runs to its end"
      grep -q "\[$code\]" out.txt || echo "$code: its wrong code doesn't give $code: $(head -1 out.txt)"
    else
      marks "$code-wrong" > out.txt
      other=$(others < out.txt)
      [ -n "$other" ] && echo "$code: its wrong code has another error: $other"
      if echo "$found" | grep -qE 'check|load'; then
        grep -q "\"code\":\"$code\"" out.txt || echo "$code: cesia check of its wrong code doesn't give $code"
      else
        echo shown >> shown.txt
      fi
    fi
    grep -q '^```cesia' "$code.fix.words" || exit
    if grep -q ' norun' "$code.fix.words"; then
      other=$(marks "$code-fix" | grep '"severity":"error"' | head -1 | grep -o '"message":"[^"]*')
      [ -n "$other" ] && echo "$code: its fix has an error: $other"
    else
      allow=$(grep -o 'allow=[^ ]*' "$code.fix.words" | head -1 | cut -c7-)
      (cd "$code-fix" && cesia run ${allow:+--allow "$allow"} page.ce > ../out.txt 2>&1) || echo "$code: its fix doesn't run: $(grep -m1 ': ' out.txt)"
    fi
    marks "$code-fix" | grep -q "\"code\":\"$code\"" && echo "$code: its fix gives $code too"
  )
done
echo "$pages_total pages, $(cat "$pages_tmp/shown.txt" 2> /dev/null | wc -l) shown only"
rm -r "$pages_tmp"
