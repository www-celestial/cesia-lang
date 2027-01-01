#!/usr/bin/env bash
# Golden tests: for each name.ce with name.expected, runs cesia from the test's folder
# and compares stdout then stderr (2>&1), followed by an "exit N" line.
# Optional files: name.flags, name.args, name.stdin, name.cmd (full command, replaces "cesia run"). A frame of a trace in
# std/ is compared with N for its line: (std/result.ce:N).
#   tools/golden.sh [--no-spec | --both] [--quick | --slow] FOLDER...
# --no-spec runs the other path of the engine, for the tests that run differently there: not those of a folder with a
# .one-path file, which says why, nor a .cmd that doesn't pass $no_spec on. --both runs each test on the first path, then on
# the other as --no-spec does, in the same job, so that a test's ports never meet. A name.slow file marks a test slow by
# nature (a compiler, git, every core): --quick leaves those out, for the change loop, and --slow runs only them.
# The tests run side by side, the slowest of the last run first, so that none starts last and keeps the others waiting.
# GOLDEN_TRACE=1 names each test as it starts and as it ends: a test that hangs would otherwise leave no trace. GOLDEN_CACHE: below.
set -u
cd "$(dirname "$0")/.."
root=$PWD
cesia="$root/_build/default/src/bin/main.exe"
paths="spec"
pick="all"
while [ $# -gt 0 ]; do
  case "$1" in
    --no-spec) paths="no-spec" ;;
    --both) paths="both" ;;
    --quick) pick="quick" ;;
    --slow) pick="slow" ;;
    *) break ;;
  esac
  shift
done

# The times of each test, kept for each way of running them: the change loop's order is that of its own path.
times="$root/_build/golden-times-$paths"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
# Cesia keeps the packages it loads in the folder of caches: the tests have their own, empty at the start, unless
# GOLDEN_CACHE names one, as to run them again with every package already there.
export XDG_CACHE_HOME="${GOLDEN_CACHE:-$tmp/cache}"

# The time in milliseconds into $ms, from bash itself when it can tell it, without a process.
clock() {
  if [ -n "${EPOCHREALTIME:-}" ]; then
    local t=${EPOCHREALTIME/[.,]/}
    ms=$((t / 1000))
  else
    ms=$(($(date +%s) * 1000))
  fi
}

# A frame of a trace in std/ has N for its line, (std/http.ce:N), in the text of $1, into $norm: a line of std/ moves
# each time a comment above it grows, and a test is about the frame, which names its function. The frames of the test's
# own files keep their lines; a line of 0 or less stays, and fails.
std_lines() {
  local s=$1 re='\((std/[a-z0-9-]+\.ce):[1-9][0-9]*\)'
  norm=""
  while [[ $s =~ $re ]]; do
    norm+="${s%%"${BASH_REMATCH[0]}"*}(${BASH_REMATCH[1]}:N)"
    s=${s#*"${BASH_REMATCH[0]}"}
  done
  norm+=$s
}

# One run of a test on one path: its output in $out, and $out.failed when it differs from the expected one. A test of a
# .ce runs in this job's shell, a .cmd in a shell of its own, since it may change the shell.
run_path() {
  local dir="$1" name="$2" out="$3" no_spec="$4"
  local flags="" args="" input=/dev/null got="" want=""
  [ -f "$dir/$name.flags" ] && read -r flags < "$dir/$name.flags"
  [ -f "$dir/$name.args" ] && read -r args < "$dir/$name.args"
  [ -f "$dir/$name.stdin" ] && input="$root/$dir/$name.stdin"
  if [ -f "$dir/$name.cmd" ]; then
    (
      cd "$dir" || exit 99
      cesia() { "$root/_build/default/src/bin/main.exe" "$@"; }
      # A program that ended may still be writing its cache, from a process of its own (Entries.after): a folder that
      # gets a file while it is removed is removed again.
      rm() { command rm "$@" 2> /dev/null || { sleep 0.5; command rm "$@"; }; }
      # shellcheck disable=SC1090
      source "./$name.cmd" < "$input"
      echo "exit $?"
    ) > "$out" 2>&1
  else
    cd "$root/$dir" || return
    # shellcheck disable=SC2086
    "$cesia" run $no_spec $flags "$name.ce" $args < "$input" > "$out" 2>&1
    echo "exit $?" >> "$out"
    cd "$root" || return
  fi
  # Read whole by bash: no process for a test that passes, and diff for one that doesn't.
  IFS= read -r -d '' got < "$out" || true
  IFS= read -r -d '' want < "$dir/$name.expected" || true
  if [[ $got == *"(std/"* ]]; then
    std_lines "$got"
    got=$norm
    printf '%s' "$got" > "$out"
  fi
  if [ "$got" != "$want" ]; then
    diff -u "$dir/$name.expected" "$out" > "$out.diff"
    echo "$dir/$name $no_spec" > "$out.failed"
  fi
}

# Does this test run differently on the other path? Not in a folder with a .one-path file, and a .cmd only when it passes
# $no_spec on to cesia.
second() {  # folder, name
  local body=""
  [ ! -f "$1/.one-path" ] || return 1
  [ -f "$1/$2.cmd" ] || return 0
  IFS= read -r -d '' body < "$1/$2.cmd" || true
  [[ $body == *no_spec* ]]
}

run_one() {
  local dir="$1" name="$2" out="$3" start ms
  clock
  start=$ms
  case "$paths" in
    spec) run_path "$dir" "$name" "$out.a" "" ;;
    no-spec) run_path "$dir" "$name" "$out.b" "--no-spec" ;;
    both)
      run_path "$dir" "$name" "$out.a" ""
      if second "$dir" "$name"; then run_path "$dir" "$name" "$out.b" "--no-spec"; fi
      ;;
  esac
  clock
  echo "$((ms - start)) $dir/$name" > "$out.time"
  [ -z "${GOLDEN_TRACE:-}" ] || echo "golden: $dir/$name ended"
}

