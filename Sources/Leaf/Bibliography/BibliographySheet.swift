import SwiftUI

/// Maintenance ▸ Check Bibliography: what is wrong with the references, once the document is
/// typeset, the worst first, to fix all or some of. A click opens the place, where the card has the
/// other fixes.
struct BibliographySheet: View {
    @EnvironmentObject private var store: ProjectStore
    @Environment(\.dismiss) private var dismiss
    @State private var chosen: Set<CompileIssue.ID> = []
    /// What you unticked, which stays so when the document is typeset again, wherever it is then.
    @State private var unticked: Set<[String]> = []
    @State private var mending: Task<Void, Never>?
    /// What became of the last fixes.
    @State private var outcome: String?

    private struct Group: Identifiable {
        let rank: ReferenceIssue.Rank, kind: ReferenceIssue.Kind, issues: [CompileIssue]
        var id: Int { rank.rawValue * 100 + kind.rawValue }
        var title: String {
            switch (rank, kind) {
            case (.breaks, _): return "Stops the typesetting"
            case (.misprints, .entry): return "Entries and citations"
            case (.misprints, .names): return "Names printed wrongly"
            case (.misprints, .formulas): return "Formulas printed wrongly"
            case (.misprints, .capitals): return "Capitals printed small"
            case (.misprints, .details): return "Numbers, dates and links printed wrongly"
            case (.misprints, .missing): return "Parts missing in print"
            case (.untidy, .names): return "To tidy: names"
            case (.untidy, .formulas): return "To tidy: formulas"
            case (.untidy, .capitals): return "To tidy: capitals"
            case (.untidy, _): return "To tidy: journals, numbers and links"
            }
        }
    }

    private var found: [CompileIssue] { store.issues.filter { $0.reference != nil } + store.untidyReferences }

    private var groups: [Group] {
        let ranked = Dictionary(grouping: found) { i -> [Int] in
            let r = i.reference!
            return r.rank == .breaks ? [0, 0] : [r.rank.rawValue, r.rank == .untidy && (r.kind == .missing || r.kind == .entry) ? ReferenceIssue.Kind.details.rawValue : r.kind.rawValue]
        }
        return ranked.map { Group(rank: ReferenceIssue.Rank(rawValue: $0.key[0])!, kind: ReferenceIssue.Kind(rawValue: $0.key[1])!, issues: $0.value.sorted { ($0.file, $0.line) < ($1.file, $1.line) }) }.sorted { $0.id < $1.id }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Bibliography").font(.headline)
            if store.isCompiling {
                message { ProgressView(); Text("Typesetting, to see how each reference prints…") }
            } else if found.isEmpty {
                message {
                    Text(store.issues.contains { $0.severity == .error }
                         ? "The document doesn’t typeset without errors. Fix those first, then check again."
                         : "No problems found in the references.")
                }
            } else { list }
            footer
        }
        .padding(20)
        .frame(width: 720, height: 580)
        .onAppear(perform: suggest)
        .onChange(of: found.map(\.id)) { suggest() }
        .onDisappear { mending?.cancel() }
    }

    /// Tick what prints wrongly and has one clear fix. Matters of taste, and guesses, are yours to tick.
    private func suggest() {
        chosen = Set(found.filter { !$0.fixes.isEmpty && $0.reference!.rank < .untidy && !$0.reference!.isGuess && !unticked.contains(name(of: $0)) }.map(\.id))
    }

    private func name(of issue: CompileIssue) -> [String] { [issue.file, issue.reference?.key ?? "", issue.message] }

    private var list: some View {
        List {
            ForEach(groups) { group in
                Section {
                    ForEach(group.issues) { row($0) }
                } header: {
                    let fixable = group.issues.filter { !$0.fixes.isEmpty }
                    if fixable.isEmpty { Text("\(group.title) (\(group.issues.count))") } else {
                        Toggle(sources: fixable.map(isChosen), isOn: \.self) { Text("\(group.title) (\(group.issues.count))") }.toggleStyle(.checkbox)
                    }
                }
            }
        }
        .listStyle(.inset(alternatesRowBackgrounds: false))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
        .disabled(mending != nil)
    }

    private func row(_ issue: CompileIssue) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Toggle("Fix", isOn: isChosen(issue)).toggleStyle(.checkbox).labelsHidden()
                .opacity(issue.fixes.isEmpty ? 0 : 1).disabled(issue.fixes.isEmpty)
            Button { dismiss(); store.reveal(issue) } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(issue.message).lineLimit(2)
                        if let fix = issue.fixes.first?.first {
                            (Text(fix.action.map { $0 + " " } ?? "") + Text(fix.label).font(.callout.monospaced())
                                + Text(issue.fixes.count > 1 ? "  (or another way)" : "")).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 10)
                    Text(issue.reference?.key.isEmpty == false ? issue.reference!.key : issue.file).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: 170, alignment: .trailing)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("Show it in \(issue.file)")
        }
    }

    private func isChosen(_ issue: CompileIssue) -> Binding<Bool> {
        Binding { chosen.contains(issue.id) } set: { on in
            if on { chosen.insert(issue.id); unticked.remove(name(of: issue)) } else { chosen.remove(issue.id); unticked.insert(name(of: issue)) }
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if mending != nil {
                ProgressView().controlSize(.small)
                Text("Trying the fixes on a copy…").foregroundStyle(.secondary)
            } else if let outcome, !store.isCompiling { Text(outcome).font(.callout).foregroundStyle(.secondary).lineLimit(2) }
            Spacer()
            Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            // It keeps its place while the document is typeset, or Done would move under the pointer.
            if store.isCompiling || found.contains(where: { !$0.fixes.isEmpty }) {
                let count = store.isCompiling ? 0 : found.filter { chosen.contains($0.id) }.count
                Button(action: mend) { Text(count == 0 ? "Fix" : "Fix \(count)").frame(minWidth: 40) }
                    .keyboardShortcut(.defaultAction).disabled(count == 0 || mending != nil)
            }
        }
    }

    private func mend() {
        let issues = found.filter { chosen.contains($0.id) }
        outcome = nil
        mending = Task {
            let left = await store.mend(issues)
            mending = nil
            guard !Task.isCancelled else { return }
            guard let left else { outcome = "Nothing was changed: the project changed meanwhile, or TeX couldn’t run."; return }
            let made = issues.count - left.count
            outcome = left.isEmpty ? "Fixed \(made). ⌘Z in the editor brings them back." : "Fixed \(made). \(left.count) didn’t work together with the others, and \(left.count == 1 ? "is" : "are") still in the list."
        }
    }

    private func message<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 10) { content() }
            .foregroundStyle(.secondary).multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
