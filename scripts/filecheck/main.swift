// Checks what Leaf does to the files in a project folder (saving, scanning, discarding), what it takes for Overleaf,
// and how it fits several people's changes to one text together.
//   swiftc -o /tmp/filecheck scripts/filecheck/main.swift Sources/Leaf/TeX/TeXText.swift Sources/Leaf/TeX/TextAnchor.swift Sources/Leaf/TeX/TeXAtoms.swift Sources/Leaf/TeX/RareCharacters.swift Sources/Leaf/App/FileNode.swift Sources/Leaf/Sync/FileLock.swift Sources/Leaf/Sync/OverleafSession.swift Sources/Leaf/Sync/Snapshot.swift Sources/Leaf/App/Arrival.swift Sources/Leaf/App/FileMoves.swift Sources/Leaf/Sync/TextMerge.swift Sources/Leaf/Live/TextOp.swift Sources/Leaf/Live/TrackedRanges.swift Sources/Leaf/Live/LiveText.swift Sources/Leaf/Live/HistoryText.swift Sources/Leaf/Sync/OverleafDoc.swift Sources/Leaf/Sync/ProjectHistory.swift Sources/Leaf/Live/EditHistory.swift && /tmp/filecheck
import Foundation

let fm = FileManager.default
let root = fm.scratchFolder("filecheck")
defer { try? fm.removeItem(at: root) }
var failures = 0
func check(_ what: String, _ ok: Bool) { print(ok ? "ok    " : "FAILED", what); if !ok { failures += 1 } }
func at(_ path: String) -> URL { root.appendingPathComponent(path) }
func put(_ path: String, _ data: Data = Data("x".utf8)) { try! data.write(creatingFolderTo: at(path)) }
func bytes(_ path: String) -> Data? { try? Data(contentsOf: at(path)) }
func hiddenInFinder(_ path: String) -> Bool {
    (try? URL(fileURLWithPath: at(path).path).resourceValues(forKeys: [.isHiddenKey]))?.isHidden == true
}

// Encodings: Latin-1 stays, UTF-8 stays, a character Latin-1 lacks makes the file UTF-8.
put("old.tex", "Schrödinger".data(using: .isoLatin1)!)
check("Latin-1 is read", String(textFile: at("old.tex")) == "Schrödinger")
try! "Schrödinger é".write(textFile: at("old.tex"))
check("Latin-1 stays Latin-1", bytes("old.tex") == "Schrödinger é".data(using: .isoLatin1))
try! "Erdős".write(textFile: at("old.tex"))
check("what Latin-1 lacks is kept, as UTF-8", bytes("old.tex") == Data("Erdős".utf8))
try! "ψ".write(textFile: at("new.tex"))
check("a new file is UTF-8", bytes("new.tex") == Data("ψ".utf8))

// A link is written through, and stays a link.
put("library/refs.bib")
try! fm.createSymbolicLink(at: at("refs.bib"), withDestinationURL: at("library/refs.bib"))
try! "@book{}".write(textFile: at("refs.bib"))
check("a link's target is written", bytes("library/refs.bib") == Data("@book{}".utf8))
check("the link stays", (try? fm.destinationOfSymbolicLink(atPath: at("refs.bib").path)) != nil)

// A file that can't be read is never replaced; a folder that can't be written says so.
put("closed.tex", Data("precious".utf8))
chmod(at("closed.tex").path, 0)
check("an unreadable file isn't replaced", (try? "".write(textFile: at("closed.tex"))) == nil)
chmod(at("closed.tex").path, 0o644)
check("and is as it was", bytes("closed.tex") == Data("precious".utf8))
put("locked/a.tex", Data("before".utf8))
chmod(at("locked").path, 0o555)
check("a failed save throws", (try? "after".write(textFile: at("locked/a.tex"))) == nil)
chmod(at("locked").path, 0o755)
check("and leaves the file whole", bytes("locked/a.tex") == Data("before".utf8))