# Every test to run, the slowest of the last run first.
for dir in "$@"; do
  dir=${dir%/}
  [ -d "$dir" ] || continue
  for expected in "$dir"/*.expected; do
    [ -f "$expected" ] || continue
    name=${expected##*/}
    name=${name%.expected}
    slow=no
    [ -f "$dir/$name.slow" ] && slow=yes
    if [ "$pick" = quick ] && [ "$slow" = yes ]; then continue; fi
    if [ "$pick" = slow ] && [ "$slow" = no ]; then continue; fi
    if [ "$paths" = no-spec ] && ! second "$dir" "$name"; then continue; fi
    echo "$dir $name"
  done
done > "$tmp/names"
# shellcheck disable=SC2016
awk 'FILENAME == ARGV[1] { ms[$2] = $1; next } { print (($1 "/" $2) in ms ? ms[$1 "/" $2] : 0), $1, $2 }' \
  <(cat "$times" 2> /dev/null) "$tmp/names" | sort -rn > "$tmp/list"

# Many tests wait, on the network or on a clock: a half more jobs than cores fills those gaps. GOLDEN_JOBS sets the number.
max_jobs=${GOLDEN_JOBS:-$(($(getconf _NPROCESSORS_ONLN) * 3 / 2))}
running=0
total=0
while read -r _ dir name; do
  total=$((total + 1))
  [ -z "${GOLDEN_TRACE:-}" ] || echo "golden: $dir/$name"
  run_one "$dir" "$name" "$tmp/$total" &
  running=$((running + 1))
  if [ "$running" -ge "$max_jobs" ]; then
    # macOS has bash 3.2, which has no wait -n: there, the tests go by batches.
    if wait -n 2> /dev/null; then
      running=$((running - 1))
    else
      wait
      running=0
    fi
  fi
done < "$tmp/list"
wait

failed=0
runs=0
spec_runs=0
no_spec_runs=0
for ((i = 1; i <= total; i++)); do
  for part in a b; do
    [ -f "$tmp/$i.$part" ] || continue
    runs=$((runs + 1))
    if [ "$part" = a ]; then spec_runs=$((spec_runs + 1)); else no_spec_runs=$((no_spec_runs + 1)); fi
    if [ -f "$tmp/$i.$part.failed" ]; then
      echo "golden: FAILED $(cat "$tmp/$i.$part.failed")"
      cat "$tmp/$i.$part.diff"
      failed=$((failed + 1))
    fi
  done
done
# The times of this run, and those of the tests it didn't run.
if [ -d "$root/_build" ] && [ "$total" -gt 0 ]; then
  cat "$tmp"/*.time > "$tmp/new-times"
  awk 'FILENAME == ARGV[1] { seen[$2] = 1; print; next } !($2 in seen)' "$tmp/new-times" <(cat "$times" 2> /dev/null) > "$tmp/all-times"
  cp "$tmp/all-times" "$times"
fi

case "$paths" in
  spec) echo "golden: $((runs - failed))/$runs" ;;
  no-spec) echo "golden: $((runs - failed))/$runs --no-spec" ;;
  both) echo "golden: $((runs - failed))/$runs ($spec_runs, and $no_spec_runs --no-spec)" ;;
esac
[ "$failed" -eq 0 ]
