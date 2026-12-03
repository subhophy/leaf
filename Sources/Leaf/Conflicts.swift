import SwiftUI

/// A file changed both here and on Overleaf since the last sync, waiting for you to choose.
///
/// Your side is not stored: it is whatever the file holds when the conflict is shown (the
/// editor's text if the file is open), so edits made in the meantime are never left out.
/// Kept in `.leaf/conflicts.json` until resolved; Leaf neither uploads nor pulls the path till then.
struct SyncConflict: Codable, Identifiable, Equatable {
    var path: String
    /// The last version both sides had, if Leaf kept a copy of it. Needed to merge.
    var base: Data?
    /// Overleaf's version; nil when Overleaf deleted the file.
    var theirs: Data?
    var id: String { path }
}

/// Three-way merge of text, as `git merge-file` does it: `diff3 -m mine base theirs`.
enum Merge3 {
    /// The merged text, or nil when both sides changed the same lines.
    static func merge(mine: String, base: String, theirs: String) async -> String? {
        if mine == base || mine == theirs { return theirs }
        if theirs == base { return mine }
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("leaf-merge-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: dir) }
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let m = dir.appendingPathComponent("mine"), b = dir.appendingPathComponent("base"),
            t = dir.appendingPathComponent("theirs")
        guard (try? mine.write(to: m, atomically: true, encoding: .utf8)) != nil,
              (try? base.write(to: b, atomically: true, encoding: .utf8)) != nil,
              (try? theirs.write(to: t, atomically: true, encoding: .utf8)) != nil else { return nil }
        let r = await Shell.run("diff3", ["-m", m.path, b.path, t.path], cwd: dir)
        return r.status == 0 ? r.stdout : nil       // 1 = overlapping changes, 2 = trouble
    }
}

/// One row of a line diff between your version and Overleaf's.
struct DiffRow: Identifiable {
    enum Kind { case same, mine, theirs, gap }
    let id: Int
    let kind: Kind
    let text: String
    let mineLine: Int?
    let theirsLine: Int?
}

enum LineDiff {
    /// Line diff (Myers, via `CollectionDifference`), with unchanged runs longer than
    /// 2·`context` folded into a gap row.
    static func rows(mine: String, theirs: String, context: Int = 3) -> [DiffRow] {
        let a = mine.isEmpty ? [] : mine.components(separatedBy: "\n")
        let b = theirs.isEmpty ? [] : theirs.components(separatedBy: "\n")
        let diff = b.difference(from: a)
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in diff {
            switch change {
            case .remove(let o, _, _): removed.insert(o)
            case .insert(let o, _, _): inserted.insert(o)
            }
        }
        // Walk both sides; lines in neither set are the common subsequence, in order.
        var full: [(DiffRow.Kind, String, Int?, Int?)] = []
        var i = 0, j = 0
        while i < a.count || j < b.count {
            if i < a.count, removed.contains(i) { full.append((.mine, a[i], i + 1, nil)); i += 1 }
            else if j < b.count, inserted.contains(j) { full.append((.theirs, b[j], nil, j + 1)); j += 1 }
            else if i < a.count, j < b.count { full.append((.same, a[i], i + 1, j + 1)); i += 1; j += 1 }
            else { break }                                   // unreachable for a valid difference
        }
        // Keep `context` unchanged lines around each change.
        var keep = [Bool](repeating: false, count: full.count)
        for (k, r) in full.enumerated() where r.0 != .same {
            for q in max(0, k - context)...min(full.count - 1, k + context) { keep[q] = true }
        }
        var out: [DiffRow] = []
        var k = 0
        while k < full.count {
            if keep[k] {
                let r = full[k]
                out.append(DiffRow(id: out.count, kind: r.0, text: r.1, mineLine: r.2, theirsLine: r.3))
                k += 1
            } else {
                var e = k
                while e < full.count, !keep[e] { e += 1 }
                out.append(DiffRow(id: out.count, kind: .gap,
                                   text: "\(e - k) unchanged line\(e - k == 1 ? "" : "s")",
                                   mineLine: nil, theirsLine: nil))
                k = e
            }
        }
        return out
    }
}

/// Everything the sheet shows for one conflict, worked out off the main thread.
struct ConflictReview {
    let conflict: SyncConflict
    let mine: Data?
    let isText: Bool
    let rows: [DiffRow]
    let merged: String?
    let note: String

    var identical: Bool { mine == conflict.theirs }

