#!/bin/sh
# Several copies of Leaf working in one project folder at once must lose nothing.
#   scripts/share-test.sh <first.app> <second.app> [seconds] [kill]
# Two copies type into the same file while both sync it with a mirror folder that answers slowly,
# as Overleaf does; then every line either typed must be in both editors, the file and the mirror
# exactly once. `kill` also kills the first copy in the middle of a sync and starts it again.
# The apps need bundle ids of their own, so that your Leaf's settings and sign-in are left alone.
set -e
SECONDS_EACH=${3:-60}
WORK=$(mktemp -d /tmp/leaf-share.XXXXXX)
mkdir -p "$WORK/project/.leaf" "$WORK/mirror"
{ printf '\\documentclass{article}\n\\begin{document}\n'
  for i in 1 2 3 4 5 6 7 8 9; do echo "Paragraph $i."; echo; done
  printf '%% begin A\n\nBetween the two.\n\n%% begin B\n\n'
  for i in 1 2 3 4 5 6 7 8 9; do echo "Paragraph 1$i."; echo; done
  printf '\\end{document}\n'; } > "$WORK/project/main.tex"
cp "$WORK/project/main.tex" "$WORK/mirror/main.tex"
printf '{"kind":"folder","engine":"pdflatex","mainFile":"main.tex","mirrorFolder":"%s"}' "$WORK/mirror" > "$WORK/project/.leaf/config.json"

run() {   # app, name, seconds, result file
    "$1/Contents/MacOS/Leaf" -LeafOpenProject "$WORK/project" -LeafShare "$2" -LeafShareSeconds "$3" \
        -LeafBench "$WORK/$4.json" -LeafFolderLatency 2 -editorLayout editor >/dev/null 2>&1 &
}
run "$1" A "$SECONDS_EACH" A; FIRST=$!
run "$2" B "$SECONDS_EACH" B; SECOND=$!
KILLED=0
if [ "${4:-}" = kill ]; then
    # Overleaf's answer to an upload takes 2 s here: the mirror changes only at its end, so kill
    # the first copy as soon as the mirror holds one of its lines.
    for i in $(seq 1 400); do grep -q '% A-' "$WORK/mirror/main.tex" && break; sleep 0.1; done
    kill -9 $FIRST; KILLED=1
fi
wait $FIRST 2>/dev/null || true; wait $SECOND || true
/usr/bin/python3 - "$WORK" $KILLED <<'PY' || { echo "kept $WORK"; exit 1; }
import collections, json, os, re, sys
work, killed = sys.argv[1], sys.argv[2] == "1"
runs = {n: json.load(open(f"{work}/{n}.json")) for n in "AB" if os.path.exists(f"{work}/{n}.json")}
places = {"file": open(f"{work}/project/main.tex").read(), "mirror": open(f"{work}/mirror/main.tex").read()}
places.update({f"editor {n}": r.get("text", "") for n, r in runs.items()})
print({n: {k: v for k, v in r.items() if k != "text"} for n, r in runs.items()})
bad = 0
for n, r in runs.items():
    want = {f"% {n}-{i}." for i in range(1, r.get("typed", 0) + 1)}
    for where, text in places.items():
        lines = collections.Counter(re.findall(rf"^% {n}-\d+\.$", text, re.M))
        lost, twice = sorted(want - set(lines)), [l for l, c in lines.items() if c > 1]
        print(f"{n} in {where}: {len(want) - len(lost)} of {len(want)}", f"LOST {lost[:6]}" if lost else "", f"TWICE {twice}" if twice else "")
        bad += len(lost) + len(twice)
same = len(set(places.values())) == 1
print("all copies the same:", same)
conflicts = os.path.exists(f"{work}/project/.leaf/conflicts.json")
print("conflicts asked about:", conflicts)
sys.exit(bool(bad) or not same or conflicts or not runs or any("error" in r for r in runs.values()))
PY
echo "passed"; rm -rf "$WORK"