// Scanning: links that lead back end; only a document's own build files are hidden in Finder.
put("paper.tex"); put("paper.aux"); put("figures/paper-figure0.md5"); put("tools/server.log"); put("papers.log")
try! fm.createSymbolicLink(at: at("tools/up"), withDestinationURL: root)
try! fm.createSymbolicLink(at: at("tools/across"), withDestinationURL: at("figures"))
try! fm.createSymbolicLink(at: at("figures/back"), withDestinationURL: at("tools"))
func count(_ n: FileNode) -> Int { 1 + (n.children ?? []).reduce(0) { $0 + count($1) } }
let tree = FileNode.scan(root)
check("links that lead back end (\(count(tree)) entries)", count(tree) < 60)
check("a document's build files are hidden", hiddenInFinder("paper.aux") && hiddenInFinder("figures/paper-figure0.md5"))
check("other programs' files are not", !hiddenInFinder("tools/server.log") && !hiddenInFinder("papers.log"))

put("gone.tex")
try! fm.discard(at("gone.tex"))
check("a discarded file leaves the project", at("gone.tex").isFolderOnDisk == nil)

// Arrivals: folders join, clashes wait for an answer, the original stays, and all of it can be taken back.
let paper = at("arrivals/paper"), desk = at("arrivals/desk")
func text(_ url: URL) -> String? { String(textFile: url) }
func arrive(_ items: [String], replacing: Bool = false, into folder: URL? = nil) throws -> (Arrival, [Arrival.Placed]) {
    let a = try Arrival(items.map { desk.appendingPathComponent($0) }, for: folder ?? paper)
    defer { a.discard() }
    return (a, try a.place(replacing: replacing))
}
put("arrivals/paper/main.tex", Data("mine".utf8)); put("arrivals/paper/figures/a.pdf", Data("old".utf8)); put("arrivals/paper/figures/same.pdf")
put("arrivals/desk/figures/a.pdf", Data("new".utf8)); put("arrivals/desk/figures/same.pdf"); put("arrivals/desk/figures/deep/b.pdf")
put("arrivals/desk/figures/.git/config"); put("arrivals/desk/figures/plot.aux"); put("arrivals/desk/paper.log"); put("arrivals/desk/.hidden")
let (kept, first) = try! arrive(["figures"])
let figures = paper.appendingPathComponent("figures")
check("a file with other contents is a clash, an equal one isn't", kept.clashes.map(\.lastPathComponent) == ["a.pdf"])
check("a clash is left alone until you say so", text(figures.appendingPathComponent("a.pdf")) == "old")
check("a folder joins one of its name", first.map(\.url.lastPathComponent) == ["deep"] && Snapshot.listFiles(figures) == ["a.pdf", "deep/b.pdf", "same.pdf"])
check("the original stays", text(desk.appendingPathComponent("figures/deep/b.pdf")) == "x")
let (_, second) = try! arrive(["figures"], replacing: true)
check("replaced when you say so", text(figures.appendingPathComponent("a.pdf")) == "new" && second.count == 1)
for p in second + first { try! p.takeBack() }
check("taken back, all is as before", text(figures.appendingPathComponent("a.pdf")) == "old" && Snapshot.listFiles(paper) == ["figures/a.pdf", "figures/same.pdf", "main.tex"])
let (none, nothing) = try! arrive(["paper.log", ".hidden"])
check("what Leaf hides is left out", none.leftOut == ["paper.log", ".hidden"] && nothing.isEmpty)
put("arrivals/desk/main.tex/inside.txt"); put("arrivals/desk/early.txt")
check("a folder never replaces a file, and nothing else goes in", (try? arrive(["early.txt", "main.tex"], replacing: true)) == nil && Snapshot.listFiles(paper).count == 3)
check("a folder can't go inside itself", (try? Arrival([at("arrivals")], for: paper)) == nil && (try? Arrival([figures], for: figures)) == nil)
try! fm.createSymbolicLink(at: desk.appendingPathComponent("latest.pdf"), withDestinationURL: desk.appendingPathComponent("figures/a.pdf"))
_ = try! arrive(["latest.pdf"])
check("a link arrives as the file it leads to", Snapshot.listFiles(paper).contains("latest.pdf"))

