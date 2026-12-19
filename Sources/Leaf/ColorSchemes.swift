import AppKit

/// The editor's colour schemes, each in a light and a dark variant: Classic, plain white or
/// charcoal paper with the familiar code-editor colours, and six tinted ones, each in its own
/// part of the colour wheel (pink, apricot, butter, green, sky-blue and lilac papers), and
/// with its own command colour, the one seen most.
///
/// All are pastel, by one rule in OKLCH (Ottosson 2020), and a scheme's two variants share
/// every hue. Light papers are pale tints (L 0.97); dark grounds a soft charcoal with a trace of
/// the same tint (L 0.24), never black, so the code colours and selection carry the scheme
/// from light to dark. Text is a soft tinted ink. The three code colours share one lightness
/// and one moderate chroma (light 0.105 at L ≈ 0.55, dark 0.095 at L 0.835), so they differ
/// only in hue, at least 55° apart. Each colour moves toward contrast only as far as the
/// legibility floor needs (text 7:1, the rest 4.5:1 and APCA Lc 60). The colours below are the
/// Opaque look; `Contrast` adapts them to each background.
enum EditorColors: String, CaseIterable, Identifiable {
    case classic, seaside, coral, picnic, fern, blossom, lavender
    var id: String { rawValue }

    var label: String {
        switch self {
        case .classic: return "Classic"
        case .seaside: return "Seaside"
        case .coral: return "Coral"
        case .picnic: return "Picnic"
        case .fern: return "Fern"
        case .blossom: return "Blossom"
        case .lavender: return "Lavender"
        }
    }

    func palette(dark: Bool) -> EditorPalette {
        switch (self, dark) {
        case (.classic, false): return Self.classicLight
        case (.classic, true): return Self.classicDark
        case (.seaside, false): return Self.seasideLight
        case (.seaside, true): return Self.seasideDark
        case (.coral, false): return Self.coralLight
        case (.coral, true): return Self.coralDark
        case (.picnic, false): return Self.picnicLight
        case (.picnic, true): return Self.picnicDark
        case (.fern, false): return Self.fernLight
        case (.fern, true): return Self.fernDark
        case (.blossom, false): return Self.blossomLight
        case (.blossom, true): return Self.blossomDark
        case (.lavender, false): return Self.lavenderLight
        case (.lavender, true): return Self.lavenderDark
        }
    }

    private static func hex(_ v: UInt32) -> NSColor { EditorPalette.hex(v) }

    // Classic: no tint, white or charcoal paper, with the colours most code editors use by
    // default, softened: blue commands, teal environments, rose (dark: apricot) maths, green
    // comments.
    private static let classicLight = EditorPalette(
        name: "classic-light", isDark: false,
        background: hex(0xFDFDFD), text: hex(0x424242), command: hex(0x4776B0),
        environment: hex(0x008181), math: hex(0xAC5D51), brace: hex(0x737373),
        comment: hex(0x537D54), heading: hex(0x303030),
        selection: hex(0xC8E3FF), cursor: hex(0x346AAC))
    private static let classicDark = EditorPalette(
        name: "classic-dark", isDark: true,
        background: hex(0x202020), text: hex(0xDFDFDF), command: hex(0xA5CCFF),
        environment: hex(0x77DDDC), math: hex(0xFFB3A6), brace: hex(0xBFBFBF),
        comment: hex(0x9EC59F), heading: hex(0xE8E8E8),
        selection: hex(0x26425E), cursor: hex(0xA7CEFF))

    // Seaside: sky-blue paper, navy ink: aqua commands, periwinkle environments, orange maths.
    private static let seasideLight = EditorPalette(
        name: "seaside-light", isDark: false,
        background: hex(0xE8F7FF), text: hex(0x32445A), command: hex(0x007A85),
        environment: hex(0x516DAC), math: hex(0x9F5F2F), brace: hex(0x617083),
        comment: hex(0x746F5B), heading: hex(0x1A314E),
        selection: hex(0xB6ECEB), cursor: hex(0x007781))
    private static let seasideDark = EditorPalette(
        name: "seaside-dark", isDark: true,
        background: hex(0x1A2024), text: hex(0xCCE4F0), command: hex(0x77DBE6),
        environment: hex(0xAFC9FF), math: hex(0xFAB98D), brace: hex(0xB3C1D3),
        comment: hex(0xBFBAA7), heading: hex(0xCCEEFF),
        selection: hex(0x084949), cursor: hex(0x65DFED))

