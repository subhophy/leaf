import SwiftUI

/// Maintenance ▸ Look Up Reference Online: where an entry differs from what Crossref or arXiv
/// says of its work, to take over all or some of it.
struct LookupSheet: View {
    let query: BibQuery
    @EnvironmentObject private var store: ProjectStore
    @Environment(\.dismiss) private var dismiss
    @State private var phase = Phase.asking
    @State private var chosen: Set<String> = []
    @State private var changed = false
    /// What the document lacks for the formulas in a field, and the fields it can't print.
    @State private var needs: [String] = []
    @State private var unprintable: Set<String> = []

    private var number: BibNumber { query.numbers[0] }

    private enum Phase {
        case asking, failed(String)
        case found(BibComparison, notices: [String])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(query.entry.key).font(.headline)
                Text("\(number.service), by \(number.value)").font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
            .lineLimit(1).truncationMode(.middle)
            switch phase {
            case .asking: message { ProgressView(); Text("Asking \(query.numbers.count > 1 ? "Crossref and arXiv" : number.service)…") }
            case .failed(let why): message { Text(why).frame(maxWidth: 380) }
            case .found(let comparison, let notices):
                ForEach(notices, id: \.self) { Label($0, systemImage: "exclamationmark.circle").textSelection(.enabled) }
                if comparison.differences.isEmpty { message { Text("The entry says the same as \(number.service).") } } else { list(comparison.differences) }
            }
            footer
        }
        .padding(20)
        .frame(width: 600, height: 460)
        .task { await ask() }
    }

    private func ask() async {
        do {
            let record = try await number.lookUp()
            var comparison = BibComparison(query.entry, in: query.file, with: record, from: number, isBiblatex: query.isBiblatex), notices = record.notices
            // What the second adds is no reason to fail.
            if let next = query.numbers.dropFirst().first, record.notices.isEmpty || number.service == "Crossref", let more = try? await next.lookUp() {
                let both = comparison.adding(more, from: next, to: query.entry, in: query.file)
                comparison = both.comparison
                notices += both.notice.map { [$0] } ?? []
            }
            let coded = comparison.differences.filter { $0.canTake && $0.theirs.contains("$") }
            if !coded.isEmpty, let proof = await store.proof(of: coded.map(\.theirs)) {
                needs = proof.needs
                unprintable = Set(proof.failures.map { coded[$0].id })
            }
            chosen = Set(comparison.differences.filter { $0.canTake && !unprintable.contains($0.id) }.map(\.id))
            phase = .found(comparison, notices: notices)
        } catch { if !Task.isCancelled { phase = .failed(error.localizedDescription) } }
    }

    private func list(_ differences: [BibComparison.Difference]) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(differences) { d in
                    Toggle(isOn: Binding { chosen.contains(d.id) } set: { if $0 { chosen.insert(d.id) } else { chosen.remove(d.id) } }) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(d.field).font(.body.weight(.medium))
                            if !d.yours.isEmpty { Text(d.yours).foregroundStyle(.secondary).strikethrough(chosen.contains(d.id)) }
                            Text(d.theirs)
                            if let note = note(d) { Text(note).font(.callout).foregroundStyle(.secondary) }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .toggleStyle(.checkbox)
                    .disabled(!d.canTake)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
        }
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
    }

    private func note(_ d: BibComparison.Difference) -> String? {
        if !d.canTake { return "Has a formula Leaf can’t write in LaTeX, so change it by hand." }
        if unprintable.contains(d.id) { return "TeX can’t typeset this in your document as it is." }
        return needs.isEmpty || !d.theirs.contains("$") ? nil : "Also adds \(needs.map(Preamble.loading).joined(separator: " and ")) to your document, for the formulas."
    }

    /// The packages that the chosen fields need.
    private func packages(_ differences: [BibComparison.Difference]) -> [String] {
        differences.contains { chosen.contains($0.id) && $0.theirs.contains("$") } ? needs : []
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if changed { Text("The file changed meanwhile. Look it up again.").font(.callout).foregroundStyle(.secondary) }
            Spacer()
            if case .found(let comparison, _) = phase, !comparison.differences.isEmpty {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Update Entry") {
                    if store.update(query, with: comparison.differences.filter { chosen.contains($0.id) }, loading: packages(comparison.differences)) { dismiss() } else { changed = true }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(chosen.isEmpty)
            } else {
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
    }

    private func message<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 10) { content() }
            .foregroundStyle(.secondary).multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