// Renaming.
put("names/a.tex", Data("a".utf8)); put("names/b.tex", Data("b".utf8)); put("names/figures/c.pdf")
let names = at("names")
func rename(_ from: String, _ to: String) -> Bool { (try? fm.move(FileMove(from: from, to: to), in: names)) != nil }
check("a name in use is taken", FileMove(from: "a.tex", to: "b.tex").isTaken(in: names) && !FileMove(from: "a.tex", to: "d.tex").isTaken(in: names))
check("and the file there stays", !rename("a.tex", "b.tex") && bytes("names/b.tex") == Data("b".utf8) && bytes("names/a.tex") == Data("a".utf8))
check("a file can change the case of its name", !FileMove(from: "a.tex", to: "A.tex").isTaken(in: names) && rename("a.tex", "A.tex")
      && fm.holds("A.tex", in: names) && !fm.holds("a.tex", in: names) && bytes("names/A.tex") == Data("a".utf8))
check("so can a folder", rename("figures", "Figures") && Snapshot.listFiles(names) == ["A.tex", "Figures/c.pdf", "b.tex"] && !fm.holds("figures/c.pdf", in: names))
let respelled = [FileMove](respelling: ["a.tex", "b.tex", "bulk/x/f.tex", "bulk/x/g.tex", "mine.tex"], as: ["A.tex", "Bulk/X/F.tex", "Bulk/X/g.tex", "b.tex", "c.tex"])
check("names differing in case follow those on Overleaf", respelled.map(\.to) == ["A.tex", "Bulk", "Bulk/X", "Bulk/X/F.tex"]
      && respelled.map(\.from) == ["a.tex", "bulk", "Bulk/x", "Bulk/X/f.tex"])
check("a rename stays in its folder", FileMove(from: "x/a.tex", to: "x/b.tex").isRename && !FileMove(from: "x/a.tex", to: "a.tex").isRename)
check("names Leaf or Overleaf can't use", ["a/b", "a\\b", "a*", ".a", "a.aux", "a\u{7}", String(repeating: "a", count: 150)].allSatisfy { FileNode.problem(withName: $0) != nil })
check("and one they can", FileNode.problem(withName: "Kapitel 1 – Größen.tex") == nil)

// Names of moved files in the sources.
func renamed(_ text: String, _ moves: [(String, String)], main: String = "main.tex", files: Set<String> = ["main.tex", "a.pdf", "figures/b.png", "chapters/one.tex", "refs.bib", "code/run.py"]) -> String {
    let out = NSMutableString(string: text)
    for e in FileReferences.edits(for: moves.map { FileMove(from: $0.0, to: $0.1) }, in: [main: text], files: files, main: main).reversed() {
        out.replaceCharacters(in: e.range, with: e.new)
    }
    return out as String
}
check("a picture's name follows, without an ending as before",
      renamed("\\includegraphics[width=2cm]{a} \\includegraphics{a.pdf}", [("a.pdf", "figures/a.pdf")]) == "\\includegraphics[width=2cm]{figures/a} \\includegraphics{figures/a.pdf}")
check("a folder's files follow", renamed("\\input{chapters/one}", [("chapters", "text/chapters")]) == "\\input{text/chapters/one}")
check("one of several names", renamed("\\bibliography{other, refs}", [("refs.bib", "bib/refs.bib")]) == "\\bibliography{other, bib/refs}")
check("comments and other commands stay", renamed("% \\input{a.pdf}\n\\textbf{a.pdf} \\usepackage{amsmath}", [("a.pdf", "x/a.pdf")]) == "% \\input{a.pdf}\n\\textbf{a.pdf} \\usepackage{amsmath}")
check("a name found through \\graphicspath stays", renamed("\\graphicspath{{figures/}}\\includegraphics{a}", [("a.pdf", "figures/a.pdf")]) == "\\graphicspath{{figures/}}\\includegraphics{a}")
check("and is written out once it isn't", renamed("\\graphicspath{{figures/}}\\includegraphics{b}", [("figures/b.png", "old/b.png")]) == "\\graphicspath{{figures/}}\\includegraphics{old/b}")
check("the language of a listing isn't a file", renamed("\\inputminted{python}{code/run.py}", [("code/run.py", "run.py")]) == "\\inputminted{python}{run.py}")
check("names count from the main file's folder too", renamed("\\input{one}", [("tex/one.tex", "one.tex")], main: "tex/main.tex", files: ["tex/main.tex", "tex/one.tex"]) == "\\input{../one}")
check("a renamed file's name follows", renamed("\\input{chapters/one} \\includegraphics{a}", [("chapters/one.tex", "chapters/intro.tex"), ("a.pdf", "plot.pdf")]) == "\\input{chapters/intro} \\includegraphics{plot}")
check("with its ending, once TeX wouldn't add it", renamed("\\input{chapters/one}", [("chapters/one.tex", "chapters/one.txt")]) == "\\input{chapters/one.txt}")
check("and without, if it still does", renamed("\\includegraphics{a}", [("a.pdf", "a.png")]) == "\\includegraphics{a}")
check("moves follow each other", [FileMove(from: "a", to: "b/a"), FileMove(from: "b", to: "c/b")].moved("a/x.tex") == "c/b/a/x.tex" && [FileMove(from: "a", to: "b")].moved("ab") == "ab")

