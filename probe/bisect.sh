#!/bin/sh
# Bench typing and scrolling at several commits, each built as its own app (bundle id
# local.leaf.bench, so its settings never touch your Leaf's). Runs in the background (open -g).
#   [PROJS=lines-50k] sh probe/bisect.sh OUTDIR "opaque clear" commit...
# Writes OUTDIR/<commit>-<project>-<background>.json and prints a summary line for each.
set -u
OUT=$1; BGS=$2; shift 2
mkdir -p "$OUT"
HERE=$(cd "$(dirname "$0")/.." && pwd)
PATCH=/tmp/leaf-bench-phases.patch
cp "$HERE/probe/bench-phases.patch" "$PATCH"
cp "$HERE/probe/summary.py" /tmp/leaf-bench-summary.py
STRESS=/tmp/leaf-bisect-stress
[ -d "$STRESS/lines-50k" ] || python3 "$HERE/scripts/make-stress-projects.py" "$STRESS" > /dev/null
W=/tmp/leaf-bisect-src
[ -d "$W" ] || git clone -q https://github.com/subhophy/leaf.git "$W"
cd "$W" && git fetch -q origin '+refs/heads/*:refs/remotes/origin/*'
export SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
for c in "$@"; do
    git checkout -q --force "$c" && git clean -qfd Sources
    grep -q LeafBenchPhases Sources/Leaf/Bench.swift || git apply "$PATCH" || { echo "$c: patch failed"; continue; }
    swift build -c release --build-system native > "$OUT/$c-build.log" 2>&1 || { echo "$c: build failed (see $c-build.log)"; continue; }
    APP=/tmp/leaf-bisect-app/Leaf.app
    rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
    cp .build/release/Leaf "$APP/Contents/MacOS/Leaf"
    cp -R Resources/Fonts "$APP/Contents/Resources/Fonts"
    /usr/libexec/PlistBuddy -c "Add :CFBundleIdentifier string local.leaf.bench" \
        -c "Add :CFBundleExecutable string Leaf" -c "Add :CFBundleName string LeafBench" \
        -c "Add :CFBundlePackageType string APPL" -c "Add :NSHighResolutionCapable bool true" \
        "$APP/Contents/Info.plist" > /dev/null
    codesign --force --sign - "$APP" > /dev/null 2>&1
    for proj in ${PROJS:-lines-50k paper}; do
        [ -d "$STRESS/$proj" ] || continue          # PROJS=none: build only
        for bg in $BGS; do
            RUN=/tmp/leaf-bisect-run
            rm -rf "$RUN"; cp -R "$STRESS/$proj" "$RUN"
            J="$OUT/$c-$proj-$bg.json"; rm -f "$J"
            open -g -n -W "$APP" --args -LeafOpenProject "$RUN" -LeafTypesetOnOpen YES -LeafBench "$J" \
                -LeafBenchPhases "${PHASES:-scroll_editor,wheel_editor,typing}" -editorLayout split -editorBackground "$bg" &
            P=$!; n=0
            while kill -0 $P 2> /dev/null; do sleep 5; n=$((n + 5)); [ $n -gt 1200 ] && pkill -f leaf-bisect-app && echo "$c $proj $bg: timed out"; done
            python3 /tmp/leaf-bench-summary.py "$c" "$proj" "$bg" "$J"
        done
    done
done
