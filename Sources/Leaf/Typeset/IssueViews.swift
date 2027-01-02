import SwiftUI

extension CompileIssue.Severity {
    var symbol: String {
        switch self {
        case .error: return "xmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .layout: return "arrow.left.and.right.square"
        }
    }
    func color(_ s: Signals) -> NSColor {
        switch self {
        case .error: return s.error
        case .warning: return s.warning
        case .layout: return s.note
        }
    }
    var title: String {
        switch self {
        case .error: return "Errors"
        case .warning: return "Warnings"
        case .layout: return "Layout"
        }
    }
}

/// The message, with the exact text it points at when the message doesn't already name it
/// ("Undefined control sequence \fracc").
private struct IssueHeadline: View {
    let issue: CompileIssue
    var body: some View {
        let shown = issue.token.flatMap { t in
            t.count <= 40 && !issue.message.contains(t) && issue.severity == .error ? t : nil
        }
        (Text(issue.message) + Text(shown.map { "  " + $0 } ?? "").font(.body.monospaced()))
    }
}

private struct SeverityIcon: View {
    let severity: CompileIssue.Severity
    @Environment(\.signals) private var signals
    var body: some View { Image(systemName: severity.symbol).foregroundStyle(Color(nsColor: severity.color(signals))) }
}

// MARK: - Title bar

/// Beside Typeset: how many errors and warnings the last typeset had (or, with neither, layout
/// issues), how many to-dos the source has, and how many comments and tracked changes, which opens the list of all of them.
struct IssuesButton: View {
    @EnvironmentObject var store: ProjectStore
    @ObservedObject var reviewing: Reviewing
    @Environment(\.signals) private var signals
    @State private var listShown = false

    private var counts: [(CompileIssue.Severity, Int)] {
        let all = CompileIssue.Severity.allCases.map { s in (s, store.issues.filter { $0.severity == s }.count) }
            .filter { $0.1 > 0 }
        let serious = all.filter { $0.0 != .layout }
        return serious.isEmpty ? all : serious
    }

    var body: some View {
        let reviews = reviewing.counts
        if !store.issues.isEmpty || !store.todos.isEmpty || reviews.comments + reviews.changes > 0 {
            Button { listShown.toggle() } label: {
                HStack(spacing: 8) {
                    ForEach(counts, id: \.0) { s, n in
                        HStack(spacing: 3) { SeverityIcon(severity: s); Text("\(n)").monospacedDigit() }
                    }
                    if !store.todos.isEmpty {
                        count("circle", signals.warning, store.todos.items.count)
                    }
                    if reviews.comments > 0 { count("text.bubble", signals.warning, reviews.comments) }
                    if reviews.changes > 0 { count("plusminus", signals.added, reviews.changes) }
                }
                .font(.body)
                .fixedSize()                                        // no number is ever cut
                .padding(.horizontal, TitlebarHover.textInset - 6)
            }
            .buttonStyle(TitlebarButtonStyle())
            .help("Issues from the last typeset, to-dos, comments and tracked changes")
            .titlebarPopover(isPresented: $listShown) {
                IssueList { listShown = false }.environmentObject(store)
            }
        }
    }

    private func count(_ symbol: String, _ color: NSColor, _ n: Int) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol).foregroundStyle(Color(nsColor: color))
            Text("\(n)").monospacedDigit()
        }
    }
}

/// Every issue of the last typeset, by kind, then the to-dos, comments and tracked changes; a click opens its place, with its card.
struct IssueList: View {
    @EnvironmentObject var store: ProjectStore
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ViewThatFits(in: .vertical) {
                rows
                ScrollView { rows }
            }
            .frame(maxHeight: 380)
            Divider()
            HStack {
                let setup = store.todos.setup
                if setup.canSwitch {
                    Toggle("Show To-Dos in PDF", isOn: Binding(get: { setup.showsAny }, set: { store.setTodosShown($0) }))
                        .toggleStyle(.checkbox)
                        .help("Writes each to-do package's own option in your source, so every LaTeX typesets the same")
                }
                Spacer()
                if !store.log.isEmpty { Button("Show Full Log") { dismiss(); store.showLog = true } }
            }
            .padding(10)
        }
        .frame(width: 420)
        .focusEffectDisabled()      // see IssueCard
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(CompileIssue.Severity.allCases, id: \.self) { s in
                let items = store.issues.filter { $0.severity == s }
                if !items.isEmpty {
                    Text(s.title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        .padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 2)
                    ForEach(items) { issue in
                        IssueRow(issue: issue) { dismiss(); store.reveal(issue) }
                    }
                }
            }
            TodoRows(dismiss: dismiss)
            ReviewRows(reviewing: store.sync.live.reviewing, dismiss: dismiss)
        }
        .padding(6)
    }
}

