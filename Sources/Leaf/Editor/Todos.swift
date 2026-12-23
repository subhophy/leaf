import Foundation

/// A to-do in the source: a note of the todonotes, fixme, changes or easy-todo package, or a
/// `% TODO:` / `% FIXME:` comment. Leaf reads them with the outline (`TeXOutline`) and only ever
/// changes them through the packages' own options, so the source typesets the same anywhere.
struct Todo: Identifiable, Hashable, Sendable {
    enum Package: String, Hashable, Sendable, CaseIterable {
        case todonotes, fixme, changes, easyTodo = "easy-todo", comment
    }
    /// How serious it is, most serious first: fixme's four levels; others are warnings or notes.
    enum Level: Int, Comparable, Hashable, Sendable, CaseIterable {
        case fatal, error, warning, note
        static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    }

    let package: Package
    /// The command, without its backslash ("todo", "fxnote", "jdwarning", "replaced"); "" for a comment.
    let command: String
    let level: Level
    /// What it says, as plain text.
    let text: String
    let author: String?
    /// The file, as a path inside the project, and the 1-based line it starts on.
    let file: String
    let line: Int
    /// All of it in its file (UTF-16): the command with its options and arguments, or a comment from its `%`.
    let range: NSRange
    /// Its own words, which the editor underlines.
    let words: NSRange
    /// What resolving it leaves in its place: the text a targeted note marks, the new text of an
    /// edit; nil leaves nothing.
    let kept: NSRange?
    /// Inside its `[…]`, or nil without one; and where a `[…]` would go (after the name).
    let options: NSRange?
    let optionsAt: Int
    /// Kept out of the PDF by its own option (todonotes' `disable`, fixme's `final`). A comment
    /// never reaches the PDF.
    let hiddenByOption: Bool
    /// In the document's body, after `\begin{document}`: a comment in the preamble can't become a note.
    var inBody = true
    /// The heading it is under, for the lists.
    var heading: String?

    var id: String { "\(file):\(range.location)" }
    var isComment: Bool { package == .comment }
    var isFigure: Bool { command == "missingfigure" }

    /// Whether its own option can show or hide it. todonotes' `\todo` and fixme's notes (not a
    /// fatal one: fixme stops a final typeset there) have one; a comment can become a `\todo`
    /// when the document loads todonotes.
    func canSwitch(in setup: TodoSetup) -> Bool {
        switch package {
        case .todonotes: return command == "todo"
        case .fixme: return level != .fatal
        case .comment: return inBody && setup.loads(.todonotes)
        default: return false
        }
    }

    /// Whether it is typeset: its package shows notes and its own option doesn't hide it.
    func isInPDF(_ setup: TodoSetup) -> Bool { !isComment && !hiddenByOption && setup.shows(package) }
}

/// How the document loads the to-do packages: where each `\usepackage` is, with its options,
/// and fixme's registered authors. What `Show To-Dos in PDF` reads and writes.
struct TodoSetup: Hashable, Sendable {
    struct Use: Hashable, Sendable {
        let file: String
        /// Inside its `[…]`, or nil without one; and where a `[…]` would go (after `\usepackage`).
        let options: NSRange?
        let optionsAt: Int
        /// The options as written, and as keys.
        let written: String
        let keys: [String]
    }
    /// The packages loaded, and the `\usepackage` of each loaded on its own (whose options can be
    /// changed for it alone).
    var loaded: Set<Todo.Package> = []
    var uses: [Todo.Package: Use] = [:]
    /// The class's options: fixme follows a global `draft`.
    var classKeys: [String] = []
    /// fixme's registered authors, by command prefix and by environment prefix
    /// (`\FXRegisterAuthor{jd}{ajd}{JD}`: `\jdnote`, `ajdnote`, … for JD).
    var fixmeAuthors: [String: String] = [:]
    var fixmeEnvironments: [String: String] = [:]

    func loads(_ p: Todo.Package) -> Bool { loaded.contains(p) }

    /// Whether `p`'s notes are typeset, by its package options. fixme is final unless told draft.
    func shows(_ p: Todo.Package) -> Bool {
        guard loads(p) else { return false }
        let keys = uses[p]?.keys ?? []
        switch p {
        case .todonotes, .easyTodo: return !keys.contains("disable")
        case .changes: return !keys.contains("final")
        case .fixme:
            if keys.contains("draft") || keys.contains("status=draft") { return true }
            if keys.contains("final") || keys.contains("status=final") { return false }
            return classKeys.contains("draft")
        case .comment: return false
        }
    }