// Paths from a project's own `.leaf/` can't lead out of it; only Overleaf's own hosts are Overleaf.
check("paths stay inside", "a/b.tex".staysInside && "a..b/c".staysInside && !"../a".staysInside && !"a/../../b".staysInside && !"/a".staysInside)
func overleaf(_ url: String) -> Bool { OverleafSession.isOverleaf(URL(string: url)!) }
check("Overleaf is Overleaf", overleaf("https://www.overleaf.com/project") && overleaf("https://overleaf.com") && overleaf("https://WWW.Overleaf.com/"))
check("look-alikes are not", !overleaf("https://evil-overleaf.com/project") && !overleaf("https://overleaf.com.evil.org") && !overleaf("http://www.overleaf.com"))
check("nor are their cookies", OverleafSession.isOverleaf(host: ".overleaf.com") && !OverleafSession.isOverleaf(host: ".evil-overleaf.com"))

// Changes to one text by two people (see `TextOp`). In either order they lead to the same text.
func text(_ s: String, _ ops: TextOp...) -> String {
    let t = NSMutableString(string: s)
    for op in ops { op.apply(to: t) }
    return t as String
}
func randomOp(_ s: String) -> TextOp {
    let now = NSMutableString(string: s)
    var op = TextOp()
    for _ in 0..<Int.random(in: 1...3) {
        let at = Int.random(in: 0...now.length), old = now.substring(with: NSRange(location: at, length: Int.random(in: 0...min(4, now.length - at))))
        let next = TextOp(at: at, old: old, new: ["", "x", "yz", "\n"].randomElement()!)
        next.apply(to: now)
        op.append(next)
    }
    return op
}
var converge = true, invert = true
for _ in 0..<20_000 {
    let s = String("abcdefghij".prefix(Int.random(in: 0...10))), a = randomOp(s), b = randomOp(s), (a2, b2) = TextOp.transform(a, b)
    converge = converge && text(s, a, b2) == text(s, b, a2)
    invert = invert && text(s, a, a.inverse) == s && text(s, a, a.undoing) == s
}
check("two people's changes lead to one text", converge)
check("a change can be taken back", invert)

// The same in Overleaf's newer form of document, some of it deleted or inserted as tracked changes (see `HistoryText`).
var convergeToo = true, reported = true
for _ in 0..<5_000 {
    let marks = [(0, "delete"), (3, "insert"), (6, "delete")].map { at, type in
        ["range": ["pos": at, "length": Int.random(in: 1...3)], "tracking": ["type": type, "userId": "u", "ts": ""]] as [String: Any]
    }
    let doc = HistoryText(json: ["content": "abcdefghij", "trackedChanges": marks])!, shown = doc.shown as String
    func change() -> HistoryOp { var d = doc.copy; return d.edit(randomOp(shown), Bool.random() ? Tracker(user: "me") : nil) }
    let a = change(), b = change(), (a2, b2) = HistoryOp.transform(a, b)
    var one = doc.copy, other = doc.copy
    let editor = NSMutableString(string: shown)
    for op in [a, b2] { one.take(op).apply(to: editor) }
    for op in [b, a2] { other.make(.init(op: op)) }
    convergeToo = convergeToo && one.shown == other.shown
    reported = reported && one.shown.isEqual(to: editor as String)
}
check("so do changes to a text with tracked changes", convergeToo)
check("and the editor is told what they do to what it shows", reported)

