#!/bin/sh
# What Check Bibliography mends and Write Out Bibliography writes, and whether ⌘Z brings the files back.
#   scripts/references-test.sh <Leaf.app> [pdflatex|xelatex|lualatex]
# The app needs a bundle id of its own, so that your Leaf's settings and sign-in are left alone.
set -e
APP=$(cd "$1" && pwd)
ENGINE=${2:-pdflatex}
WORK=$(mktemp -d /tmp/leaf-references.XXXXXX)
mkdir -p "$WORK/project/.leaf"
cd "$WORK/project"
cat > main.tex <<'TEX'
\documentclass{article}
\begin{document}
As in \cite{names,capitals,link,formula,volume}.
\bibliographystyle{abbrv}
\bibliography{refs}
\end{document}
TEX
cat > refs.bib <<'BIB'
@article{names, author = {Jane Doe, Richard Roe, Anna Smith}, title = {One}, journal = {J. Things}, volume = 1, pages = {1--9}, year = 2001}
@article{capitals, author = {Doe, Jane}, title = {The Dirac operator on a small lattice}, journal = {J. Things}, volume = 2, pages = {1--9}, year = 2002}
@article{link, author = {Roe, Richard}, title = {Two}, journal = {J. Things}, volume = {vol. 3}, pages = {1--9}, year = 2003}
@article{formula, author = {Smith, Anna}, title = {Decay of $x$ and y^2 on lattices}, journal = {J. Things}, volume = 4, pages = {1--9}, year = 2004}
@article{volume, author = {Smith, Anna and others}, title = {Three}, journal = {J. Things}, volume = 5, pages = {1--9}, year = 2005}
BIB
printf '{"kind":"none","engine":"%s","mainFile":"main.tex"}' "$ENGINE" > .leaf/config.json
cp -R . "$WORK/before"

"$APP/Contents/MacOS/Leaf" -LeafOpenProject "$WORK/project" -LeafTypesetOnOpen YES -LeafReferences YES -LeafBench "$WORK/out.json" -editorLayout editor >/dev/null 2>&1 &
pid=$!
trap 'kill $pid 2>/dev/null || true' EXIT
bad=0
fail() { echo "FAILED: $1"; bad=1; }
step() {
    touch "$WORK/out.json.$1"
    for i in $(seq 1 300); do [ -e "$WORK/out.json.$1.done" ] || [ -e "$WORK/out.json" ] || ! kill -0 $pid 2>/dev/null && break; sleep 1; done
    [ -e "$WORK/out.json.$1.done" ] || { echo "Leaf didn't finish “$1”; kept $WORK"; cat "$WORK/out.json" 2>/dev/null; exit 1; }
}
same() { for f in main.tex refs.bib; do cmp -s "$f" "$1/$f" || fail "$f isn't back after $2"; done; }

step mend
for new in 'Jane Doe and Richard Roe and Anna Smith' '{Dirac}' '{3}' '$y^{2}$'; do grep -qF -- "$new" refs.bib || fail "not mended: $new"; done
cp -R . "$WORK/mended"
step unmend; same "$WORK/before" "undoing the fixes from another file"
step remend; same "$WORK/mended" "redoing them"
step write
grep -qF '\bibitem{names}' main.tex || fail "nothing was written out"
! grep -q '^[^%]*\\bibliography{' main.tex || fail "the document still reads the .bib file"
step unwrite; same "$WORK/mended" "undoing the writing out"
step unremend; same "$WORK/before" "undoing the fixes"
for i in $(seq 1 60); do [ -e "$WORK/out.json" ] && break; sleep 1; done
grep -q 'errors_written_out' "$WORK/out.json" && ! grep -q '"error" ' "$WORK/out.json" || fail "Leaf reported an error"

if [ $bad = 0 ]; then echo passed; rm -rf "$WORK"; else cat "$WORK/out.json"; echo "kept $WORK"; exit 1; fi