    static func make(_ c: SyncConflict, mine: Data?) async -> ConflictReview {
        func text(_ d: Data?) -> String?? { d.map { String(data: $0, encoding: .utf8) } }  // .some(nil) = not text
        let m = text(mine), t = text(c.theirs), b = text(c.base)
        let isText = m != .some(nil) && t != .some(nil)
        guard isText else {
            return ConflictReview(conflict: c, mine: mine, isText: false, rows: [], merged: nil,
                                  note: "This file isn't text, so Leaf can't show the differences. Choose which version to keep.")
        }
        let mineText = (m ?? nil) ?? "", theirsText = (t ?? nil) ?? ""
        let rows = await Task.detached(priority: .userInitiated) {
            LineDiff.rows(mine: mineText, theirs: theirsText)
        }.value
        var merged: String?
        let note: String
        if mine == nil {
            note = "You deleted this file here, and Overleaf changed it. Keep Mine deletes it on Overleaf too."
        } else if c.theirs == nil {
            note = "Overleaf deleted this file, and you changed it here. Use Overleaf's deletes it here too."
        } else if let baseText = b ?? nil {
            merged = await Merge3.merge(mine: mineText, base: baseText, theirs: theirsText)
            note = merged != nil
                ? "Your changes and Overleaf's touch different lines, so Merge Both keeps all of them."
                : "Both versions changed the same lines, so they can't be merged automatically. Choose one; "
                  + "you can select and copy lines from the other above first."
        } else {
            note = "Leaf has no copy of the last version you both shared, so it can't tell whose change is whose "
                + "and can't merge. Choose one; you can select and copy lines from the other above first."
        }
        return ConflictReview(conflict: c, mine: mine, isText: true, rows: rows, merged: merged, note: note)
    }
}

/// Shows the first open conflict as a diff and asks which version to keep.
struct ConflictSheet: View {
    @EnvironmentObject var store: ProjectStore
    @ObservedObject var sync: SyncEngine
    @Environment(\.dismiss) private var dismiss
    @State private var review: ConflictReview?

    private var current: SyncConflict? { sync.conflicts.first }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let c = current {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\((c.path as NSString).lastPathComponent) changed here and on Overleaf")
                            .font(.title3.weight(.medium))
                        Text(verbatim: c.path).font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if sync.conflicts.count > 1 {
                        Text("1 of \(sync.conflicts.count)").foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 16) {
                    legend("Only in yours", Self.mineTint)
                    legend("Only in Overleaf's", Self.theirsTint)
                }
                .font(.callout)

                Group {
                    if let review, review.conflict == c {
                        if review.isText { diffList(review.rows) } else { placeholder("No preview") }
                    } else {
                        placeholder(nil)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(nsColor: .separatorColor)))

                Text(review?.conflict == c ? review!.note : " ")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack {
                    Button("Decide Later") { dismiss() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Group {
                        Button("Keep Mine") { choose(review?.mine) }
                        Button("Use Overleaf's") { choose(c.theirs) }
                    }
                    .disabled(review?.conflict != c)
                    Button("Merge Both") { choose(review?.merged.map { Data($0.utf8) }) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(review?.conflict != c || review?.merged == nil)
                }
            }
        }
        .padding(20)
        .frame(minWidth: 760, idealWidth: 860, minHeight: 520, idealHeight: 620)
        .task(id: current) {
            guard let c = current else { dismiss(); return }
            let r = await ConflictReview.make(c, mine: store.currentContents(of: c))
            guard c == current else { return }
            if r.identical { store.resolve(c, keeping: c.theirs); return }   // the two already agree
            review = r
        }
    }

    private func choose(_ content: Data?) {
        guard let c = current, review?.conflict == c else { return }
        review = nil
        store.resolve(c, keeping: content)
    }

    static let mineTint = Color.orange.opacity(0.22)
    static let theirsTint = Color.green.opacity(0.22)

    private func legend(_ s: String, _ c: Color) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2).fill(c).frame(width: 12, height: 12)
            Text(s).foregroundStyle(.secondary)
        }
    }

    private func placeholder(_ s: String?) -> some View {
        ZStack { if let s { Text(s).foregroundStyle(.tertiary) } else { ProgressView() } }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func diffList(_ rows: [DiffRow]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(rows) { r in
                    if r.kind == .gap {
                        Text("⋯ \(r.text)")
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 3).padding(.leading, 96)
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 0) {
                            Text(r.mineLine.map { "\($0)" } ?? "").frame(width: 40, alignment: .trailing)
                                .foregroundStyle(.tertiary)
                            Text(r.theirsLine.map { "\($0)" } ?? "").frame(width: 40, alignment: .trailing)
                                .foregroundStyle(.tertiary)
                            Text(r.kind == .mine ? " − " : r.kind == .theirs ? " + " : "   ")
                                .foregroundStyle(.secondary)
                            Text(verbatim: r.text.isEmpty ? " " : r.text)      // long lines wrap
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .background(r.kind == .mine ? Self.mineTint : r.kind == .theirs ? Self.theirsTint : .clear)
                    }
                }
            }
            .font(.system(.callout, design: .monospaced))
            .padding(.vertical, 6)
        }
    }
}
