import SwiftUI

/// The state of a Promote to Macro card: the selection, the places like it in the project, which
/// of them share the macro, its name, and where its definition goes (see `Promote`).
@MainActor
final class MacroPromotion: ObservableObject {
    @Published var name = ""
    @Published var ticked: Set<Int> = []
    /// Parts of the selection made arguments by hand, by where they start in it.
    @Published var forced: Set<Int> = []
    @Published var target = ""
    @Published private(set) var copies: [Promote.Copy] = []
    @Published private(set) var targets: [String] = []
    @Published private(set) var loading = true

    let root: URL
    let main: String?
    let open: Promote.Source
    /// The selection, if it is a whole piece of LaTeX (it doesn't cut through a group).
    let selection: Promote.Place?
    private let names: ProjectNames
    private var sources: [String: Promote.Source] = [:]
    private var definitions: [Promote.Definition] = []

    init(root: URL, main: String?, open: Promote.Source, selection range: NSRange, names: ProjectNames) {
        self.root = root
        self.main = main
        self.open = open
        self.names = names
        let ns = open.ns
        // The selection without the white space around it.
        var r = range
        while r.length > 0, Character(UnicodeScalar(ns.character(at: r.location)) ?? " ").isWhitespace { r.location += 1; r.length -= 1 }
        while r.length > 0, Character(UnicodeScalar(ns.character(at: NSMaxRange(r) - 1)) ?? " ").isWhitespace { r.length -= 1 }
        selection = r.length == 0 ? nil : TeXAtom.run(TeXAtom.read(open.text), covering: r).map { Promote.Place(source: open, atoms: $0) }
        sources[open.file] = open
    }

    /// Read the project's sources, then find the copies, the definitions and where one may go.
    func load() async {
        let root = root, open = open, main = main, selection = selection
        let found = await Task.detached(priority: .userInitiated) {
            var sources = [open]
            for file in ProjectNames.files(in: root) where file.path != open.file && Promote.isSource(file.path) {
                if let text = String(textFile: root.appendingPathComponent(file.path)) {
                    sources.append(Promote.Source(file: file.path, text: text))
                }
            }
            let copies = selection.map { Promote.copies(of: $0, in: sources) } ?? []
            let definitions = sources.flatMap(Promote.definitions)
            let targets = main.flatMap { m in sources.first { $0.file == m } }
                .map { Promote.preambleFiles(main: $0, in: sources) } ?? [open.file]
            return (sources, copies, definitions, targets)
        }.value
        sources = Dictionary(found.0.map { ($0.file, $0) }, uniquingKeysWith: { a, _ in a })
        copies = found.1
        definitions = found.2
        targets = found.3
        ticked = Set(copies.filter { $0.extra == 0 }.map(\.id))
        // Where most of the project's own macros are; the main file when it's a tie.
        let counts = Dictionary(grouping: definitions, by: \.file).mapValues(\.count)
        target = targets.reduce(nil as String?) { best, f in
            best.map { counts[f, default: 0] > counts[$0, default: 0] ? f : $0 } ?? f
        } ?? open.file
        if name.isEmpty, let pattern { name = Promote.suggestedName(for: pattern.body, definitions: definitions) }
        loading = false
    }

    // MARK: What it makes

    /// The macro's pattern: the selection generalised over the ticked copies (those that fit),
    /// with the parts clicked made arguments.
    var pattern: Promote.Pattern? {
        guard let selection else { return nil }
        var p = Promote.Pattern(selection)
        for copy in copies where ticked.contains(copy.id) {
            if let next = p.adding(copy.place) { p = next }
        }
        return p.forcing(forced)
    }

    /// A command the project already defines with exactly this body: use it instead.
    var existing: Promote.Definition? {
        guard let p = pattern else { return nil }
        let body = p.body.filter { !$0.isWhitespace }, arity = p.arguments.count
        return definitions.first { $0.arity == arity && $0.key == body }
    }

    /// Why the name won't do ("" when there is none yet), or nil if it will.
    var problem: String? { Promote.problem(with: name, names: names, definitions: definitions) }

    /// The definition as it will be written.
    func definition(_ p: Promote.Pattern) -> String {
        let body = p.body, n = p.arguments.count
        if n == 0, let m = body.filter({ !$0.isWhitespace }).wholeMatch(of: #/\\operatorname(\*?)\{([A-Za-z]+)\}/#) {
            return "\\DeclareMathOperator\(m.1){\\\(name)}{\(m.2)}"
        }
        return "\\newcommand{\\\(name)}" + (n > 0 ? "[\(n)]" : "") + "{\(body)}"
    }