// The server numbers changes in that form as their senders did, and says some twice: once read, once heard.
do {
    let doc = OverleafDoc(id: "d", ack: [NSNull(), ["content": "ab"], 5, [Any](), [String: Any](), "history-ot"])!
    var live = doc.live(edits: TextOp(at: 0, old: "", new: "X"), nil)
    let mine = live.next(from: "me")!
    func theirs(_ v: Int, _ text: String, before n: Int) -> [String: Any] {
        ["doc": "d", "v": v, "op": [["textOperation": [text, n] as [Any]]], "meta": ["source": "them", "ts": v]]
    }
    let first = theirs(5, "1", before: 2)
    _ = live.read([first, ["doc": "d", "v": 5, "op": mine.op, "meta": ["source": "me"]] as [String: Any]], over: "me")
    let once = live.isSettled && live.version == 7 && live.again(from: "me") == nil
    _ = try live.made(first, early: false)
    _ = try live.made(["doc": "d", "v": 5], early: false)
    check("a change read already isn't made again when it is heard", once && live.version == 7)
    live.edited(TextOp(at: 0, old: "", new: "Y"), nil)
    _ = live.next(from: "me")
    let late = (try? live.made(theirs(6, "2", before: live.server.count), early: false)) == nil
    _ = live.read([theirs(6, "2", before: live.server.count)], over: "me")
    _ = try live.made(theirs(6, "2", before: 0), early: true)
    check("one that isn't known is read, and what is on its way waits", late && live.version == 8 && live.isSending)
    _ = try live.made(theirs(7, "3", before: live.server.count), early: false)
    _ = try live.made(["doc": "d", "v": 7], early: false)
    check("then changes are taken as they come, whatever their number", live.version == 10 && live.isSettled && live.server.count == 7)
}

check("edits of one line fit together", Merge3.merge(mine: "a big cat\n", base: "a cat\n", theirs: "a cat sat\n") == nil
      && Merge3.fit(mine: "a big cat\n", base: "a cat\n", theirs: "a cat sat\n") == "a big cat sat\n")
check("an edit both made is made once", Merge3.fit(mine: "one two three\n", base: "one\n", theirs: "one two three\n") == "one two three\n")

// Undo takes back your own typing, wherever others have moved it, and leaves theirs.
MainActor.assumeIsolated {
    let manager = UndoManager(), shown = NSMutableString(string: "one two")
    manager.groupsByEvent = false
    var history: EditHistory!
    history = EditHistory({ manager }) { op in
        for p in op.parts {                                   // as the editor does: one report for each part
            let old = shown.substring(with: p.range)
            history.made(TextOp(at: p.at, old: old, new: p.new), at: p.at, old: p.range.length, new: p.new)
            shown.replaceCharacters(in: p.range, with: p.new)
        }
    }
    /// `on`: typing on, which adds no step; an empty group would be one.
    @MainActor func type(_ s: String, at place: Int, over n: Int = 0, on: Bool = false) {
        let old = shown.substring(with: NSRange(location: place, length: n))
        if !on { manager.beginUndoGrouping() }
        history.made(TextOp(at: place, old: old, new: s), at: place, old: n, new: s)
        if !on { manager.endUndoGrouping() }
        shown.replaceCharacters(in: NSRange(location: place, length: n), with: s)
    }
    @MainActor func theirs(_ op: TextOp) { history.moved(by: op); op.apply(to: shown) }
    for (i, c) in "red ".enumerated() { type(String(c), at: 4 + i, on: i > 0) }
    history.close()
    type("ONE", at: 0, over: 3)
    theirs(TextOp(at: 0, old: "", new: "Zero. "))
    theirs(TextOp(at: shown.range(of: "red").location + 1, old: "", new: "__"))
    check("both sides' typing is there", shown as String == "Zero. ONE r__ed two")
    manager.undo()
    check("Undo takes back the last step, moved", shown as String == "Zero. one r__ed two")
    theirs(TextOp(at: 0, old: "Zero. ", new: ""))
    manager.undo()
    check("and the typing before it, not theirs inside it", shown as String == "one __two")
    manager.redo(); manager.redo()
    check("Redo brings both back", shown as String == "ONE red __two" || shown as String == "ONE r__ed two" || shown as String == "ONE __red two")
}

