#!/bin/sh
# Build the probe branch and run the inline-suggestion probe on a copy of the stress paper.
set -e
D=/tmp/leaf-predict
cd $D && rm -rf app && git clone -q --branch claude/predict-probe https://github.com/subhophy/leaf.git app && cd app
SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk SWIFT_BUILD_FLAGS="--build-system native" ./scripts/make-app.sh > $D/build.log 2>&1 || { tail -40 $D/build.log; exit 1; }
rm -rf $D/paper && cp -R $D/stress/paper $D/paper && rm -rf $D/shots
# A few figures with images (skipped by TeX, read by Leaf), so \includegraphics has a usual form to suggest.
python3 - $D/paper/main.tex <<'PY'
import sys; p=sys.argv[1]; s=open(p).read()
figs="".join("\\begin{figure}[htbp]\n  \\centering\n  \\includegraphics[width=0.8\\linewidth]{figures/plot%d}\n\\end{figure}\n" % i for i in range(4))
open(p,"w").write(s.replace("\\end{document}", "\\iffalse\n" + figs + "\\fi\n\\end{document}"))
PY
open -g -n $D/app/build/Leaf.app --args -LeafOpenProject $D/paper -LeafTypesetOnOpen YES -LeafBench $D/probe.json \
  -LeafSuggestProbe $D/shots -editorLayout split -editorBackground opaque -editorTheme light
for i in $(seq 1 180); do [ -f $D/shots/log.txt ] && break; sleep 1; done
sleep 2; cat $D/shots/log.txt; ls $D/shots