    /// How many places get the macro besides the selection, and in how many files.
    var summary: String {
        guard let p = pattern else { return "" }
        let others = p.places.dropFirst()
        if others.isEmpty { return copies.count == 1 ? "1 similar place" : "\(copies.count) similar places" }
        let files = Set(others.map(\.source.file)).count
        return "Also replaces \(others.count) \(others.count == 1 ? "copy" : "copies") in \(files) \(files == 1 ? "file" : "files")"
    }

    /// Click on a part: make it an argument, with the parts alike in every copy; or, on an
    /// argument made by hand, make those text again.
    func toggle(_ start: Int) {
        guard let p = pattern, let key = p.key(at: start) else { return }
        let same = forced.filter { p.key(at: $0) == key }
        if same.isEmpty { forced.insert(start) } else { forced.subtract(same) }
    }

    // MARK: Promoting

    /// Write the definition and replace every place, as one undo step named "Promote to Macro":
    /// other files are written here, the open file's edits go to `apply` (last first), which
    /// says whether it made them. Nothing changes if the open file (`current`) or another file
    /// changed since the card read it. The selection's new range, or nil.
    func commit(current: String, undo: UndoManager?, apply: ([(NSRange, String)]) -> Bool) -> NSRange? {
        guard let p = pattern else { return nil }
        let used = existing?.name ?? name
        var edits: [String: [(NSRange, String)]] = [:]
        for (i, place) in p.places.enumerated() {
            edits[place.source.file, default: []].append((place.range, p.call(used, copy: i)))
        }
        if existing == nil, let source = sources[target] {
            let (at, text) = Promote.insertion(of: definition(p), in: source, isMain: target == main)
            edits[target, default: []].append((NSRange(location: at, length: 0), text))
        }
        let lastFirst = { (list: [(NSRange, String)]) in
            list.sorted { ($0.0.location, $0.0.length) > ($1.0.location, $1.0.length) }
        }
        // Every file as it was read: if any changed since, change nothing.
        let others = edits.keys.filter { $0 != open.file }.map { (file: $0, url: root.appendingPathComponent($0), source: sources[$0]) }
        guard current == open.text,
              others.allSatisfy({ $0.source != nil && String(textFile: $0.url) == $0.source?.text }) else { return nil }
        undo?.beginUndoGrouping()
        defer { undo?.endUndoGrouping(); undo?.setActionName("Promote to Macro") }
        for other in others {
            guard let source = other.source, let list = edits[other.file] else { continue }
            let text = NSMutableString(string: source.text)
            for (r, s) in lastFirst(list) { text.replaceCharacters(in: r, with: s) }
            Self.swap(other.url, from: source.text, to: text as String, undo: undo)
        }
        let mine = lastFirst(edits[open.file] ?? [])
        guard apply(mine), let sel = selection else { return nil }
        let shift = mine.filter { $0.0.location < sel.range.location }.reduce(0) { $0 + ($1.1 as NSString).length - $1.0.length }
        return NSRange(location: sel.range.location + shift, length: (p.call(used, copy: 0) as NSString).length)
    }

    /// Write `replacement` over `url` if it still reads `current`, undoably.
    private static func swap(_ url: URL, from current: String, to replacement: String, undo: UndoManager?) {
        guard String(textFile: url) == current, (try? Data(replacement.utf8).write(creatingFolderTo: url)) != nil,
              let undo else { return }
        undo.registerUndo(withTarget: undo) { u in
            MainActor.assumeIsolated { swap(url, from: replacement, to: current, undo: u) }
        }
    }
}

// MARK: - The card