// A place in a text, found again by the text around it once others have changed the file.
do {
    func line(_ i: Int) -> String { "Line \(i) says that $x_{\(i)} = \(i * i)$.\n\\begin{equation}\n  a = b\n\\end{equation}\n" }
    let text = (0..<500).map(line).joined(), mark = "says that $x_{250}"
    let at = (text as NSString).range(of: mark).location
    func found(_ now: String, _ place: Int? = nil) -> Int { TextAnchor(place ?? at, in: text as NSString).place(in: now as NSString) }
    func isAtMark(_ now: String) -> Bool { found(now) == (now as NSString).range(of: mark).location }
    let above = "New.\n" + text, below = text + "New.\n"
    check("a place in the same text", found(text) == at && found(text, 0) == 0 && found(text, text.utf16.count) == text.utf16.count)
    check("text put in above it, below it, both", isAtMark(above) && isAtMark(below) && isAtMark(above + "More.\n"))
    let part = line(249) + line(250) + line(251)
    check("its part moved to the start", isAtMark(part + text.replacingOccurrences(of: part, with: "")))
    check("the lines around it rewritten", isAtMark(text.replacingOccurrences(of: line(249), with: "Other.\n").replacingOccurrences(of: line(251), with: "Words.\n")))
    check("its own line changed at both sides", isAtMark("New.\n" + text.replacingOccurrences(of: "Line 250 says", with: "Row says").replacingOccurrences(of: "x_{250} = ", with: "x_{250} := ")))
    let gone = text.replacingOccurrences(of: line(250), with: "")
    check("its line deleted: in the one after it", (gone as NSString).lineRange(for: NSRange(location: found(gone), length: 0)).location == (gone as NSString).range(of: line(251)).location)
    let second = (text as NSString).range(of: "  a = b", options: .backwards).location
    check("of repeated text, the same one", found(above, second) == second + 5)
    check("another text altogether, a shorter one, none", (0...5).contains(found("Other")) && found("") == 0)
    let accents = "Schrödinger’s 𝜓 "
    check("characters of two units stay whole", TextAnchor(accents.utf16.count - 1, in: accents as NSString).place(in: ("𝜓" + accents) as NSString) == accents.utf16.count + 1)
    let saved = try! JSONEncoder().encode(TextAnchor(at, in: text as NSString))
    check("saved and read again", try! JSONDecoder().decode(TextAnchor.self, from: saved).place(in: above as NSString) == at + 5)
    let odd = #"{"at":-9223372036854775808,"rest":9223372036854775807,"near":"abc","inside":-7}"#
    check("nonsense in the file does no harm", (0...3).contains(try! JSONDecoder().decode(TextAnchor.self, from: Data(odd.utf8)).place(in: "xyz")))
}

// Comments and tracked changes: where they go as the text changes.
do {
    let text = "The quick brown fox", ada = Signature(seed: Signature.seed(), user: "ada")
    var ranges = TrackedRanges(json: ["comments": [["id": "c", "op": ["c": "quick", "p": 4, "t": "c"]]]], isEncoded: false)
    func make(_ op: TextOp, _ now: String, _ who: Signature?) -> String {
        let s = NSMutableString(string: now)
        op.apply(to: s)
        ranges.make(op, tracked: who)
        return s as String
    }
    var now = make(TextOp(at: 0, old: "", new: "So "), text, nil)
    check("a comment goes along, an edit not tracked isn't a change", ranges.review.comments.first?.range == NSRange(location: 7, length: 5) && ranges.review.changes.isEmpty)
    now = make(TextOp(at: 13, old: "brown", new: "red"), now, ada)
    let changes = ranges.review.changes
    check("a tracked edit: what went in and what was taken out", now == "So The quick red fox" && Set(changes.map(\.words)) == ["red", "brown"] && changes.allSatisfy { $0.user == "ada" })
    check("rejected, the text is as it was", make(TextOp(rejecting: changes), now, nil) == "So " + text && ranges.review.changes.isEmpty)
    now = make(TextOp(at: 13, old: "brown", new: "red"), "So " + text, ada)
    ranges.remove(changes: Set(ranges.review.changes.map(\.id)))
    check("accepted, only the marks go", ranges.review.changes.isEmpty && ranges.review.comments.count == 1)
}

