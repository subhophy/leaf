import AppKit

/// The editor's colour schemes, each in a light and a dark variant: Classic, plain white or
/// charcoal paper with the familiar code-editor colours, and six tinted ones, each in its own
/// part of the colour wheel (pink, apricot, butter, green, sky-blue and lilac papers), and
/// with its own command colour, the one seen most.
///
/// All are pastel, by one rule in OKLCH (Ottosson 2020). Light papers are pale tints (L 0.97)
/// with a soft tinted ink; the three code colours share one lightness and chroma (0.105 at
/// L ≈ 0.55), at least 55° apart.
///
/// A dark variant is its light twin at night, after loved terminal themes (Solarized, Nord,
/// Kanagawa, Rosé Pine, Everforest, Gruvbox): the ground (L 0.235) takes the ink's hue, tinted
/// (C 0.03) where that hue is cool and near-neutral (C 0.011) where it is warm, which would
/// turn muddy; Picnic, Fern and Blossom take a cool night instead (indigo, slate, violet). The
/// text takes the paper's hue. Code colours keep their exact hue at about the chroma those
/// themes use (0.09), in the natural lightness order of hues (yellow lightest, blue darkest),
/// and in warm–cool balance with the ground: a colour opposite the ground's hue gets up to 15%
/// more chroma, one near it up to 15% less (at least 0.08), so they sit in the ground rather
/// than on it.
///
/// Each colour moves toward contrast only as far as the legibility floor needs (text 7:1, the
/// rest 4.5:1 and APCA Lc 60). The colours below are the Opaque look; `Contrast` adapts them to
/// each background.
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
        background: hex(0x1E1E1E), text: hex(0xDFDFDF), command: hex(0x93BDF3),
        environment: hex(0x6AC9C9), math: hex(0xF1A79A), brace: hex(0xBABABA),
        comment: hex(0x9BC49B), heading: hex(0xE9E9E9),
        selection: hex(0x233F5B), cursor: hex(0x91C1FF))

    // Seaside: sky-blue paper, navy ink: aqua commands, periwinkle environments, orange maths.
    private static let seasideLight = EditorPalette(
        name: "seaside-light", isDark: false,
        background: hex(0xE8F7FF), text: hex(0x32445A), command: hex(0x007A85),
        environment: hex(0x516DAC), math: hex(0x9F5F2F), brace: hex(0x617083),
        comment: hex(0x746F5B), heading: hex(0x1A314E),
        selection: hex(0xB6ECEB), cursor: hex(0x007781))
    private static let seasideDark = EditorPalette(
        name: "seaside-dark", isDark: true,
        background: hex(0x141F2C), text: hex(0xC9E5F3), command: hex(0x74C7D0),
        environment: hex(0xA1BAEF), math: hex(0xF1AC7C), brace: hex(0xADBBCD),
        comment: hex(0xC0BAA5), heading: hex(0xD0EFFF),
        selection: hex(0x034747), cursor: hex(0x44D4E2))

    // Coral: apricot paper, rosewood ink: coral commands, teal environments, sage-green maths.
    private static let coralLight = EditorPalette(
        name: "coral-light", isDark: false,
        background: hex(0xFFF2E8), text: hex(0x583A32), command: hex(0xA65752),
        environment: hex(0x007C77), math: hex(0x507938), brace: hex(0x826862),
        comment: hex(0x7D6B5E), heading: hex(0x4A241B),
        selection: hex(0xFFD4CE), cursor: hex(0xA34945))
    private static let coralDark = EditorPalette(
        name: "coral-dark", isDark: true,
        background: hex(0x231C1B), text: hex(0xF2DBC9), command: hex(0xF2A7A0),
        environment: hex(0x6BC9C3), math: hex(0xA6CC91), brace: hex(0xCEB5AE),
        comment: hex(0xCAB7A8), heading: hex(0xFFE4D0),
        selection: hex(0x59302B), cursor: hex(0xFFA098))

    // Picnic: butter paper, espresso ink, peach selection: mustard commands, leaf-green
    // environments, tomato-red maths; an indigo night.
    private static let picnicLight = EditorPalette(
        name: "picnic-light", isDark: false,
        background: hex(0xFAF6D7), text: hex(0x533D28), command: hex(0x8B6912),
        environment: hex(0x417B44), math: hex(0xA75759), brace: hex(0x7E6B5A),
        comment: hex(0x627080), heading: hex(0x45290A),
        selection: hex(0xFED7BE), cursor: hex(0x856300))
    private static let picnicDark = EditorPalette(
        name: "picnic-dark", isDark: true,
        background: hex(0x191D2C), text: hex(0xE5E1C7), command: hex(0xDFBC70),
        environment: hex(0x95CE96), math: hex(0xF4A5A4), brace: hex(0xB3B9CE),
        comment: hex(0xACBCCD), heading: hex(0xF1EBC5),
        selection: hex(0x55341C), cursor: hex(0xE1B75C))

    // Fern: pale green paper, pine ink: green commands, indigo environments, ochre maths; a
    // slate night.
    private static let fernLight = EditorPalette(
        name: "fern-light", isDark: false,
        background: hex(0xE7FCE2), text: hex(0x2C4A3A), command: hex(0x397D4B),
        environment: hex(0x6C68AD), math: hex(0x9B6325), brace: hex(0x5E7568),
        comment: hex(0x796E5C), heading: hex(0x0D3926),
        selection: hex(0xCDE9C7), cursor: hex(0x287C42))
    private static let fernDark = EditorPalette(
        name: "fern-dark", isDark: true,
        background: hex(0x0D2129), text: hex(0xD4E6D0), command: hex(0x94CD9F),
        environment: hex(0xB6B5F0), math: hex(0xEDB176), brace: hex(0xA6BEC9),
        comment: hex(0xC5B9A5), heading: hex(0xD9F2D3),
        selection: hex(0x2C4526), cursor: hex(0x83D494))

    // Blossom: blush paper, plum ink: pink commands, violet environments, apricot maths,
    // sage comments; a violet night.
    private static let blossomLight = EditorPalette(
        name: "blossom-light", isDark: false,
        background: hex(0xFFF0F5), text: hex(0x563844), command: hex(0x9D5780),
        environment: hex(0x6A66AA), math: hex(0x9B6126), brace: hex(0x806770),
        comment: hex(0x5E7369), heading: hex(0x482232),
        selection: hex(0xFFD1E1), cursor: hex(0x984979))
    private static let blossomDark = EditorPalette(
        name: "blossom-dark", isDark: true,
        background: hex(0x231A28), text: hex(0xF4D7E1), command: hex(0xE3A9C9),
        environment: hex(0xB5B5ED), math: hex(0xEBB17E), brace: hex(0xC2B6CA),
        comment: hex(0xA8BFB4), heading: hex(0xFFE0EB),
        selection: hex(0x562F3F), cursor: hex(0xF69ED0))

    // Lavender: lilac paper, violet ink: violet commands, sky-blue environments, gold maths,
    // sand comments.
    private static let lavenderLight = EditorPalette(
        name: "lavender-light", isDark: false,
        background: hex(0xF6F2FF), text: hex(0x443E58), command: hex(0x7563A7),
        environment: hex(0x007892), math: hex(0x816D11), brace: hex(0x706B81),
        comment: hex(0x786D5B), heading: hex(0x332A4B),
        selection: hex(0xE5D8FF), cursor: hex(0x6F59A6))
    private static let lavenderDark = EditorPalette(
        name: "lavender-dark", isDark: true,
        background: hex(0x1F1B2B), text: hex(0xE3DBF4), command: hex(0xBFB2EA),
        environment: hex(0x74C5DE), math: hex(0xD5C071), brace: hex(0xBBB7CC),
        comment: hex(0xC4B8A4), heading: hex(0xEDE5FF),
        selection: hex(0x423658), cursor: hex(0xC3AFFF))
}
