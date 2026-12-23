import AppKit
import LeafTextKit

/// The editor's text. It differs from a plain text storage in one thing: where a row of
/// LaTeX may wrap.
///
/// AppKit wraps a row where Unicode allows a line break (UAX #14), which in prose means after
/// spaces. LaTeX source runs long stretches without one (`\hbar\omega\,(n+\tfrac12)`), and
/// such a stretch went down to the next row whole, leaving the rest of the row empty. When a
/// row overflows, TextKit 1's typesetter asks the text where the row may break
/// (`lineBreak(before:within:)`), so the editor answers here, once, for every width: the last
/// place on the row where LaTeX reads well split (`TeXBreak`), or else the system's own.
final class TeXTextStorage: LeafTextStorage {
    /// The row from `range.location` overflows at `index - 1` (measured: the typesetter passes
    /// the index after the first character that doesn't fit), so it may break before any
    /// character after the row's start, up to that one. The latest such place wins, so rows fill
    /// as far as they can; with none, the system's answer stands (a break it would make after an
    /// opening bracket still beats cutting a word).
    override func lineBreak(before index: Int, within range: NSRange) -> Int {
        let fallback = super.lineBreak(before: index, within: range)
        let s = mutableString
        var system = fallback, k = min(index, s.length) - 1
        while k > range.location {
            switch TeXBreak.allowed(after: s.character(at: k - 1), before: s.character(at: k)) {
            case true?: return k
            case false?: break
            case nil: if k == system { return k }
            }
            if k == system { system = super.lineBreak(before: k, within: range) }
            k -= 1
        }
        return fallback
    }
}

/// Where a row of LaTeX source may wrap, between two characters (UTF-16 code units).
///
/// After spaces, as in prose. Inside a run without spaces, where TeX itself breaks a formula
/// and where code editors wrap: before a command (`\`), after a comma or semicolon, after a
/// relation or binary operator (`=`, `+`; TeX's \relpenalty and \binoppenalty places, TeXbook
/// ch. 18) and after a closing group. Never inside a command or an escape (after `\`), after an
/// opening bracket, or before what attaches to the text before it: closing brackets, sub- and
/// superscripts, primes and punctuation. Elsewhere (other scripts, hyphens, slashes) the
/// system's Unicode rules decide.
enum TeXBreak {
    static func allowed(after a: UInt16, before b: UInt16) -> Bool? {
        if isSpace(b) { return false }               // spaces stay at the end of the row
        if isSpace(a) { return true }
        if a == TeXChar.backslash || opens(a) || attaching.contains(b) { return false }
        if b == TeXChar.backslash || breaksAfter.contains(a) || (closes(a) && !opens(b)) { return true }
        return nil
    }

    private static func isSpace(_ c: UInt16) -> Bool { c == TeXChar.space || c == TeXChar.tab }
    private static func opens(_ c: UInt16) -> Bool { c == 40 || c == TeXChar.openBracket || c == TeXChar.openBrace }
    private static func closes(_ c: UInt16) -> Bool { c == 41 || c == TeXChar.closeBracket || c == TeXChar.closeBrace }
    /// , ; = +
    private static let breaksAfter: Set<UInt16> = [TeXChar.comma, 59, 61, 43]
    /// ) ] } _ ^ ' , . ; : ! ? $
    private static let attaching: Set<UInt16> = [41, TeXChar.closeBracket, TeXChar.closeBrace, 95, 94, 39,
                                                 TeXChar.comma, 46, 59, 58, 33, 63, TeXChar.dollar]
}