// Which files needn't be read, by the end of the project's history.
do {
    let history = #"""
    {"chunk": {"startVersion": 4, "history": {
      "snapshot": {"files": {"a.tex": {"hash": "a"}, "b.tex": {"hash": "b"}, "c.tex": {"hash": "c", "rangesHash": "r"}, "d.tex": {"hash": "d"}, "e.tex": {"hash": "e"}}},
      "changes": [{"operations": [{"pathname": "b.tex", "textOperation": ["x", 3]}, {"pathname": "d.tex", "newPathname": "new/d.tex"}]},
                  {"operations": [{"pathname": "e.tex", "newPathname": ""}, {"pathname": "f.tex", "file": {"hash": "f"}}, {}]}]}}}
    """#
    check("the history has the hashes of the files not edited since", ProjectHistory.hashes(Data(history.utf8)) == ["a.tex": "a", "new/d.tex": "d", "f.tex": "f"])
    check("something else is no history", ProjectHistory.hashes(Data("<html>".utf8)) == nil)
}

// Characters Overleaf's editor can't hold, written as commands.
do {
    func written(_ s: String, isUnicode: Bool = false) -> String? { RareCharacters.written(s, isUnicode: isUnicode)?.text }
    for (text, new) in [("$𝔸$ and 𝔸", #"$\mathbb{A}$ and \ensuremath{\mathbb{A}}"#), ("$x^𝔸_𝛼 \\hat𝐴$", #"$x^{\mathbb{A}}_{\alpha} \hat{A}$"#), ("$𝛼x 𝛼2$", #"$\alpha x \alpha2$"#),
                        ("$\\frac𝐴𝐵$", #"$\frac{A}{B}$"#), ("$𝚪 𝛤 𝝐 𝜀 𝟏 𝔞 𝓐 𝛁 𝛢 𝜆$", #"$\mathbf{\Gamma} \mathit{\Gamma} \boldsymbol{\epsilon} \varepsilon \mathbf{1} \mathfrak{a} \boldsymbol{\mathcal{A}} \boldsymbol{\nabla} A \lambda$"#),
                        ("\\cite{a} 𝔸 % 𝔸 😀", #"\cite{a} \ensuremath{\mathbb{A}} % \mathbb{A} U+1F600"#), ("\\item 𝔸", #"\item \ensuremath{\mathbb{A}}"#)] {
        check("\(text) as commands", written(text) == new)
        if written(text) != new { print("      ", written(text) ?? "nil") }
    }
    check("others by their number, as TeX reads them", written("$x^😀$", isUnicode: true) == "$x^{^^^^^^01f600}$" && written("😀$𝕒$") == "^^f0^^9f^^98^^80$^^f0^^9d^^95^^92$")
    check("in names, too", written("\\label{𝔸}", isUnicode: true) == "\\label{^^^^^^01d538}" && written("\\newunicodechar{😀}{\\smile}") == "\\newunicodechar{^^f0^^9f^^98^^80}{\\smile}")
    check("not where TeX prints the source", ["\\verb|𝔸|", "\\begin{verbatim}𝔸\\end{verbatim}", "\\url{x/😀}", "@misc{a, url = {x/😀}}", "abc"].allSatisfy { written($0) == nil })
    let letters = (0x1D400...0x1D7FF).compactMap(Unicode.Scalar.init).filter { $0.properties.name != nil }
    print("       \(letters.filter { RareCharacters.command($0) != nil }.count) of \(letters.count) mathematical letters have a command")
}

print(failures == 0 ? "all passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
