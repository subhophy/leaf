#!/bin/bash
# Probe run on the Mac: builds main+probe and fix+probe in a scratch clone, runs each on a scratch copy.
set -e
W=/tmp/leaf-rule-probe; rm -rf $W; mkdir -p $W
git clone -q https://github.com/subhophy/leaf.git $W/src
cd $W/src
for b in claude/rule-probe-main claude/rule-probe-fix; do
  git fetch -q origin $b && git checkout -q -B probe FETCH_HEAD
  SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk swift build --build-system native -c release 2>&1 | grep -E "error|warning: unre|Compiling|Build" | tail -5
  rm -rf $W/doc; mkdir -p $W/doc; cp scripts/rule-probe-doc.tex $W/doc/main.tex
  n=${b##*-}
  .build/release/Leaf -LeafOpenProject $W/doc -LeafRuleProbe $W/result-$n.json -editorSectionLines YES -editorLayout split &
  pid=$!; for i in $(seq 1 60); do [ -f $W/result-$n.json ] && break; sleep 1; done; kill $pid 2>/dev/null || true
  echo "== $n"; cat $W/result-$n.json 2>/dev/null | head -40 || echo "no result"
done
