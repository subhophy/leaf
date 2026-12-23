import Foundation

/// The page around margin notes, as TeX lays it out, and the width that makes todonotes' notes
/// fit it. todonotes draws each note \marginparwidth wide, \marginparsep from the text, wherever
/// LaTeX puts a \marginpar, and nothing ties that width to the margin the page has: under geometry
/// or a class with narrow margins the notes run off the paper, and in a class whose \marginparwidth
/// is tiny (two-column ones) they are a few letters wide. The fix is the plain LaTeX line todonotes'
/// own manual gives, `\setlength{\marginparwidth}{…}`, written into the source so that every
/// editor, Overleaf too, typesets the same notes.
struct NoteMargins: Equatable, Sendable {
    /// In TeX points.
    var paper, text, column, left, leftEven, width, sep: Double
    var twoside, reversed: Bool

    /// TeX to run before the document: reports the lengths as the document begins, then stops.
    static let probe = #"\makeatletter\AtBeginDocument{\typeout{LeafNoteMargins:\the\paperwidth,\the\textwidth,\the\columnwidth,"#
        + #"\the\dimexpr1in+\hoffset+\oddsidemargin\relax,\the\dimexpr1in+\hoffset+\evensidemargin\relax,"#
        + #"\the\marginparwidth,\the\marginparsep,\if@twoside 1\else 0\fi,\if@reversemargin 1\else 0\fi}\stop}\makeatother"#

    init(paper: Double, text: Double, column: Double, left: Double, leftEven: Double, width: Double, sep: Double,
         twoside: Bool = false, reversed: Bool = false) {
        (self.paper, self.text, self.column, self.left, self.leftEven, self.width, self.sep) = (paper, text, column, left, leftEven, width, sep)
        (self.twoside, self.reversed) = (twoside, reversed)
    }

    /// From the log of a run with `probe` (whose command line the log echoes first).
    init?(log: String) {
        guard let at = log.range(of: "LeafNoteMargins:", options: .backwards) else { return nil }
        let fields = log[at.upperBound...].prefix { !$0.isNewline }.split(separator: ",").map(String.init)
        let dims = fields.prefix(7).compactMap { $0.hasSuffix("pt") ? Double($0.dropLast(2)) : nil }
        guard fields.count == 9, dims.count == 7 else { return nil }
        self.init(paper: dims[0], text: dims[1], column: dims[2], left: dims[3], leftEven: dims[4], width: dims[5], sep: dims[6],
                  twoside: fields[7] == "1", reversed: fields[8] == "1")
    }

    static let cm = 72.27 / 2.54
    /// todonotes' own least width (it warns below it), and the paper kept clear at the page's edge.
    static let least = 2 * cm, edge = 0.25 * cm

    /// The margins notes go into: both sides of the page in two columns (each column's notes go to
    /// its own side), else the outer one (the inner with \reversemarginpar).
    var margins: [Double] {
        let right = paper - left - text, rightEven = paper - leftEven - text
        if column < text - 1 { return [left, right] + (twoside ? [leftEven, rightEven] : []) }
        if twoside { return reversed ? [left, rightEven] : [right, leftEven] }
        return [reversed ? left : right]
    }

    /// How wide notes can be and stay on the paper.
    var room: Double { (margins.min() ?? 0) - sep - Self.edge }

    /// The width notes should be, if not the one they have: as wide as todonotes asks for, but never
    /// past the paper's edge. A width written to the millimetre below it (`written`) is let be.
    var fitted: Double? {
        let target = min(room, max(width, Self.least))
        return target > 0 && (width > room + 0.5 || width < target - Self.cm / 10 - 0.5) ? target : nil
    }

    /// `points` in centimetres, rounded down to a millimetre, as one writes them: `1.4cm`, `2cm`.
    static func written(_ points: Double) -> String {
        let mm = Int((points / cm * 10 + 1e-6).rounded(.down))
        return mm % 10 == 0 ? "\(mm / 10)cm" : String(format: "%d.%dcm", mm / 10, mm % 10)
    }

    /// What is wrong, for the issue list.
    func message(fitted: Double) -> String {
        let past = sep + width - (margins.min() ?? 0), cm = { Self.written($0).replacingOccurrences(of: "cm", with: " cm") }
        if past > 0 { return "To-do notes run \(Int(past.rounded(.up))) pt past the edge of the page. The margin has room for notes \(cm(fitted)) wide." }
        return width > fitted ? "To-do notes reach the edge of the page. The margin has room for notes \(cm(fitted)) wide."
            : "To-do notes are \(cm(width)) wide, narrower than the margin allows (\(cm(fitted)))."
    }

    /// The one-line fix in `text`, the file that loads todonotes: the document's own
    /// `\setlength{\marginparwidth}{…}` given the new width, or else that line added after the
    /// preamble's last `\usepackage` of todonotes or geometry (or `\geometry`), which set the
    /// margins it must follow.
    static func fix(_ points: Double, in text: String) -> IssueFix? {
        let plain = TeXChar.uncommented(text) as NSString
        let preamble = NSRange(location: 0, length: min(plain.range(of: "\\begin{document}").location, plain.length))
        let value = written(points), line = "\\setlength{\\marginparwidth}{\(value)}"
        let lines = LineIndex(text as NSString)
        if let set = setting.matches(in: plain as String, range: preamble).last {
            let number = lines.line(at: set.range.location), row = lines.range(ofLine: number)!
            let own = (text as NSString).substring(with: row) as NSString
            let edited = own.replacingCharacters(in: NSRange(location: set.range(at: 1).location - row.location, length: set.range(at: 1).length), with: value)
            return IssueFix(number: number, line: edited, label: line)
        }
        guard let after = loading.matches(in: plain as String, range: preamble).last else { return nil }
        let number = lines.line(at: NSMaxRange(after.range) - 1), row = lines.range(ofLine: number)!
        return IssueFix(number: number, line: (text as NSString).substring(with: row) + "\n" + line, label: line)
    }

    private static let setting = try! NSRegularExpression(pattern: #"\\setlength\s*\{?\s*\\marginparwidth\s*\}?\s*\{([^}]*)\}"#)
    private static let loading = try! NSRegularExpression(
        pattern: #"\\usepackage\s*(?:\[[^\]]*\])?\s*\{[^}]*\b(?:todonotes|geometry)\b[^}]*\}|\\geometry\s*\{[^}]*\}"#)
}