    /// The packages loaded, that can show notes.
    var packages: [Todo.Package] { Todo.Package.allCases.filter(loads) }
    /// Whether any loaded package typesets its notes.
    var showsAny: Bool { packages.contains(where: shows) }
    /// Whether `Show To-Dos in PDF` can change anything: a package is loaded on its own.
    var canSwitch: Bool { !uses.isEmpty }

    /// The edits that make every loaded package show (or hide) its notes: each package's own
    /// option in its `\usepackage`.
    func edits(showing: Bool) -> [TodoEdit] {
        packages.compactMap { p in
            guard shows(p) != showing, let use = uses[p] else { return nil }
            var keys = use.keys
            func drop(_ k: String...) { keys.removeAll { k.contains($0) } }
            switch (p, showing) {
            case (.todonotes, true), (.easyTodo, true): drop("disable")
            case (.todonotes, false): keys.append("disable")
            case (.easyTodo, false): drop("enable"); keys.append("disable")
            case (.changes, true): drop("final")
            case (.changes, false): drop("draft"); keys.append("final")
            case (.fixme, true): drop("final", "status=final"); keys.append("draft")
            case (.fixme, false): drop("draft", "status=draft"); keys.append("final")
            default: return nil
            }
            let edit = TodoEdit.options(keys, replacing: use.options, at: use.optionsAt, in: use.file)
            // Made only where the options still read as they did.
            return TodoEdit(file: edit.file, range: edit.range, old: use.options == nil ? "" : edit.range.length == use.written.utf16.count ? use.written : "[\(use.written)]", new: edit.new)
        }
    }
}

/// A change to one file: `old` (as Leaf read it) at `range` becomes `new`. Applied only where the
/// text still reads `old`.
struct TodoEdit: Hashable, Sendable {
    let file: String
    let range: NSRange
    let old: String?
    let new: String

    /// Options `keys` written as `[…]`, over `options` (inside the brackets) or inserted at `at`.
    static func options(_ keys: [String], replacing options: NSRange?, at: Int, in file: String) -> TodoEdit {
        let list = keys.joined(separator: ",")
        guard let options else { return TodoEdit(file: file, range: NSRange(location: at, length: 0), old: "", new: "[\(list)]") }
        // No options left: the brackets go too.
        if keys.isEmpty { return TodoEdit(file: file, range: NSRange(location: options.location - 1, length: options.length + 2), old: nil, new: "") }
        return TodoEdit(file: file, range: options, old: nil, new: list)
    }
}

extension Todo {
    /// The edit that shows it in the PDF or hides it: its package's own option, or, for a
    /// comment, a todonotes `\todo` with its words.
    func switching(toShown shown: Bool, keys: [String]) -> TodoEdit? {
        var keys = keys
        switch package {
        case .todonotes:
            guard command == "todo" else { return nil }
            keys.removeAll { $0 == "disable" }
            if !shown { keys.append("disable") }
        case .fixme:
            guard level != .fatal else { return nil }
            keys.removeAll { $0 == "final" || $0 == "draft" }
            if !shown { keys.append("final") }
        case .comment:
            guard shown, inBody else { return nil }
            return TodoEdit(file: file, range: range, old: nil, new: "\\todo{\(text)}")
        default: return nil
        }
        return TodoEdit.options(keys, replacing: options, at: optionsAt, in: file)
    }

    /// Whether `text` (its file as it is now) still has it where it was read.
    func isIn(_ text: NSString) -> Bool {
        guard NSMaxRange(range) <= text.length else { return false }
        let here = text.substring(with: range)
        return isComment ? here.hasPrefix("%") : here.hasPrefix("\\" + command) || here.hasPrefix("\\begin{" + command + "}")
    }

    /// The edit that resolves it in `text` (its file): the note goes, leaving the text it marks
    /// (or an edit's new text); a line left empty goes with it, and so does a space left doubled.
    func resolving(in text: NSString) -> TodoEdit? {
        guard isIn(text) else { return nil }
        let keep = kept.map { text.substring(with: $0) } ?? ""
        var r = range
        let line = text.lineRange(for: range)
        let before = text.substring(with: NSRange(location: line.location, length: r.location - line.location))
        let after = text.substring(with: NSRange(location: NSMaxRange(r), length: NSMaxRange(line) - NSMaxRange(r)))
        if keep.isEmpty, before.allSatisfy(\.isWhitespace), after.allSatisfy(\.isWhitespace) {
            r = line                                                // the whole line
        } else if keep.isEmpty, isComment || after.allSatisfy(\.isWhitespace) {
            // A note at a line's end: the spaces before it go too.
            let trailing = before.reversed().prefix { $0 == " " || $0 == "\t" }.count
            r = NSRange(location: r.location - trailing, length: NSMaxRange(line) - (r.location - trailing))
            if text.substring(with: line).hasSuffix("\n") { r.length -= 1 }
        } else if keep.isEmpty, before.hasSuffix(" "), after.hasPrefix(" ") {
            r.length += 1                                           // "a \todo{…} b" → "a b"
        }
        return TodoEdit(file: file, range: r, old: text.substring(with: r), new: keep)
    }
}

