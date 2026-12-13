#!/bin/sh
# GPU/drawing baseline: builds one commit as its own app (bundle id local.leaf.bench, so its
# settings never touch your Leaf's), runs the bench in the background (open -g) on neutral
# stress projects and prints a summary per run.
#   [PROJS="paper lines-10k lines-50k"] [BGS="opaque clear"] sh probe/gpu-run.sh OUTDIR COMMIT
set -u
OUT=$1; C=$2
mkdir -p "$OUT"
HERE=$(cd "$(dirname "$0")/.." && pwd)
cp "$HERE/probe/gpu-summary.py" /tmp/leaf-gpu-summary.py
STRESS=/tmp/leaf-bisect-stress
[ -d "$STRESS/lines-50k" ] || python3 "$HERE/scripts/make-stress-projects.py" "$STRESS" > /dev/null
W=/tmp/leaf-gpu-src
[ -d "$W" ] || git clone -q https://github.com/subhophy/leaf.git "$W"
cd "$W" && git fetch -q origin '+refs/heads/*:refs/remotes/origin/*'
export SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
git checkout -q --force "$C" && git clean -qfd Sources
C=$(git rev-parse --short HEAD)                 # file names: a branch name may hold a slash
swift build -c release --build-system native > "$OUT/$C-build.log" 2>&1 || { echo "$C: build failed (see $OUT/$C-build.log)"; exit 1; }
APP=/tmp/leaf-gpu-app/Leaf.app
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Leaf "$APP/Contents/MacOS/Leaf"
cp -R Resources/Fonts "$APP/Contents/Resources/Fonts"
/usr/libexec/PlistBuddy -c "Add :CFBundleIdentifier string local.leaf.bench" \
    -c "Add :CFBundleExecutable string Leaf" -c "Add :CFBundleName string LeafBench" \
    -c "Add :CFBundlePackageType string APPL" -c "Add :NSHighResolutionCapable bool true" \
    "$APP/Contents/Info.plist" > /dev/null
codesign --force --sign - "$APP" > /dev/null 2>&1
[ "${PROJS:-}" = none ] && { echo "$C: built"; exit 0; }
for proj in ${PROJS:-paper lines-10k lines-50k}; do
    [ -d "$STRESS/$proj" ] || { echo "no project $proj"; continue; }
    for bg in ${BGS:-opaque clear}; do
        RUN=/tmp/leaf-gpu-run
        rm -rf "$RUN"; cp -R "$STRESS/$proj" "$RUN"
        J="$OUT/$C-$proj-$bg.json"; rm -f "$J"
        open -g -n -W "$APP" --args -LeafOpenProject "$RUN" -LeafTypesetOnOpen YES -LeafBench "$J" \
            -LeafBenchPhases "${PHASES:-idle,raster,scroll_editor,scroll_pdf,wheel_editor,wheel_pdf,divider,typing,interactions}" \
            -editorLayout split -editorBackground "$bg" &
        P=$!; n=0
        while kill -0 $P 2> /dev/null; do sleep 5; n=$((n + 5)); [ $n -gt 1200 ] && pkill -f leaf-gpu-app && echo "$proj $bg: timed out"; done
        python3 /tmp/leaf-gpu-summary.py "$proj" "$bg" "$J"
    done
done
