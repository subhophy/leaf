#!/bin/bash
# PROBE ONLY: answers ResidueProbe's capture requests in $1 until it writes "finished".
dir="$1"
while [ ! -e "$dir/finished" ]; do
  for r in "$dir"/cap-*.req; do
    [ -e "$r" ] || continue
    b="${r%.req}"
    [ -e "$b.done" ] && continue
    screencapture -x -o -l"$(cat "$r")" "$b.png"
    touch "$b.done"
  done
  sleep 0.05
done
