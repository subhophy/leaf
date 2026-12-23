import SwiftUI

/// Code Cleanup of one project, for its sheet: what was found, and which pieces are chosen. What
/// was found stays until the sources change, so the sheet can be left and opened again.
@MainActor
final class CodeCleanup: ObservableObject {
    enum Phase {
        case looking, found
        /// Trying the chosen pieces together, before they go.
        case checking
        case failed(String)
    }
    @Published private(set) var phase = Phase.looking
    @Published private(set) var found = Cleanup()
    @Published var chosen: Set<CleanupItem.ID> = []
    /// Why the chosen pieces were not deleted.
    @Published private(set) var refusal: String?
    private var work: Task<Void, Never>?

    var chosenItems: [CleanupItem] { found.items.filter { chosen.contains($0.id) } }
    var isChecking: Bool { if case .checking = phase { return true } else { return false } }

    /// Look through the project, unless what was found still holds.
    func look(in root: URL, main: String, engine: TeXEngine, again: Bool = false) {
        stop()
        refusal = nil
        work = Task {
            let known = found.sources.texts
            if !again, case .found = phase, found.documents.first == main,
               await Task.detached(operation: { Cleanup.read(root) == known }).value { return }
            guard !Task.isCancelled else { return }
            phase = .looking
            do {
                let result = try await Cleanup.find(in: root, main: main, engine: engine)
                try Task.checkCancellation()
                found = result
                chosen = Set(result.items.filter(\.isSuggested).map(\.id))
                phase = .found
            } catch {
                guard !Task.isCancelled else { return }
                phase = .failed(error as? Cleanup.Failure == .doesNotTypeset(main)
                    ? "\((main as NSString).lastPathComponent) doesn’t typeset without errors. Fix those first: Leaf compares PDFs to know what is safe to delete."
                    : error.localizedDescription)
            }
        }
    }

    /// Try exactly the chosen pieces, then have `delete` delete them.
    func cleanUp(in root: URL, engine: TeXEngine, delete: @escaping ([CleanupItem], CleanupSources) -> Bool) {
        let items = chosenItems
        guard !items.isEmpty else { return }
        stop()
        refusal = nil
        phase = .checking
        work = Task {
            do {
                try await Cleanup.check(items, of: found, in: root, engine: engine)
                try Task.checkCancellation()
                phase = .found
                if !delete(items, found.sources) { refusal = "The project changed since it was checked. Check it again." }
            } catch {
                phase = .found
                if !Task.isCancelled { refusal = "The PDF would change without all of these together. Nothing was deleted." }
            }
        }
    }

    /// Stop what is running, and TeX with it.
    func stop() {
        work?.cancel()
        work = nil
        if isChecking { phase = .found }
    }
}

extension CleanupItem.Kind {
    var title: String {
        switch self {
        case .command: return "Commands"
        case .environment: return "Environments"
        case .package: return "Packages"
        case .reference: return "References"
        case .label: return "Labels"
        case .file: return "Files"
        }
    }
}

extension CleanupItem {
    var title: String { kind == .command ? "\\" + name : name }
    var place: String { line > 0 ? "\((file as NSString).lastPathComponent):\(line)" : "" }
    var note: String {
        if !isExact { return "Pages look the same, but the PDF file changes" }
        switch reason {
        case .onlyIn(let names): return "Only used in \(names.formatted())"
        case .hidden: return "Written, but never reaches the PDF"
        case .repeated(let first, let line): return "Already loaded in \((first as NSString).lastPathComponent):\(line)"
        case .unused:
            switch kind {
            case .reference: return "Never cited"
            case .label: return "Never referred to"
            case .file: return "Not read by any document here"
            default: return "Never used"
            }
        }
    }
}

extension CommandClash {
    var place: String { line > 0 ? "\((file as NSString).lastPathComponent):\(line)" : "" }
    var note: String {
        if winner == .project, loser == .project { return "You define it twice. The last one wins" }
        return "\(Self.name(winner)) replaces \(loser == .project ? "yours" : Self.name(loser) + "’s")"
    }
    static func name(_ source: CleanupTrace.Source) -> String {
        switch source {
        case .latex: return "LaTeX"
        case .project: return "Yours"
        case .package(let name): return name
        }
    }
}

/// Maintenance ▸ Code Cleanup: the code that never reaches the PDF, to delete all or some of, and
/// the commands two sides define.
struct CleanupSheet: View {
    @ObservedObject var cleanup: CodeCleanup
    @EnvironmentObject private var store: ProjectStore
    @Environment(\.dismiss) private var dismiss
    @State private var tab = Tab.unused
    @State private var selected: String?

