import AppKit

/// The editor's colour schemes, each in a light and a dark variant: Classic, plain white or
/// charcoal paper with the familiar code-editor colours, and six tinted ones, each in its own
/// part of the colour wheel (pink, apricot, butter, green, sky-blue and lilac papers), and
/// with its own command colour, the one seen most.
///
/// All are pastel, by one rule in OKLCH (Ottosson 2020). Light papers are pale tints (L 0.97)
/// with a soft tinted ink. A dark variant is its light twin with the two base colours swapped,
/// as in Solarized, Rosé Pine and Everforest: the ground takes the ink's hue (L 0.25, a soft
/// tint, never black) and the text the paper's, so a warm paper gets a cool dusk and vice versa.
/// The code colours keep their exact hue in both; they share one lightness and chroma (light
/// 0.105 at L ≈ 0.55, dark 0.10 at L ≈ 0.79), at least 55° apart, so only hue tells them apart.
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
        background: hex(0x202020), text: hex(0xDFDFDF), command: hex(0x8EBDF9),
        environment: hex(0x5ECBCB), math: hex(0xF7A597), brace: hex(0xBABABA),
        comment: hex(0x9CC59C), heading: hex(0xE9E9E9),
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
        background: hex(0x172231), text: hex(0xC9E5F3), command: hex(0x5ECAD6),
        environment: hex(0x9CBBFD), math: hex(0xEFAC7E), brace: hex(0xACBCD1),
        comment: hex(0xC0BBA5), heading: hex(0xD0EFFF),
        selection: hex(0x034747), cursor: hex(0x44D4E2))

    // Coral: apricot paper, deep teal ink: coral commands, teal environments, sage-green maths.
    private static let coralLight = EditorPalette(
        name: "coral-light", isDark: false,
        background: hex(0xFFF2E8), text: hex(0x224950), command: hex(0xA65752),
        environment: hex(0x007C77), math: hex(0x507938), brace: hex(0x567379),
        comment: hex(0x7D6B5E), heading: hex(0x00373F),
        selection: hex(0xFFD4CE), cursor: hex(0xA34945))
    private static let coralDark = EditorPalette(
        name: "coral-dark", isDark: true,
        background: hex(0x0C262A), text: hex(0xF2DBC9), command: hex(0xF8A59E),
        environment: hex(0x60CCC5), math: hex(0x9CC785), brace: hex(0xA1C1C6),
        comment: hex(0xCBB8A9), heading: hex(0xFFE4D0),
        selection: hex(0x59302B), cursor: hex(0xFFA29B))

    // Picnic: butter paper, espresso ink, peach selection: mustard commands, leaf-green
    // environments, tomato-red maths.
    private static let picnicLight = EditorPalette(
        name: "picnic-light", isDark: false,
        background: hex(0xFAF6D7), text: hex(0x533D28), command: hex(0x8B6912),
        environment: hex(0x417B44), math: hex(0xA75759), brace: hex(0x7E6B5A),
        comment: hex(0x627080), heading: hex(0x45290A),
        selection: hex(0xFED7BE), cursor: hex(0x856300))
    private static let picnicDark = EditorPalette(
        name: "picnic-dark", isDark: true,
        background: hex(0x2C1E11), text: hex(0xE5E1C7), command: hex(0xD8B66D),
        environment: hex(0x8FC990), math: hex(0xF8A4A3), brace: hex(0xCCB7A4),
        comment: hex(0xADBDCE), heading: hex(0xF1EBC5),
        selection: hex(0x55341C), cursor: hex(0xE1B75C))

    // Fern: pale green paper, pine ink: green commands, indigo environments, ochre maths.
    private static let fernLight = EditorPalette(
        name: "fern-light", isDark: false,
        background: hex(0xE7FCE2), text: hex(0x2C4A3A), command: hex(0x397D4B),
        environment: hex(0x6C68AD), math: hex(0x9B6325), brace: hex(0x5E7568),
        comment: hex(0x796E5C), heading: hex(0x0D3926),
        selection: hex(0xCDE9C7), cursor: hex(0x287C42))
    private static let fernDark = EditorPalette(
        name: "fern-dark", isDark: true,
        background: hex(0x13261C), text: hex(0xD4E6D0), command: hex(0x88CA95),
        environment: hex(0xB5B4FB), math: hex(0xEAB077), brace: hex(0xA7C1B2),
        comment: hex(0xC5BAA6), heading: hex(0xD9F2D3),
        selection: hex(0x2C4526), cursor: hex(0x83D494))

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
        background: hex(0x2E1B22), text: hex(0xF4D7E1), command: hex(0xEEA5CE),
        environment: hex(0xB5B4FB), math: hex(0xEBAE78), brace: hex(0xCFB3BD),
        comment: hex(0xA8C0B4), heading: hex(0xFFE0EB),
        selection: hex(0x562F3F), cursor: hex(0xF69FD1))

    // Lavender: lilac paper, violet ink: violet commands, sky-blue environments, gold maths.
    private static let lavenderLight = EditorPalette(
        name: "lavender-light", isDark: false,
        background: hex(0xF6F2FF), text: hex(0x443E58), command: hex(0x7563A7),
        environment: hex(0x007892), math: hex(0x816D11), brace: hex(0x706B81),
        comment: hex(0x716B7E), heading: hex(0x332A4B),
        selection: hex(0xE5D8FF), cursor: hex(0x6F59A6))
    private static let lavenderDark = EditorPalette(
        name: "lavender-dark", isDark: true,
        background: hex(0x231F2F), text: hex(0xE3DBF4), command: hex(0xC2B1F8),
        environment: hex(0x66C7E4), math: hex(0xCEBA6D), brace: hex(0xBDB8D1),
        comment: hex(0xBEB8CD), heading: hex(0xEDE5FF),
        selection: hex(0x423658), cursor: hex(0xC3AFFF))
}
