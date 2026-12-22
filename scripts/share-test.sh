#!/bin/sh
# Several copies of Leaf working in one project folder at once must lose nothing.
#   scripts/share-test.sh <first.app> <second.app> [seconds] [offline|kill|overlap|arrived|same|coauthor]
# Two copies type into the same file while both sync it with a mirror folder that answers slowly,
# as Overleaf does; then every line either typed must be in both editors, the file and the mirror
# exactly once. `offline` takes the mirror away for a third of the time; `kill` kills the first copy
# in the middle of an upload, after which the second must send what the first had saved.
# `overlap` puts another program in the second copy's place, which writes on the very lines the first
# one types on: Leaf must ask, and here gets the answer to keep its own. `arrived` starts from what a
# quit leaves right after an upload arrived and before Leaf noted it, with an edit made since: that
# is no conflict. `same` starts from one line changed both here and in the mirror: Leaf must ask, and
# leave the mirror as it is till then. `coauthor` puts someone who edits the mirror itself in the
# second copy's place, now and then and right before every other upload: Leaf must notice what
# changed there between its reading and its sending, and keep it without asking.
# The apps need bundle ids of their own, so that your Leaf's settings and sign-in are left alone.
set -e
SECONDS_EACH=${3:-60}
WORK=$(mktemp -d /tmp/leaf-share.XXXXXX)
mkdir -p "$WORK/project/.leaf" "$WORK/mirror"
{ printf '\\documentclass{article}\n\\begin{document}\n'
  for i in 1 2 3 4 5 6 7 8 9; do echo "Paragraph $i."; echo; done
  printf '%% begin A\n\nBetween the two.\n\n%% begin B\n\n'
  for i in 1 2 3 4 5 6 7 8 9; do echo "Paragraph 1$i."; echo; done
  printf '\\end{document}\n'; } > "$WORK/project/main.tex"
cp "$WORK/project/main.tex" "$WORK/mirror/main.tex"
printf '{"kind":"folder","engine":"pdflatex","mainFile":"main.tex","mirrorFolder":"%s"}' "$WORK/mirror" > "$WORK/project/.leaf/config.json"

case "${4:-}" in arrived|same)
    /usr/bin/python3 - "$WORK" "$4" <<'PY'
import hashlib, json, os, sys
work, mode = sys.argv[1:]; main = f"{work}/project/main.tex"
start = open(main, "rb").read()
sent = start.replace(b"Between the two.", b"Between the two, sent.")
open(f"{work}/mirror/main.tex", "wb").write(sent)
open(main, "wb").write(sent.replace(b"sent.", b"sent and edited." if mode == "arrived" else b"written here."))
if mode == "same":
    os.mkdir(f"{work}/project/.leaf/base")
    open(f"{work}/project/.leaf/base/main.tex", "wb").write(start)
for name, data in [("base", start), ("sending", sent)][:2 if mode == "arrived" else 1]:
    json.dump({"main.tex": hashlib.sha256(data).hexdigest()}, open(f"{work}/project/.leaf/{name}.json", "w"))
PY
esac

run() {   # app, name
    "$1/Contents/MacOS/Leaf" -LeafOpenProject "$WORK/project" -LeafShare "$2" -LeafShareSeconds "$SECONDS_EACH" \
        -LeafBench "$WORK/$2.json" -LeafFolderLatency 2 -editorLayout editor >/dev/null 2>&1 &
}
run "$1" A; FIRST=$!
if [ "${4:-}" = overlap ]; then
    /usr/bin/python3 - "$WORK/project" $((SECONDS_EACH - 10)) <<'PY' &
import fcntl, os, sys, time
root, end, n = sys.argv[1], time.time() + float(sys.argv[2]), 0
while time.time() < end:
    time.sleep(7); n += 1
    with open(f"{root}/.leaf/files.lock", "a") as lock:          # not between Leaf's own reading and writing
        fcntl.flock(lock, fcntl.LOCK_EX)
        text = open(f"{root}/main.tex", encoding="utf-8").read()
        with open(f"{root}/.other", "w", encoding="utf-8") as f: f.write(text.replace("% begin A\n", f"% begin A\n% X-{n}.\n"))
        os.replace(f"{root}/.other", f"{root}/main.tex")
PY
elif [ "${4:-}" = coauthor ]; then
    /usr/bin/python3 - "$WORK" $((SECONDS_EACH - 20)) <<'PY' &
import json, os, sys, time
work, start = sys.argv[1], time.time()
def note(name):
    try: return json.load(open(f"{work}/project/.leaf/{name}.json")).get("main.tex")
    except (OSError, ValueError): return None
while not note("base") and time.time() < start + 60: time.sleep(0.05)   # both sides agree first
end, last, n, sends, sent = time.time() + float(sys.argv[2]), time.time(), 0, 0, None
def edit():
    global last, n
    last, n = time.time(), n + 1
    text = open(f"{work}/mirror/main.tex", encoding="utf-8").read()
    with open(f"{work}/coauthor.tex", "w", encoding="utf-8") as f: f.write(text.replace("% begin B\n", f"% begin B\n% X-{n}.\n"))
    os.replace(f"{work}/coauthor.tex", f"{work}/mirror/main.tex")
