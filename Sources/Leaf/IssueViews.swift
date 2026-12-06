import SwiftUI

extension CompileIssue.Severity {
    var symbol: String {
        switch self {
        case .error: return "xmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .layout: return "arrow.left.and.right.square"
        }
    }
    var color: NSColor {
        switch self {
        case .error: return .systemRed
        case .warning: return .systemOrange
        case .layout: return .secondaryLabelColor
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

extension CompileIssue {
    /// Where it is, in words: "main.tex, line 41, column 9".
    var place: String {
        guard !file.isEmpty else { return "No place given in the log" }
        guard line > 0 else { return file }
        return "\(file), line \(line)" + (column.map { ", column \($0)" } ?? "")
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
    var body: some View { Image(systemName: severity.symbol).foregroundStyle(Color(nsColor: severity.color)) }
}

// MARK: - Title bar

/// Beside Typeset, after a typeset with issues: how many errors and warnings (or, with neither,
/// layout issues) there are, which opens the list of all of them.
struct IssuesButton: View {
    @EnvironmentObject var store: ProjectStore
    @State private var listShown = false

    private var counts: [(CompileIssue.Severity, Int)] {
        let all = CompileIssue.Severity.allCases.map { s in (s, store.issues.filter { $0.severity == s }.count) }
            .filter { $0.1 > 0 }
        let serious = all.filter { $0.0 != .layout }
        return serious.isEmpty ? all : serious
    }

    var body: some View {
        if !store.issues.isEmpty {
            Button { listShown.toggle() } label: {
                HStack(spacing: 8) {
                    ForEach(counts, id: \.0) { s, n in
                        HStack(spacing: 3) { SeverityIcon(severity: s); Text("\(n)").monospacedDigit() }
                    }
                }
                .font(.body)
                .padding(.horizontal, TitlebarHover.textInset - 6)
            }
            .buttonStyle(TitlebarButtonStyle())
            .help("Issues from the last typeset")
            .popover(isPresented: $listShown, arrowEdge: .bottom) {
                IssueList { listShown = false }.environmentObject(store)
            }
        }
    }
}

/// Every issue of the last typeset, by kind; a click opens its place, with its card.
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
                Spacer()
                Button("Show Full Log") { dismiss(); store.showLog = true }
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
        }
        .padding(6)
    }
}

private struct IssueRow: View {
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

/// An issue in full, beside its place in the text: TeX's message and the exact place, a fix that
/// is known to work when one is found (`IssueAdvisor`), and TeX's own help, folded.
struct IssueCard: View {
    let issue: CompileIssue
    let line: IssueLine?
    @ObservedObject var advisor: IssueAdvisor
    let showLog: () -> Void
    let close: () -> Void

    private var state: IssueAdvisor.State? { line.flatMap { advisor.state(issue, $0) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    SeverityIcon(severity: issue.severity)
                    IssueHeadline(issue: issue).font(.headline).fixedSize(horizontal: false, vertical: true)
                }
                Text(issue.place).font(.caption).foregroundStyle(.secondary)
            }
            if case .found(let fixes, let byModel) = state, let line {
                if byModel, let fix = fixes.first {
                    FixPreview(old: line.text(at: fix.number) ?? "", new: fix.line)
                    Text("\(Image(systemName: "apple.intelligence")) Apple Intelligence; typesets without this error")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    HStack(spacing: 6) {
                        Text("Did you mean")
                        ForEach(fixes, id: \.line) { fix in
                            Button(fix.label) { apply(fix) }.font(.body.monospaced())
                                .keyboardShortcut(fixes.count == 1 ? .defaultAction : nil)
                        }
                    }
                }
            } else if state == .working {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Looking for a fix…").foregroundStyle(.secondary)
                }
                .font(.callout)
            }
            // TeX's help is written for its interactive prompt, so it stays folded away.
            if !issue.help.isEmpty {
                DisclosureGroup("TeX's explanation") {
                    Text(issue.help).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .padding(.top, 4)
                }
                .font(.callout)
            }
            HStack {
                Spacer()
                Button("Show Log", action: showLog)
                if case .found(let fixes, true) = state, let fix = fixes.first {
                    Button("Apply Fix") { apply(fix) }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(14)
        .frame(width: 400, alignment: .leading)
        // Opened by a click or ⌘', it is read rather than typed into. With keyboard navigation on,
        // its window gives the first control focus as it opens, and the ring would flash there.
        .focusEffectDisabled()
        .task { if let line { advisor.advise(issue, line: line) } }
    }

    private func apply(_ fix: IssueFix) {
        line?.replace(fix.number, fix.line)
        close()
    }
}

/// A suggested fix: the line before and after.
private struct FixPreview: View {
    let old: String
    let new: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("− " + old.trimmingCharacters(in: .whitespaces)).foregroundStyle(.secondary)
            Text("+ " + new.trimmingCharacters(in: .whitespaces))
        }
        .font(.callout.monospaced())
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
    }
}