struct IssueRow: View {
    let issue: CompileIssue
    let open: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: open) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                SeverityIcon(severity: issue.severity).font(.caption)
                IssueHeadline(issue: issue).lineLimit(2)
                Spacer(minLength: 10)
                if !issue.file.isEmpty {
                    Text(issue.line > 0 ? "\(issue.file):\(issue.line)" : issue.file)
                        .font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .contentShape(Rectangle())
            .background(hovered ? Color.primary.opacity(0.07) : .clear, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

// MARK: - The card

/// An issue's file as the editor has it, where its line is now, and a way to replace a line
/// (one undoable edit).
struct IssueLine {
    /// The issue's line, 1-based in its file.
    let number: Int
    /// The lines around it (enough for any fix), the first being line `first` of the file:
    /// a card costs the same in a long file as in a short one.
    let lines: [String]
    let first: Int
    let replace: (IssueFix) -> Void

    /// Lines around it this many either side.
    static let reach = 50
}

/// An issue beside its place in the text (the popover points there): TeX's message and, below
/// it, up to three fixes TeX has confirmed (see `ProjectStore.fixes`). The full log is in the title-bar list.
struct IssueCard: View {
    let issue: CompileIssue
    let line: IssueLine?
    let find: (CompileIssue, IssueLine) async -> [IssueFix]
    /// Makes a fix in another file than the issue's.
    let applyElsewhere: (IssueFix, String) -> Void
    let close: () -> Void
    @State private var fixes: [IssueFix]?

    private var checking: Bool { fixes == nil && line != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                SeverityIcon(severity: issue.severity)
                IssueHeadline(issue: issue).font(.body.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                if checking { ProgressView().controlSize(.mini).help("Checking for a fix") }
            }
            if let fixes, !fixes.isEmpty {
                // Side by side, or one under another when long excerpts don't fit.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) { buttons(fixes) }
                    VStack(alignment: .leading, spacing: 4) { buttons(fixes) }
                }
                .padding(.leading, 20)
            } else if fixes != nil, issue.box?.horizontal == true {
                Text("None of the edits Leaf tried cleared this. Rewording the text here usually does.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.leading, 20)
            }
        }
        .modifier(Narrowest(maxWidth: 400))
        .padding(12)
        // Opened by a click or ⌘', it is read rather than typed into. With keyboard navigation on,
        // its window gives the first control focus as it opens, and the ring would flash there.
        .focusEffectDisabled()
        .task { if let line { fixes = await find(issue, line) } }
    }

    private func buttons(_ fixes: [IssueFix]) -> some View {
        ForEach(fixes, id: \.line) { fix in
            // The font goes on the label: a push button keeps the system font set on itself.
            Button {
                if let file = fix.file { applyElsewhere(fix, file) } else { line?.replace(fix) }
                close()
            } label: {
                Text(fix.action.map { $0 + " " } ?? "") + Text(fix.label).font(.body.monospaced())
                    + Text(fix.others > 0 ? "  clears \(fix.others) more" : "").foregroundColor(.secondary)
            }
                .keyboardShortcut(fix == fixes.first ? .defaultAction : nil)
        }
    }
}

/// Its content as narrow as it likes, up to `maxWidth`, wrapping beyond it. (A popover sizes to
/// its content's ideal size, where `.frame(maxWidth:)` would clip long text rather than wrap it.)
private struct Narrowest: ViewModifier, Layout {
    let maxWidth: CGFloat

    func body(content: Content) -> some View { self { content } }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let width = min(content.sizeThatFits(.unspecified).width, proposal.width ?? maxWidth, maxWidth)
        return content.sizeThatFits(ProposedViewSize(width: width, height: nil))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}
