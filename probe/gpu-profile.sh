#!/bin/sh
# Sample the bench app built by gpu-run.sh while the bench runs one phase on a project: the call
# tree (all threads) shows where the time goes.
#   sh probe/gpu-profile.sh OUTDIR phase [project] [background] [seconds]
set -u
OUT=$1; PHASE=$2; PROJ=${3:-paper}; BG=${4:-opaque}; SECS=${5:-6}
mkdir -p "$OUT"
APP=/tmp/leaf-gpu-app/Leaf.app
RUN=/tmp/leaf-gpu-profile-run
rm -rf "$RUN"; cp -R "/tmp/leaf-bisect-stress/$PROJ" "$RUN"
J="$OUT/profile-$PHASE-$PROJ-$BG.json"; rm -f "$J"
open -g -n "$APP" --args -LeafOpenProject "$RUN" -LeafTypesetOnOpen YES -LeafBench "$J" \
    -LeafBenchPhases "$PHASE" -editorLayout split -editorBackground "$BG"
sleep 3
PID=$(pgrep -f leaf-gpu-app/Leaf.app/Contents/MacOS/Leaf | head -1)
n=0
until [ -f "$RUN/.leaf/build/main.pdf" ] || [ $n -gt 600 ]; do sleep 1; n=$((n + 1)); done
sleep 5                                         # the bench waits 4 s after the PDF shows
sample "$PID" "$SECS" -mayDie -file "$OUT/profile-$PHASE-$PROJ-$BG.txt" > /dev/null 2>&1
while kill -0 "$PID" 2> /dev/null; do sleep 2; done
python3 /tmp/leaf-gpu-summary.py "$PROJ" "$BG" "$J"
