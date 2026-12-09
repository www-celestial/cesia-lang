# What a package brings: its .ce files and its JavaScript modules, the .js beside them that js.Call names for a page
# compiled to WebAssembly, not its tests nor its other files; a folder of .js alone, as Ceres's web/, is taken by its
# name too.
top=$(mktemp -d)
trap 'rm -rf "$top"' EXIT
export XDG_CACHE_HOME="$top/cache" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 LC_ALL=C
g() { git -C "$1" -c user.name=test -c user.email=test@example.com -c commit.gpgsign=false -c tag.gpgsign=false "${@:2}"; }
file() { mkdir -p "$(dirname "$top/repos/$1")"; printf "$2" > "$top/repos/$1"; }
clean() { sed -e "s|$top|TOP|g" -E -e 's/[0-9a-f]{12}/HASH/g'; }
mkdir -p "$top/repos/ana/paint" && git init -q "$top/repos/ana/paint"
file ana/paint/cesia.toml '[project]\nname = "paint"\n'
file ana/paint/src/brush/brush.ce '(** A brush. *)\nuse std/js\nStroke() = js.Call("../../web/paint.js", "Stroke", [])\n'
file ana/paint/src/brush/brush.test.ce 'isNothing() = true\n'
file ana/paint/src/brush/glue.js 'export const Glue = 1;\n'
file ana/paint/src/brush/notes.txt 'not code\n'
file ana/paint/web/paint.js "import { More } from './more.js';\nexport function Stroke() { return 'stroke ' + More; }\n"
file ana/paint/web/more.js 'export const More = 2;\n'
g "$top/repos/ana/paint" add -A && g "$top/repos/ana/paint" commit -q -m v1.0.0 && g "$top/repos/ana/paint" tag v1.0.0
mkdir -p "$top/p/src" && printf '[project]\nname = "p"\n' > "$top/p/cesia.toml"
cd "$top/p" && cesia pkg add "file://$top/repos/ana/paint@v1.0.0" src/brush web 2>&1 | clean
find deps -type f | sort
grep -o 'deps/[^ ]*\.js' cesia.lock