/// Promote to Macro, beside the selection: the name (checked as you type), the definition with
/// its arguments (click a part to make it one), where it goes, and the copies it replaces.
struct PromoteCard: View {
    @ObservedObject var model: MacroPromotion
    let commit: () -> Void
    let close: () -> Void
    @State private var copiesShown = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Promote to Macro").font(.headline)
            if let p = model.pattern { content(p) } else {
                Text("Select a whole piece of LaTeX: a selection can't end inside a { } group it doesn't start in.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack { Spacer(); Button("OK", action: close).keyboardShortcut(.defaultAction) }
            }
        }
        .padding(14)
        .frame(width: 440, alignment: .leading)
        .task { await model.load() }
    }

    @ViewBuilder private func content(_ p: Promote.Pattern) -> some View {
        let existing = model.existing
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 2) {
                Text("\\").font(.body.monospaced()).foregroundStyle(.secondary)
                TextField("name", text: $model.name).font(.body.monospaced()).textFieldStyle(.roundedBorder)
            }
            if let existing {
                Text("This is \\\(existing.name) from \(existing.file)").font(.caption).foregroundStyle(.orange)
            } else if let problem = model.problem {
                if !problem.isEmpty { Text(problem).font(.caption).foregroundStyle(.red) }
            } else {
                Label("Free", systemImage: "checkmark").font(.caption).foregroundStyle(.green)
            }
        }
        VStack(alignment: .leading, spacing: 4) {
            Text("Definition · click a part to make it an argument").font(.caption).foregroundStyle(.secondary)
            definition(p)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
        }
        if existing == nil {
            if model.targets.count > 1 {
                Picker("Define in", selection: $model.target) {
                    ForEach(model.targets, id: \.self) { Text($0).tag($0) }
                }
                .pickerStyle(.menu).fixedSize()
            } else {
                Text("Defined in \(model.target)").font(.callout).foregroundStyle(.secondary)
            }
        }
        copies
        HStack {
            Spacer()
            Button("Cancel", action: close).keyboardShortcut(.cancelAction)
            Button(existing.map { "Use \\\($0.name)" } ?? "Promote", action: commit)
                .keyboardShortcut(.defaultAction)
                .disabled(model.loading || (existing == nil && model.problem != nil))
        }
    }

    /// `\newcommand{\name}[n]{` the selection's parts `}`, arguments as green tags.
    private func definition(_ p: Promote.Pattern) -> some View {
        let head = model.definition(p)
        let isOperator = head.hasPrefix("\\DeclareMathOperator")
        return FlowLayout {
            if isOperator {
                Text(head)
            } else {
                Text("\\newcommand{\\\(model.name)}" + (p.arguments.isEmpty ? "" : "[\(p.arguments.count)]") + "{")
                    .foregroundStyle(.secondary)
                ForEach(Array(p.tokens(forced: model.forced).enumerated()), id: \.offset) { _, token in
                    TokenView(token: token) { model.toggle($0) }
                }
                Text("}").foregroundStyle(.secondary)
            }
        }
        .font(.callout.monospaced())
    }

    @ViewBuilder private var copies: some View {
        if model.loading {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Looking for copies…").foregroundStyle(.secondary)
            }
            .font(.callout)
        } else if !model.copies.isEmpty {
            DisclosureGroup(model.summary, isExpanded: $copiesShown) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(model.copies) { copy in
                            Toggle(isOn: Binding(get: { model.ticked.contains(copy.id) },
                                                 set: { if $0 { model.ticked.insert(copy.id) } else { model.ticked.remove(copy.id) } })) {
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    Text(copy.snippet).font(.callout.monospaced()).lineLimit(1)
                                    Spacer(minLength: 6)
                                    if copy.extra > 0 {
                                        Text("+\(copy.extra) \(copy.extra == 1 ? "argument" : "arguments")").foregroundStyle(.secondary)
                                    }
                                    Text("\(copy.place.source.file):\(copy.line)").monospaced().foregroundStyle(.secondary)
                                }
                                .font(.caption)
                            }
                            .toggleStyle(.checkbox)
                        }
                    }
                    .padding(.top, 4)
                }
                .frame(maxHeight: 160)
            }
            .font(.callout)
        }
    }
}

/// One part of the definition: plain text that a click makes an argument, or an argument (a
/// click on one made by hand makes it text again).
private struct TokenView: View {
    let token: Promote.Pattern.Token
    let toggle: (Int) -> Void
    @State private var hovered = false

    var body: some View {
        switch token {
        case .text(let s, let start):
            Text(s)
                .background(hovered && start != nil ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 3))
                .onHover { hovered = $0 }
                .onTapGesture { if let start { toggle(start) } }
        case .argument(let n, let start, let forced):
            Text("#\(n)")
                .fontWeight(.semibold)
                .foregroundStyle(.white)
                .padding(.horizontal, 3)
                .background(Color.green.opacity(forced && hovered ? 0.6 : 0.85), in: RoundedRectangle(cornerRadius: 3))
                .onHover { hovered = $0 }
                .onTapGesture { if forced, let start { toggle(start) } }
                .help(forced ? "Click to make this text again" : "Differs among the ticked copies")
        }
    }
}

/// Views side by side, wrapping onto a new row when the width runs out, like words.
struct FlowLayout: Layout {
    var rowSpacing: CGFloat = 2

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let frames = arrange(subviews, width: width)
        let used = frames.map(\.maxX).max() ?? 0, height = frames.map(\.maxY).max() ?? 0
        return CGSize(width: proposal.width ?? used, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, arrange(subviews, width: bounds.width)) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [CGRect] {
        var frames: [CGRect] = [], x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += row + rowSpacing; row = 0 }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width
            row = max(row, size.height)
        }
        return frames
    }
}
