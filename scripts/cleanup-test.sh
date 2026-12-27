#!/bin/sh
# What Code Cleanup deletes, and whether ⌘Z brings all of it back.
#   scripts/cleanup-test.sh <Leaf.app>
# A small paper with unused code in the open file, in another one and in the bibliography.
# The app needs a bundle id of its own, so that your Leaf's settings and sign-in are left alone.
set -e
APP=$(cd "$1" && pwd)
WORK=$(mktemp -d /tmp/leaf-cleanup.XXXXXX)
mkdir -p "$WORK/project/.leaf"
cd "$WORK/project"
cat > main.tex <<'TEX'
\documentclass{article}
\usepackage[a4paper]{geometry}
\usepackage{amsmath}
\usepackage{enumitem}
\usepackage{tikz}
\usepackage{physics}
\input{macros}
\newcommand{\unusedhere}{x}
\newcommand{\usedhere}{y}
\begin{document}
\section{One}\label{unusedlabel}
\begin{align} a \div b &= \usedhere + \usedthere \end{align}
As in \cite{cited}.
\bibliographystyle{plain}
\bibliography{refs}
\end{document}
TEX
cat > macros.tex <<'TEX'
\newcommand{\usedthere}{z}
\newcommand{\unusedthere}{%
  w}
TEX
cat > refs.bib <<'BIB'
@article{cited, author = {A. Author}, title = {One}, journal = {J}, year = 2001}
@article{uncited, author = {B. Author}, title = {Two}, journal = {J}, year = 2002}
BIB
echo "Nothing reads this." > unread.tex
printf '{"kind":"none","engine":"pdflatex","mainFile":"main.tex"}' > .leaf/config.json
cp -R . "$WORK/before"

"$APP/Contents/MacOS/Leaf" -LeafOpenProject "$WORK/project" -LeafCleanup YES -LeafBench "$WORK/out.json" -editorLayout editor >/dev/null 2>&1 &
pid=$!
trap 'kill $pid 2>/dev/null || true' EXIT
wait_for() {
    for i in $(seq 1 240); do [ -e "$1" ] || [ -e "$WORK/out.json" ] || ! kill -0 $pid 2>/dev/null && break; sleep 1; done
    [ -e "$1" ] && ! grep -q '"error"' "$WORK/out.json" 2>/dev/null || { echo "Leaf didn't finish; kept $WORK"; cat "$WORK/out.json" 2>/dev/null; exit 1; }
}
bad=0
fail() { echo "FAILED: $1"; bad=1; }

wait_for "$WORK/out.json.deleted"
for gone in unusedhere enumitem unusedthere '  w}' '{uncited'; do ! grep -qrF -- "$gone" main.tex macros.tex refs.bib || fail "$gone is still there"; done
for kept in usedhere usedthere amsmath tikz physics unusedlabel '{cited'; do grep -qrF -- "$kept" main.tex macros.tex refs.bib || fail "$kept is gone"; done
[ -e unread.tex ] || fail "a file went without being ticked"

touch "$WORK/out.json.undo"; wait_for "$WORK/out.json"
for f in main.tex macros.tex refs.bib unread.tex; do cmp -s "$f" "$WORK/before/$f" || fail "undo didn't bring back $f"; done
for found in "ticked same command unusedhere" "unticked look package tikz" "unticked same label unusedlabel" "unticked same file unread.tex" '"div"'; do
    grep -qF "$found" "$WORK/out.json" || fail "not found: $found"
done

if [ $bad = 0 ]; then echo passed; grep found_s "$WORK/out.json"; rm -rf "$WORK"; else cat "$WORK/out.json"; echo "kept $WORK"; exit 1; fi