/// Edits to one file, made as one change you can undo, named `name` in the Edit menu.
struct TodoEdits: Equatable {
    let id = UUID()
    let file: String
    let edits: [TodoEdit]
    let name: String
    /// Typeset again once they are made, if a PDF is shown: they change what it shows.
    let retypeset: Bool
}

/// The to-dos a document has, as the outline reads them, and what Leaf shows of them.
struct TodoList: Hashable, Sendable {
    var items: [Todo] = []
    var setup = TodoSetup()

    var isEmpty: Bool { items.isEmpty }
    /// The authors named, in order of first use: shown only when there are two or more.
    var authors: [String] {
        var seen: [String] = []
        for a in items.compactMap(\.author) where !seen.contains(a) { seen.append(a) }
        return seen
    }
    var isShared: Bool { authors.count > 1 }

    func items(in file: String?) -> [Todo] { items.filter { $0.file == file } }
    func item(_ id: Todo.ID?) -> Todo? { items.first { $0.id == id } }
}

/// What a to-do command (or fixme environment) is: its package, its level, its author when the
/// command names one, and what its arguments are.
struct TodoCommand {
    let package: Todo.Package
    let level: Todo.Level
    let author: String?
    /// For the changes package: what it does ("added", "deleted", …).
    let edit: String?
    /// How many brace groups follow the options, which of them is its words, and which one
    /// resolving keeps.
    let arguments: Int
    let words: Int
    let kept: Int?

    private init(_ package: Todo.Package, _ level: Todo.Level, author: String? = nil, edit: String? = nil,
                 arguments: Int = 1, words: Int = 0, kept: Int? = nil) {
        self.package = package
        self.level = level
        self.author = author
        self.edit = edit
        self.arguments = arguments
        self.words = words
        self.kept = kept
    }

    private static let levels: [String: Todo.Level] = ["note": .note, "warning": .warning, "error": .error, "fatal": .fatal]

    /// The command `\name` (`*` when starred), if it is a to-do in a document set up as `setup`.
    init?(_ name: String, starred: Bool, setup: TodoSetup) {
        switch name {
        case "todo" where setup.loads(.easyTodo) && !setup.loads(.todonotes):
            self.init(.easyTodo, .warning)
        case "todo", "missingfigure":
            self.init(.todonotes, .warning)
        case "todoi" where setup.loads(.easyTodo):
            self.init(.easyTodo, .warning)
        case "todoii" where setup.loads(.easyTodo):
            self.init(.easyTodo, .warning, arguments: 2)
        case "added", "highlight":
            guard setup.loads(.changes) else { return nil }
            self.init(.changes, .note, edit: name, kept: 0)
        case "deleted", "comment":
            guard setup.loads(.changes) else { return nil }
            self.init(.changes, .note, edit: name)
        case "replaced":
            guard setup.loads(.changes) else { return nil }
            self.init(.changes, .note, edit: name, arguments: 2, kept: 0)
        default:
            // fixme's \fxnote … \fxfatal, and those of its registered authors; starred, they
            // mark the text in their second argument.
            guard let (author, level) = Self.fixme(name, prefixes: setup.fixmeAuthors) else { return nil }
            self.init(.fixme, level, author: author, arguments: starred ? 2 : 1, kept: starred ? 1 : nil)
        }
    }

    /// A fixme environment (`anfxnote`, or a registered author's `ajdnote`); its argument is the
    /// note's summary, its body the note.
    init?(environment env: String, setup: TodoSetup) {
        guard let (author, level) = Self.fixme(env, prefixes: setup.fixmeEnvironments.merging(["anfx": ""]) { a, _ in a }) else { return nil }
        self.init(.fixme, level, author: author)
    }

    /// A fixme name: a prefix ("fx" or an author's) and a level. The author, if the prefix names one.
    private static func fixme(_ name: String, prefixes: [String: String]) -> (String?, Todo.Level)? {
        for (prefix, tag) in prefixes.merging(["fx": ""], uniquingKeysWith: { a, _ in a }) where name.hasPrefix(prefix) {
            if let level = levels[String(name.dropFirst(prefix.count))] { return (tag.isEmpty ? nil : tag, level) }
        }
        return nil
    }

