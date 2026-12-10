#!/usr/bin/env bash
# The notes of a release, from the messages of the commits since the tag before: tools/notes.sh [FROM [TO]]. feat: goes under
# New, fix: under Fixes, and a ! (feat!: or fix!:) under Breaking, where the message says what to change. The rest is left out.
set -eu
cd "$(dirname "$0")/.."
to=${2:-HEAD}
from=${1:-$(git describe --tags --abbrev=0 --exclude nightly "$to^" 2> /dev/null || true)}
# A release whose version has a section of its own in CHANGELOG.md, "## 1.3.0" or "## 1.3.0 (2026-12-03)", takes that text,
# written by hand; a nightly, the commits. A section with a few lines of its own before its first ### heading gives those
# lines and a link to the whole: the notes stay short, and GitHub takes 125,000 characters at most for them.
tag=$(git describe --tags --exact-match --exclude nightly "$to" 2> /dev/null || true)
own='$0 == "## " v || index($0, "## " v " (") == 1'
if [ -n "$tag" ] && [ -f CHANGELOG.md ] && awk -v v="${tag#v}" "$own"' { f = 1 } END { exit !f }' CHANGELOG.md; then
  section=$(awk -v v="${tag#v}" "$own"' { on = 1; next } on && /^## / { exit } on' CHANGELOG.md)
  lead=$(printf '%s\n' "$section" | awk '/^### / { exit } { print }')
  if printf '%s\n' "$section" | grep -q '^### ' && [ -n "$(printf '%s' "$lead" | tr -d '[:space:]')" ]; then
    printf '%s\n\n' "$lead"
    echo "Everything in $tag, part by part: [CHANGELOG.md](https://github.com/${GITHUB_REPOSITORY:-www-celestial/cesia-lang}/blob/$tag/CHANGELOG.md)."
  else
    printf '%s\n' "$section"
  fi
  exit 0
fi
subjects=$(git log --format=%s "${from:+$from..}$to")
section() { # title, pattern
  lines=$(printf '%s\n' "$subjects" | grep -E "$2" | sed -E 's/^[a-z]+(\([^)]*\))?!?: //' || true)
  if [ -n "$lines" ]; then
    printf '## %s\n\n' "$1"
    printf '%s\n' "$lines" | sed 's/^/- /'
    echo
  fi
}
section Breaking '^[a-z]+(\([^)]*\))?!: '
section New '^feat(\([^)]*\))?: '
section Fixes '^fix(\([^)]*\))?: '