while time.time() < end:
    time.sleep(0.05)
    sending = note("sending")
    if sending and sending != sent:                             # Leaf has read, and is about to send
        sent, sends = sending, sends + 1
        if sends % 2: edit()
    elif time.time() > last + 9: edit()
open(f"{work}/coauthor.count", "w").write(str(n))
PY
else run "$2" B; fi
SECOND=$!
case "${4:-}" in
offline)
    sleep $((SECONDS_EACH / 3)); mv "$WORK/mirror" "$WORK/away"
    sleep $((SECONDS_EACH / 3)); mv "$WORK/away" "$WORK/mirror" ;;
kill)
    # The first copy to send lists the file first; the second one's sends are let pass.
    for i in $(seq 1 $((SECONDS_EACH * 20))); do
        grep -q '^% A-' "$WORK/project/main.tex" || { sleep 0.05; continue; }
        [ -e "$WORK/project/.leaf/sending.json" ] && lsof -p $FIRST 2>/dev/null | grep -q sync.lock && break; sleep 0.05
    done
    kill -9 $FIRST
    [ -e "$WORK/project/.leaf/sending.json" ] || { kill $SECOND; echo "no upload to interrupt; kept $WORK"; exit 1; }
    cp "$WORK/project/main.tex" "$WORK/at-kill.tex" ;;
esac
# Each copy quits once its results are written; one that asks about a conflict stays, so end it.
finish() {   # process, results
    while kill -0 "$1" 2>/dev/null && [ ! -e "$2" ]; do sleep 1; done
    sleep 3; kill "$1" 2>/dev/null || true; wait "$1" 2>/dev/null || true
}
finish $FIRST "$WORK/A.json"
case "${4:-}" in overlap|coauthor) wait $SECOND || true ;; *) finish $SECOND "$WORK/B.json" ;; esac
/usr/bin/python3 - "$WORK" "${4:-}" <<'PY' || { echo "FAILED; kept $WORK"; exit 1; }
import collections, json, os, re, sys
work, mode = sys.argv[1], sys.argv[2]
def read(name): return open(f"{work}/{name}", encoding="utf-8").read()
runs = {n: json.loads(read(n + ".json")) for n in "AB" if os.path.exists(f"{work}/{n}.json")}
places = {"file": read("project/main.tex"), "mirror": read("mirror/main.tex")}
places.update({f"editor {n}": r.get("text", "") for n, r in runs.items()})
print({n: {k: v for k, v in r.items() if k != "text"} for n, r in runs.items()})
want = {n: {f"% {n}-{i}." for i in range(1, r.get("typed", 0) + 1)} for n, r in runs.items()}
if os.path.exists(f"{work}/at-kill.tex"):
    want["A"] = set(re.findall(r"^% A-\d+\.$", read("at-kill.tex"), re.M))
if mode == "coauthor": want["X"] = {f"% X-{i}." for i in range(1, int(read("coauthor.count")) + 1)}
asked = sum(r.get("answered", 0) for r in runs.values())
bad = 0 if want.get("A") and (asked if mode == "overlap" else want.get("X" if mode == "coauthor" else "B") and not asked) else 1
conflicts = os.path.exists(f"{work}/project/.leaf/conflicts.json")
if mode == "same":
    theirs = places.pop("mirror")                               # waits, as it was, for the answer
    if not conflicts or "Between the two, sent." not in theirs or "% A-" in theirs: print("Leaf did NOT ask, or changed the mirror"); bad += 1
    if not all("Between the two, written here." in text for text in places.values()): print("the edit made here is LOST"); bad += 1
for n, lines in want.items():
    for where, text in places.items():
        got = collections.Counter(re.findall(rf"^% {n}-\d+\.$", text, re.M))
        lost, twice = sorted(lines - set(got)), [l for l, c in got.items() if c > 1]
        print(f"{n} in {where}: {len(lines) - len(lost)} of {len(lines)}", f"LOST {lost[:6]}" if lost else "", f"TWICE {twice}" if twice else "")
        bad += len(lost) + len(twice)
same = len(set(places.values())) == 1
if mode == "arrived" and not all("sent and edited." in text for text in places.values()):
    print("the edit made since the upload is LOST"); bad += 1
log = read("project/.leaf/sync.log") if os.path.exists(f"{work}/project/.leaf/sync.log") else ""
merged = log.count("merged main.tex just before sending")
if mode == "coauthor" and not merged: print("no edit fell between a reading and a sending: run it longer"); bad += 1
print("all copies the same:", same, "| conflicts:", conflicts, "| uploads:", log.count("uploaded main.tex"),
      "| offline syncs:", log.count("offline:"), "| merged just before sending:", merged, "| held back:", log.count("held back main.tex"))
sys.exit(bool(bad) or not same or conflicts != (mode == "same") or any("error" in r or r.get("typeset_errors") or not r.get("pdf") for r in runs.values()))
PY
echo "passed"; rm -rf "$WORK"