    /// What it says: its words, or for an edit what it does; a `comment=` option wins.
    func text(_ args: [String], keys: [String]) -> String {
        if let comment = Self.value("comment", in: keys) { return TeXOutline.plain(comment) }
        let a = args.map(TeXOutline.plain)
        switch edit {
        case "added": return "Add “\(a[0])”"
        case "deleted": return "Delete “\(a[0])”"
        case "replaced": return "Replace “\(a[1])” with “\(a[0])”"
        case "highlight": return "Look at “\(a[0])”"
        default: return a[words]
        }
    }

    /// Who wrote it: fixme's or todonotes' `author=`, changes' `id=`, or a fixme author's prefix.
    func author(_ keys: [String]) -> String? {
        author ?? Self.value(package == .changes ? "id" : "author", in: keys).map(TeXOutline.plain)
    }

    /// The value of `key=value` in `keys`.
    static func value(_ key: String, in keys: [String]) -> String? {
        keys.lazy.compactMap { k -> String? in
            let parts = k.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            return parts.count == 2 && parts[0] == key ? parts[1] : nil
        }.first
    }

    /// The keys of an option list: split at commas outside braces, spaces around `=` dropped.
    static func keys(_ list: String) -> [String] {
        var keys: [String] = [], current = "", depth = 0
        for c in list {
            if c == "{" { depth += 1 } else if c == "}" { depth -= 1 }
            if c == ",", depth == 0 { keys.append(current); current = "" } else { current.append(c) }
        }
        keys.append(current)
        return keys.map { k in
            k.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.joined(separator: "=")
        }.filter { !$0.isEmpty }
    }

    /// A comment's to-do marker: `TODO` or `FIXME` (a word on its own, a colon after it or not),
    /// its level, and where its words start in `comment` (UTF-16).
    static func marker(_ comment: String) -> (level: Todo.Level, words: Int)? {
        let s = comment as NSString
        guard let m = marker.firstMatch(in: comment, range: NSRange(location: 0, length: s.length)) else { return nil }
        return (s.substring(with: m.range(at: 1)) == "FIXME" ? .error : .warning, NSMaxRange(m.range))
    }

    private static let marker = try! NSRegularExpression(pattern: #"^(TODO|FIXME)\b:?[ \t]*"#)
}

/// A to-do the PDF doesn't typeset, pinned in Leaf's view of it at its line: never in the file.
struct TodoPin: Hashable, Sendable {
    let todo: Todo.ID
    let text: String
    let pageIndex: Int
    /// Its line's middle, in PDFKit page space (from the page's bottom).
    let y: CGFloat
    /// Its place in a row of pins at the same height, counted leftwards from the margin's.
    var column = 0

    /// A pin's width, in page points.
    static let size: CGFloat = 9

    /// `pins` with those at the same height on a page set side by side, so each can be seen and clicked.
    static func spaced(_ pins: [TodoPin]) -> [TodoPin] {
        var placed: [TodoPin] = []
        for var pin in pins {
            pin.column = placed.filter { $0.pageIndex == pin.pageIndex && abs($0.y - pin.y) < size }.count
            placed.append(pin)
        }
        return placed
    }
}

extension Todo {
    /// The line to pin it at when the PDF doesn't typeset it: its own, unless that line prints
    /// nothing without it (a comment, or a note on a line of its own), then the nearest line before
    /// that prints something. SyncTeX answers a line that prints nothing with whatever prints next,
    /// often the next section's heading, so such lines are never asked.
    func pinLine(in text: NSString) -> Int {
        guard NSMaxRange(range) <= text.length else { return line }
        func prints(_ part: String) -> Bool { TeXChar.uncommented(part).contains { !$0.isWhitespace } }
        var row = text.lineRange(for: NSRange(location: range.location, length: 0))
        let own = text.substring(with: row) as NSString
        let mine = NSIntersectionRange(row, range)
        if prints(own.replacingCharacters(in: NSRange(location: mine.location - row.location, length: mine.length), with: "")) {
            return line
        }
        var at = line
        while at > 1, row.location > 0 {
            row = text.lineRange(for: NSRange(location: row.location - 1, length: 0))
            at -= 1
            if prints(text.substring(with: row)) { return at }
        }
        return line
    }
}

/// Whether Leaf's PDF view shows `TodoPin`s (View ▸ Pins for To-Dos Not in PDF).
enum TodoPins {
    static let key = "todoPins"
}
