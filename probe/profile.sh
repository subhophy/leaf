#!/bin/sh
# Sample Leaf (the test app from bisect.sh, already built for one commit) while the bench types
# into lines-50k: the call tree shows where each keystroke's time goes.
#   sh probe/profile.sh OUT.txt [phase] [background]
set -u
OUT=$1; PHASE=${2:-typing}; BG=${3:-opaque}
APP=/tmp/leaf-bisect-app/Leaf.app
RUN=/tmp/leaf-profile-run
rm -rf "$RUN"; cp -R /tmp/leaf-bisect-stress/lines-50k "$RUN"
open -g -n "$APP" --args -LeafOpenProject "$RUN" -LeafTypesetOnOpen YES -LeafBench /tmp/leaf-profile.json \
    -LeafBenchPhases "$PHASE" -editorLayout split -editorBackground "$BG"
sleep 3
PID=$(pgrep -f leaf-bisect-app/Leaf.app/Contents/MacOS/Leaf | head -1)
n=0
until [ -f "$RUN/.leaf/build/main.pdf" ] || [ $n -gt 600 ]; do sleep 2; n=$((n + 2)); done
sleep 7
sample "$PID" 15 -mayDie -file "$OUT" > /dev/null 2>&1
while kill -0 "$PID" 2> /dev/null; do sleep 2; done
python3 /tmp/leaf-bench-summary.py profile lines-50k "$BG" /tmp/leaf-profile.json
