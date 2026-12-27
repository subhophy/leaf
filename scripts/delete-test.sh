#!/bin/sh
# What Leaf deletes, moves and renames in the online copy, and what it must not.
#   scripts/delete-test.sh <Leaf.app>
# A mirror folder stands in for Overleaf. Files deleted in Leaf go from it, with a folder that is left
# empty; one that is merely missing here comes back; one deleted while the mirror is away goes once it is
# back, unless someone changed it there meanwhile (then Leaf asks) or it is here again. Files renamed in
# Leaf have only their new names on both sides, with what was written there meanwhile.
# The app needs a bundle id of its own, so that your Leaf's settings and sign-in are left alone.
set -e
APP=$(cd "$1" && pwd)
WORK=$(mktemp -d /tmp/leaf-delete.XXXXXX)
mkdir -p "$WORK/project/.leaf" "$WORK/project/old/deep" "$WORK/project/shared"
cd "$WORK/project"
printf '\\documentclass{article}\n\\begin{document}\nText.\n\\end{document}\n' > main.tex
for f in going missing edited back late old/a old/deep/b shared/mine; do echo "% $f" > "$f.tex"; done
cp -R "$WORK/project" "$WORK/mirror"; rm -rf "$WORK/mirror/.leaf"
printf '{"kind":"folder","engine":"pdflatex","mainFile":"main.tex","mirrorFolder":"%s"}' "$WORK/mirror" > .leaf/config.json

leaf() {   # paths to delete, or old:new to move
    rm -f "$WORK/out.json"
    "$APP/Contents/MacOS/Leaf" -LeafOpenProject "$WORK/project" -LeafDelete "$1" -LeafBench "$WORK/out.json" -editorLayout editor >/dev/null 2>&1 &
    pid=$!
    for i in $(seq 1 60); do [ -e "$WORK/out.json" ] || ! kill -0 $pid 2>/dev/null && break; sleep 1; done
    sleep 2; kill $pid 2>/dev/null || true; wait $pid 2>/dev/null || true
    [ -e "$WORK/out.json" ] && ! grep -q '"error"' "$WORK/out.json" || { echo "Leaf didn't finish; kept $WORK"; exit 1; }
}
bad=0
gone() { for d in project mirror; do [ ! -e "$WORK/$d/$1" ] || { echo "FAILED: $1 is still in the $d"; bad=1; }; done; }
both() { cmp -s "$WORK/project/$1" "$WORK/mirror/$1" || { echo "FAILED: $1 isn't the same on both sides"; bad=1; }; }

leaf ","                                                    # both sides agree
rm missing.tex; echo "% theirs" > "$WORK/mirror/shared/theirs.tex"
leaf "going.tex,old,shared/mine.tex"
gone going.tex; gone old; gone shared/mine.tex; both missing.tex; both shared/theirs.tex; both main.tex

mv "$WORK/mirror" "$WORK/away"; leaf "late.tex,edited.tex,back.tex"
[ -e "$WORK/away/late.tex" ] && [ -e .leaf/deletions.json ] || { echo "FAILED: the deletion didn't wait"; bad=1; }
echo "% edited there" > "$WORK/away/edited.tex"; echo "% here again" > back.tex
mv "$WORK/away" "$WORK/mirror"; leaf ","
gone late.tex; both back.tex; both main.tex
grep -q "edited there" "$WORK/mirror/edited.tex" && grep -q edited.tex "$WORK/out.json" && [ ! -e edited.tex ] || { echo "FAILED: Leaf didn't ask about the edited file"; bad=1; }
[ ! -e .leaf/deletions.json ] || { echo "FAILED: a deletion is still waiting"; bad=1; }

mkdir -p names/part "$WORK/mirror/names/part"
for f in one case part/two; do echo "% $f" > "names/$f.tex"; done
leaf ","
leaf "names/one.tex:names/first.tex,names/case.tex:names/Case.tex,names/part:names/chapter"
for d in project mirror; do
    names=$(LC_ALL=C ls "$WORK/$d/names" | tr '\n' ' ')
    [ "$names" = "Case.tex chapter first.tex " ] || { echo "FAILED: names in the $d: $names"; bad=1; }
done
both names/first.tex; both names/chapter/two.tex
mv "$WORK/mirror" "$WORK/away"; leaf "names/first.tex:names/last.tex"
echo "% written there" > "$WORK/away/names/first.tex"
mv "$WORK/away" "$WORK/mirror"; leaf ","
gone names/first.tex; both names/last.tex; both main.tex
grep -q "written there" names/last.tex && [ ! -e .leaf/moves.json ] || { echo "FAILED: what was written under the old name is missing"; bad=1; }

if [ $bad = 0 ]; then echo passed; rm -rf "$WORK"; else cat .leaf/sync.log; echo "kept $WORK"; exit 1; fi
