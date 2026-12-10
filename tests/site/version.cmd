# The header names the version of the project's last release beside its title, from the first heading of CHANGELOG.md
# with a date, "## 0.5.0 (2026-12-10)", an unreleased one above it passed over; without such a heading, the Cesia that
# built the site.
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
export XDG_CACHE_HOME="$t/cache"
p="$t/proj"
mkdir -p "$p/docs/book"
printf '%s\n' '[project]' 'name = "proj"' '' '[site]' 'title = "Proj"' > "$p/cesia.toml"
printf '%s\n' '# Proj' '' 'A page.' > "$p/docs/book/index.md"
header() {
  echo "== $1"
  (cd "$p" && cesia doc --site > /dev/null 2>&1; echo "exit $?")
  grep -o '<a class="home"[^>]*>[^<]*</a><span class="version">[^<]*' "$p/site/index.html" | sed 's/.*">\([^<]*\)<\/a><span class="version">/\1 | /' | sed "s/Cesia [0-9][^ ]*/Cesia VERSION/"
}
printf '%s\n' '# Changes' '' '## 0.5.1 (unreleased)' '' '## 0.5.0 (2026-12-10)' '' '## 0.4.0 (2026-11-02)' > "$p/CHANGELOG.md"
header "a release under an unreleased heading"
printf '%s\n' '# Changes' '' '## 0.1.0 (unreleased)' > "$p/CHANGELOG.md"
header "no release yet"
rm "$p/CHANGELOG.md"
header "no CHANGELOG.md"
