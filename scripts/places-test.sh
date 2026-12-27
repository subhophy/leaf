#!/bin/sh
# Whether a project reopens where it was left.
#   scripts/places-test.sh <Leaf.app>
# Leaves a long paper scrolled, zoomed and with the caret elsewhere, quits, and reopens it in every view, then
# after others changed the files, then with a PDF shown in the editor's place.
# The app needs a bundle id of its own, so that your Leaf's settings and sign-in are left alone. Its windows
# open behind the others.
set -e
APP=$(cd "$1" && pwd)
WORK=$(mktemp -d /tmp/leaf-places.XXXXXX)
mkdir -p "$WORK/project/.leaf" "$WORK/tmp"
cd "$WORK/project"
{ printf '\\documentclass{article}\n\\begin{document}\n\\input{part}\n'
  for i in $(seq 1 600); do echo "Main line $i of the paper."; [ $((i % 5)) != 0 ] || echo; done
  echo '\end{document}'; } > main.tex
for i in $(seq 1 300); do echo "Part line $i of the paper."; [ $((i % 5)) != 0 ] || echo; done > part.tex
printf '{"kind":"none","engine":"pdflatex","mainFile":"main.tex"}' > .leaf/config.json
printf '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><array><string>%s</string></array></plist>' "$WORK/project" > "$WORK/windows.plist"

run() {   # name, view, leave or look, more arguments
    name=$1 view=$2 how=$3; shift 3
    open -gnW --env TMPDIR="$WORK/tmp" "$APP" --args -LeafWindowsFile "$WORK/windows.plist" -LeafPlaces "$how" -LeafBench "$WORK/$name.json" -editorLayout "$view" "$@"
}
run left split leave
for view in split pdf editor windows; do run "$view" "$view" look; done
{ for i in $(seq 1 40); do echo "New line $i."; done; sed 's/^Main line 200 /Changed line 200 /' main.tex; } > new.tex && mv new.tex main.tex
sed '/^Part line [1-9] /d' part.tex > new.tex && mv new.tex part.tex
run changed split look
run left-windows windows leave
run windows-again windows look
cp .leaf/build/main.pdf figure.pdf
run left-file split leave -LeafPlacesShow figure.pdf
run file split look

/usr/bin/python3 - "$WORK" <<'PY'
import json, sys
bad = 0
def read(name): return json.load(open(f"{sys.argv[1]}/{name}.json"))
def same(a, b):
    if isinstance(a, dict): return isinstance(b, dict) and a.keys() == b.keys() and all(same(a[k], b[k]) for k in a)
    return abs(a - b) <= 2 if isinstance(a, (int, float)) else a == b
def check(then, now, keys):
    global bad
    a, b = read(then), read(now)
    for key in keys.split():
        was = a.get("main" if key == "main_again" else key)
        ok = was is not None and same(was, b.get(key))
        print("ok    " if ok else "FAILED", now, key, "" if ok else f"{was} -> {b.get(key)} {b.get('error', '')}")
        bad += not ok
def part(now):
    global bad
    p = read(now).get("part") or {}
    ok = p.get("top", "").startswith("Part line 101 ") and p.get("caret", "").startswith("Part line 105 ")
    print("ok    " if ok else "FAILED", now, "part", "" if ok else p); bad += not ok
check("left", "split", "open pdf main main_again")
check("left", "pdf", "open pdf")
check("left", "editor", "open main main_again")
check("left", "windows", "open pdf main main_again")
check("left", "changed", "open pdf main main_again")
for run in ["split", "editor", "windows", "changed"]: part(run)
check("left-windows", "windows-again", "open pdf main main_again")
check("left-file", "file", "open shown pdf file")
sys.exit(bool(bad))
PY
echo passed; rm -rf "$WORK"
