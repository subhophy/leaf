import Foundation

/// A text document as Overleaf's real-time server has it at one version, and the edits that change it
/// there. An edit says where and what, so the server fits it around whatever others typed meanwhile;
/// an upload would put a whole text in place of theirs.
///
/// Overleaf sends one of two forms, chosen per project:
///   • ShareJS text: an array of lines, each as its UTF-8 bytes (see `decodeSocketLine`);
///   • history-ot:   an object {content, comments, trackedChanges}. `content` is the whole text,
///                   but it still holds text under tracked deletion, listed in trackedChanges as
///                   {range: {pos, length}, tracking: {type: "delete"}} with UTF-16 offsets.
///                   That text is left out here, so both forms give what Overleaf compiles.
struct OverleafDoc {
    let id: String
    let version: Int
    let text: String
    /// The pieces of a history-ot document's content, by UTF-16 length; nil for ShareJS text.
    private let runs: [(length: Int, hidden: Bool)]?

    /// `ack` is joinDoc's answer: [err, snapshot, version, updates, ranges, type].
    init?(id: String, ack: [Any]) {
        guard ack.count > 2, let version = ack[2] as? Int else { return nil }
        self.id = id
        self.version = version
        if let lines = ack[1] as? [String] {
            text = lines.map(Self.decodeSocketLine).joined(separator: "\n")
            runs = nil
            return
        }
        guard let doc = ack[1] as? [String: Any], let content = doc["content"] as? String else { return nil }
        let whole = content as NSString, shown = NSMutableString(string: "")
        var runs: [(length: Int, hidden: Bool)] = [], at = 0
        let deleted = (doc["trackedChanges"] as? [[String: Any]] ?? []).compactMap { change -> Range<Int>? in
            guard (change["tracking"] as? [String: Any])?["type"] as? String == "delete",
                  let range = change["range"] as? [String: Any], let pos = range["pos"] as? Int,
                  let length = range["length"] as? Int, pos >= 0, length > 0, pos + length <= whole.length else { return nil }
            return pos..<(pos + length)
        }
        for r in deleted.sorted(by: { $0.lowerBound < $1.lowerBound }) + [whole.length..<whole.length] where r.lowerBound >= at {
            shown.append(whole.substring(with: NSRange(at..<r.lowerBound)))
            runs += [(r.lowerBound - at, false), (r.count, true)]
            at = r.upperBound
        }
        text = shown as String
        self.runs = runs
    }

    /// The operation that turns `text` into `new`, as the web editor sends it with "applyOtUpdate"; empty
    /// if they are the same. Nil if `new` brings a character outside Unicode's first plane, such as 𝔸 or an
    /// emoji: Overleaf takes those in a new file, but spoils or refuses them in an edit.
    func operation(to new: String) -> [Any]? {
        let old = Array(text.utf16)
        // Overleaf keeps only "\n" between lines.
        let new = new.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        func isRare(_ e: LineEdit) -> Bool { e.new.utf16.contains(where: UTF16.isSurrogate) }
        let edits = LineEdit.between(text, new).map { $0.trimmed(in: old) }
            .flatMap { isRare($0) ? $0.split(in: old) : [$0] }          // such a character that was there stays there
        guard !edits.contains(where: isRare) else { return nil }
        return edits.isEmpty ? [] : runs.map { [Self.history(edits, runs: $0)] } ?? Self.shareJS(edits, old)
    }

    /// Components {d or i: text, p: offset}, each on the text the ones before it leave.
    private static func shareJS(_ edits: [LineEdit], _ old: [UInt16]) -> [Any] {
        var op: [[String: Any]] = [], shift = 0
        for e in edits {
            let place = e.old.lowerBound + shift
            if !e.old.isEmpty { op.append(["d": String(decoding: old[e.old], as: UTF16.self), "p": place]) }
            if !e.new.isEmpty { op.append(["i": e.new, "p": place]) }
            shift += e.new.utf16.count - e.old.count
        }
        return op
    }

    /// One walk through the whole content: a number keeps so many units, a negative one removes them, and
    /// a string goes in. Text under tracked deletion is always kept.
    private static func history(_ edits: [LineEdit], runs: [(length: Int, hidden: Bool)]) -> [String: Any] {
        var op: [Any] = [], runs = runs[...], at = 0
        func add(_ n: Int) {
            if let last = op.last as? Int, (last < 0) == (n < 0) { op[op.count - 1] = last + n } else if n != 0 { op.append(n) }
        }
        func walk(_ count: Int, removing: Bool = false) {
            var left = count
            while left > 0, let run = runs.popFirst() {
                let n = run.hidden ? run.length : min(left, run.length)
                add(removing && !run.hidden ? -n : n)
                if !run.hidden { left -= n }
                if n < run.length { runs = [(run.length - n, false)] + runs }
            }
        }
        for e in edits {
            walk(e.old.lowerBound - at)
            if !e.new.isEmpty { op.append(e.new) }
            walk(e.old.count, removing: true)
            at = e.old.upperBound
        }
        for run in runs { add(run.length) }
        return ["textOperation": op]
    }

    /// The real-time server sends each ShareJS line as its UTF-8 bytes, one per character
    /// (`unescape(encodeURIComponent(line))`); undo that.
    static func decodeSocketLine(_ s: String) -> String {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(s.unicodeScalars.count)
        for u in s.unicodeScalars {
            guard u.value < 256 else { return s }          // not encoded that way after all
            bytes.append(UInt8(u.value))
        }
        return String(bytes: bytes, encoding: .utf8) ?? s
    }
}