    private enum Tab { case unused, clashes }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("Code Cleanup").font(.headline)
                Spacer()
                if case .looking = cleanup.phase {} else if case .failed = cleanup.phase {} else {
                    Picker("Show", selection: $tab) {
                        Text("Unused (\(cleanup.found.items.count))").tag(Tab.unused)
                        Text("Clashes (\(cleanup.found.clashes.count))").tag(Tab.clashes)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
            }
            switch cleanup.phase {
            case .looking:
                message { ProgressView(); Text("Typesetting copies of the project to see what its PDF needs…") }
            case .failed(let why):
                message { Text(why).multilineTextAlignment(.center).frame(maxWidth: 380) }
            case .found, .checking:
                if tab == .unused { unused } else { clashes }
            }
            footer
        }
        .padding(20)
        .frame(width: 640, height: 580)
        .onAppear { look() }
        .onDisappear { cleanup.stop() }
        .onChange(of: tab) { selected = nil }
    }

    private func look(again: Bool = false) {
        guard let root = store.root, let main = store.mainFile.flatMap(store.relativePath) else { return }
        store.saveNow()
        cleanup.look(in: root, main: main, engine: store.engine, again: again)
    }

    private func message<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 10) { content() }
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Unused

    @ViewBuilder private var unused: some View {
        if cleanup.found.items.isEmpty {
            message { Text("Everything here is used.") }
        } else {
            List(selection: $selected) {
                ForEach(CleanupItem.Kind.allCases, id: \.self) { kind in
                    let items = cleanup.found.items.filter { $0.kind == kind }
                    if !items.isEmpty {
                        Section {
                            ForEach(items) { item in row(item).tag(item.id) }
                        } header: {
                            Toggle(sources: items.map(isChosen), isOn: \.self) { Text(kind.title) }.toggleStyle(.checkbox)
                        }
                    }
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: false))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
            .disabled(cleanup.isChecking)
            detail
        }
    }

    private func row(_ item: CleanupItem) -> some View {
        HStack(spacing: 8) {
            Toggle(isOn: isChosen(item)) { Text(item.title).font(.body.monospaced()).lineLimit(1).truncationMode(.middle) }
                .toggleStyle(.checkbox)
                .frame(width: 190, alignment: .leading)
                .padding(.leading, 16)
            Text(item.note).foregroundStyle(.secondary).lineLimit(1).help(item.note)
            Spacer(minLength: 8)
            Text(item.place).foregroundStyle(.tertiary).monospacedDigit()
        }
    }

    private func isChosen(_ item: CleanupItem) -> Binding<Bool> {
        Binding { cleanup.chosen.contains(item.id) } set: { on in
            if on { cleanup.chosen.insert(item.id) } else { cleanup.chosen.remove(item.id) }
        }
    }

    // MARK: Clashes

    @ViewBuilder private var clashes: some View {
        if cleanup.found.clashes.isEmpty {
            message { Text("No command you use is defined twice.") }
        } else {
            List(cleanup.found.clashes, selection: $selected) { clash in
                HStack(spacing: 8) {
                    Text("\\" + clash.name).font(.body.monospaced()).frame(width: 190, alignment: .leading)
                    Text(clash.note).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(clash.place).foregroundStyle(.tertiary).monospacedDigit()
                }
                .tag(clash.id)
            }
            .listStyle(.inset(alternatesRowBackgrounds: false))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
            detail
        }
    }

    // MARK: The selected one

    /// The code of the selected piece, or what the two sides of a clash say, with a way to its place.
    private var detail: some View {
        let item = tab == .unused ? cleanup.found.items.first { $0.id == selected } : nil
        let clash = tab == .clashes ? cleanup.found.clashes.first { $0.id == selected } : nil
        return HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                if let item, item.kind != .file {
                    code(cleanup.found.sources.code(of: item))
                } else if let clash {
                    if !clash.now.isEmpty { code("\(CommandClash.name(clash.winner)): \(clash.now)") }
                    if !clash.was.isEmpty { code("\(CommandClash.name(clash.loser)): \(clash.was)") }
                    Text(clash.advice).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else if item == nil {
                    Text(tab == .unused ? "Select a piece to see its code." : "Select a command to see both meanings.").foregroundStyle(.tertiary)
                }
            }
            Spacer(minLength: 12)
            if let place = item.map({ ($0.file, $0.line) }) ?? clash.map({ ($0.file, $0.line) }) {
                Button("Show") {
                    dismiss()
                    store.goTo(file: place.0, line: place.1)
                }
                .controlSize(.small)
            }
        }
        .frame(height: 58, alignment: .top)
    }

    private func code(_ text: String) -> some View {
        Text(text).font(.callout.monospaced()).lineLimit(3).textSelection(.enabled)
    }

    // MARK: The buttons

    private var footer: some View {
        HStack(spacing: 10) {
            if case .looking = cleanup.phase {} else {
                Button("Check Again") { look(again: true) }.disabled(cleanup.isChecking)
            }
            Group {
                if cleanup.isChecking {
                    ProgressView().controlSize(.small)
                    Text("Comparing the PDF without them…")
                } else if let refusal = cleanup.refusal {
                    Text(refusal)
                } else if !cleanup.found.skipped.isEmpty, case .found = cleanup.phase {
                    Text("Left alone, as it doesn’t typeset: \(cleanup.found.skipped.formatted())")
                }
            }
            .font(.callout).foregroundStyle(.secondary).lineLimit(2)
            Spacer()
            Button(tab == .unused ? "Cancel" : "Done") { dismiss() }.keyboardShortcut(.cancelAction)
            if tab == .unused, case let count = cleanup.chosenItems.count, !cleanup.found.items.isEmpty {
                Button(count == 0 ? "Delete" : "Delete \(count) \(count == 1 ? "Item" : "Items")") {
                    guard let root = store.root else { return }
                    store.saveNow()
                    cleanup.cleanUp(in: root, engine: store.engine) { items, sources in
                        guard store.remove(items, from: sources) else { return false }
                        dismiss()
                        return true
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(count == 0 || cleanup.isChecking)
            }
        }
    }
}

extension CommandClash {
    /// What to do about it.
    var advice: String {
        switch (winner, loser) {
        case (.project, .project): return "Delete one of the two, or give it another name."
        case (.project, _): return "If you mean to replace it, \\renewcommand says so. Otherwise choose another name."
        case (.package(let a), .package(let b)): return "The one loaded last wins. To have \(b)’s, load it after \(a)."
        case (_, _): return "\\\(name) no longer gives what LaTeX’s own command gives."
        }
    }
}