    // Coral: apricot paper, teal ink: coral commands, teal environments, sage-green maths.
    private static let coralLight = EditorPalette(
        name: "coral-light", isDark: false,
        background: hex(0xFFF2E8), text: hex(0x244853), command: hex(0xA65752),
        environment: hex(0x007C77), math: hex(0x507938), brace: hex(0x57737B),
        comment: hex(0x7D6B5E), heading: hex(0x003744),
        selection: hex(0xFFD4CE), cursor: hex(0xA34945))
    private static let coralDark = EditorPalette(
        name: "coral-dark", isDark: true,
        background: hex(0x241E1A), text: hex(0xF0DBCD), command: hex(0xFFB2AB),
        environment: hex(0x79DDD7), math: hex(0xAED799), brace: hex(0xABC4CD),
        comment: hex(0xC8B7AB), heading: hex(0xFFE2CC),
        selection: hex(0x5B332E), cursor: hex(0xFFB5AE))

    // Picnic: butter paper, cocoa ink, peach selection: mustard commands, leaf-green
    // environments, tomato-red maths.
    private static let picnicLight = EditorPalette(
        name: "picnic-light", isDark: false,
        background: hex(0xFAF6D7), text: hex(0x573A30), command: hex(0x8B6912),
        environment: hex(0x417B44), math: hex(0xA75759), brace: hex(0x826961),
        comment: hex(0x627080), heading: hex(0x492518),
        selection: hex(0xFED7BE), cursor: hex(0x856300))
    private static let picnicDark = EditorPalette(
        name: "picnic-dark", isDark: true,
        background: hex(0x201F19), text: hex(0xE4E1CA), command: hex(0xE5C580),
        environment: hex(0xA2DAA3), math: hex(0xFFB1B0), brace: hex(0xD1B9B1),
        comment: hex(0xAEBCCB), heading: hex(0xEEE9C7),
        selection: hex(0x58371F), cursor: hex(0xEBC573))

    // Fern: pale green paper, navy ink: green commands, indigo environments, ochre maths.
    private static let fernLight = EditorPalette(
        name: "fern-light", isDark: false,
        background: hex(0xE7FCE2), text: hex(0x37425B), command: hex(0x397D4B),
        environment: hex(0x6C68AD), math: hex(0x9B6325), brace: hex(0x667085),
        comment: hex(0x796E5C), heading: hex(0x212F4F),
        selection: hex(0xCDE9C7), cursor: hex(0x287C42))
    private static let fernDark = EditorPalette(
        name: "fern-dark", isDark: true,
        background: hex(0x1C211B), text: hex(0xD6E5D2), command: hex(0x9CDBA8),
        environment: hex(0xC3C2FF), math: hex(0xF4BC86), brace: hex(0xB6BFD3),
        comment: hex(0xC3B9A8), heading: hex(0xD9F0D3),
        selection: hex(0x2E4729), cursor: hex(0x95DFA4))

    // Blossom: blush paper, plum ink: pink commands, violet environments, apricot maths,
    // sage comments.
    private static let blossomLight = EditorPalette(
        name: "blossom-light", isDark: false,
        background: hex(0xFFF0F5), text: hex(0x563844), command: hex(0x9D5780),
        environment: hex(0x6A66AA), math: hex(0x9B6126), brace: hex(0x806770),
        comment: hex(0x5E7369), heading: hex(0x482232),
        selection: hex(0xFFD1E1), cursor: hex(0x984979))
    private static let blossomDark = EditorPalette(
        name: "blossom-dark", isDark: true,
        background: hex(0x241D1F), text: hex(0xF1D8E1), command: hex(0xF6B0D7),
        environment: hex(0xC3C2FF), math: hex(0xF6BB88), brace: hex(0xD0B8C0),
        comment: hex(0xAABFB5), heading: hex(0xFFDDE9),
        selection: hex(0x593241), cursor: hex(0xFEADDB))

    // Lavender: lilac paper, violet ink: violet commands, sky-blue environments, gold maths.
    private static let lavenderLight = EditorPalette(
        name: "lavender-light", isDark: false,
        background: hex(0xF6F2FF), text: hex(0x443E58), command: hex(0x7563A7),
        environment: hex(0x007892), math: hex(0x816D11), brace: hex(0x706B81),
        comment: hex(0x716B7E), heading: hex(0x332A4B),
        selection: hex(0xE5D8FF), cursor: hex(0x6F59A6))
    private static let lavenderDark = EditorPalette(
        name: "lavender-dark", isDark: true,
        background: hex(0x201E24), text: hex(0xE2DCF1), command: hex(0xCDBDFF),
        environment: hex(0x7DD8F4), math: hex(0xDCC980), brace: hex(0xC0BCD1),
        comment: hex(0xBDB7CA), heading: hex(0xEBE3FF),
        selection: hex(0x45385B), cursor: hex(0xCEC0FF))
}
