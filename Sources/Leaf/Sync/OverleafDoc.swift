import Foundation

/// A text document as Overleaf's real-time server has it at one version, and the edits that change it
/// there. An edit says where and what, so the server fits it around whatever others typed meanwhile;
/// an upload would put a whole text in place of theirs.
///
/// Overleaf sends one of two forms, chosen per project:
///   • ShareJS text: an array of lines, each as its UTF-8 bytes (see `decodeSocketLine`);
///   • history-ot:   an object {content, comments, trackedChanges} (`HistoryText`). `content` is the whole
///                   text, but it still holds what is deleted as a tracked change. That is left out
///                   here, so both forms give what Overleaf compiles.
/// The first form keeps its tracked changes and comments beside the text (`TrackedRanges`), the second in it.
struct OverleafDoc {
    let id: String
    let version: Int
    let text: String
    /// The whole text of a history-ot document; nil for ShareJS text.
    let history: HistoryText?
    let ranges: TrackedRanges

    /// The arguments of joinDoc, which asks for the document; with the changes since `version`, if given. Announcing
    /// history-ot support is required: without it the server refuses documents in that form.
    static func request(_ id: String, since version: Int? = nil) -> [Any] {
        [id] + (version.map { [$0] } ?? []) + [["supportsHistoryOT": true, "encodeRanges": true]]
    }

    /// `ack` is joinDoc's answer: [err, snapshot, version, updates, ranges, type].
    init?(id: String, ack: [Any]) {
        guard ack.count > 2, let version = ack[2] as? Int else { return nil }
        self.id = id
        self.version = version
        ranges = TrackedRanges(json: ack.count > 4 ? ack[4] : nil, isEncoded: true)
        if let lines = ack[1] as? [String] {
            text = lines.map(Self.decodeSocketLine).joined(separator: "\n")
            history = nil
        } else {
            guard let history = HistoryText(json: ack[1]) else { return nil }
            text = history.shown as String
            self.history = history
        }
    }

    /// The edits that turn `text` into `new`, as small as they get; nil if `new` brings a character outside
    /// Unicode's first plane, such as 𝔸 or an emoji: Overleaf spoils or refuses those in an edit. Uploaded whole,
    /// a text that has one stays as it is, but as a file, which its editor doesn't open, until one without any is uploaded.
    func edits(to new: String) -> [LineEdit]? {
        let old = Array(text.utf16)
        // Overleaf keeps only "\n" between lines.
        let new = new.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        func isRare(_ e: LineEdit) -> Bool { e.new.utf16.contains(where: UTF16.isSurrogate) }
        let edits = LineEdit.between(text, new).map { $0.trimmed(in: old) }
            .flatMap { isRare($0) ? $0.split(in: old) : [$0] }          // such a character that was there stays there
        return edits.contains(where: isRare) ? nil : edits
    }

    /// The operation that turns `text` into `new`, as the web editor sends it with "applyOtUpdate"; empty
    /// if they are the same, nil as for `edits`.
    func operation(to new: String, _ tracker: Tracker?) -> [Any]? {
        guard let edits = edits(to: new).map({ TextOp($0, in: Array(text.utf16)) }) else { return nil }
        guard !edits.isEmpty else { return [] }
        guard var history = history?.copy else { return edits.json }
        return history.edit(edits, tracker).json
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
