import AppKit

/// The editor's colour schemes, each in a light and a dark variant: Classic, warm white or charcoal
/// paper with an orange sidebar, the familiar code-editor colours and its PDFs on grey; Paper, textured white or
/// charcoal paper with Tomorrow's colours; and six tinted ones, each in its own
/// part of the colour wheel (pink, coral, butter, green, sky-blue and lilac papers), and
/// with its own command colour, the one seen most.
///
/// Every scheme follows one rule in OKLCH (Ottosson 2020). Light variants are pastel: papers
/// are pale tints at L 0.97 (Classic's is a warm white; Paper's a textured white, set apart from a PDF's plain white
/// pages) with a soft tinted ink; the three code colours share one lightness
/// and chroma (0.105 at L ≈ 0.55), at least 55° apart.
///
/// A dark variant is its light twin at night, on a deep jewel-toned ground like Ubuntu's
/// aubergine terminal (L 0.22, C 0.07): each scheme its own cool or red-violet hue (navy,
/// wine, indigo, pine, aubergine, violet; never the 40–110° band, which turns muddy brown).
/// Text is plain white-grey, as there. Code colours keep their exact hue, vivid (C 0.16, at
/// least 0.13), in the natural lightness order of hues (yellow lightest, blue darkest), and in warm–cool balance with the ground: a colour opposite the ground's hue gets
/// up to 15% more chroma, one near it up to 15% less.
///
/// Selections share their hue across the twins: in light, as deep a tint as keeps every code
/// colour at 4:1 on it; in dark, L 0.36, or the ground's hue where the light one would turn
/// brown.
///
/// Each colour moves toward contrast only as far as the legibility floor needs (text 7:1, the
/// rest 4.5:1 and APCA Lc 60). The colours below are the Opaque look; `Contrast` adapts them to
/// each background.
enum EditorColors: String, CaseIterable, Identifiable {
    case classic, paper, seaside, coral, picnic, fern, blossom, lavender
    var id: String { rawValue }

    /// The hue (OKLCH, radians) a neutral paper takes where it must show a tint (see
    /// `Contrast.veil`): the one farthest from every tinted paper of its tone, so it is told
    /// apart from every scheme. Dark grounds keep out of 40–110°, where they turn muddy.
    static func spareHue(dark: Bool) -> Double { dark ? spareDark : spareLight }
    private static let spareLight = spare(dark: false), spareDark = spare(dark: true)
    private static func spare(dark: Bool) -> Double {
        let hues = allCases.map { Contrast.oklch($0.palette(dark: dark).background) }
            .filter { $0.C > Contrast.tinted }.map(\.h)
        return Contrast.freeHue(apartFrom: hues, in: dark ? 110...400 : 0...359)
    }

    var label: String {
        switch self {
        case .classic: return "Classic"
        case .paper: return "Paper"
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
        case (.paper, false): return Self.paperLight
        case (.paper, true): return Self.paperDark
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

    // Classic: white or charcoal paper with a breath of orange and an orange sidebar, with the
    // colours most code editors use by default, softened: blue commands, teal environments, rose
    // (dark: apricot) maths, green comments. Its PDF pages lie on grey, as in Preview, to stand
    // apart from the near-white paper.
    private static let classicLight = EditorPalette(
        name: "classic-light", isDark: false,
        background: hex(0xFFF9F3), text: hex(0x424242), command: hex(0x4574AE),
        environment: hex(0x007F7F), math: hex(0xAA5B4F), brace: hex(0x727272),
        comment: hex(0x527C53), heading: hex(0x303030),
        selection: hex(0xE0EFFF), cursor: hex(0x346AAC), pdfGround: hex(0xDADADA), sidebar: hex(0xFFE8D6))
    private static let classicDark = EditorPalette(
        name: "classic-dark", isDark: true,
        background: hex(0x26201C), text: hex(0xE8E8E8), command: hex(0x89BDFF),
        environment: hex(0x00D7D7), math: hex(0xFFAA9B), brace: hex(0xBABABA),
        comment: hex(0x9CC59C), heading: hex(0xFBEEF1),
        selection: hex(0x1A3F63), cursor: hex(0x9CC7FF), pdfGround: hex(0x3A3A3A), sidebar: hex(0x43291B))

    // Paper: white or charcoal paper with a faint paper texture. Light's F4F4F4 is the paper's
    // average, at the other papers' L 0.97 so a PDF's white pages stand apart from it (texture
    // over a lighter base, see `PaperGrain.base`). Light takes Tomorrow's colours (Chris Kempson,
    // 2011), darkened to the floors: blue commands, aqua environments, orange maths, grey
    // comments. Dark: blue, teal, apricot, green.
    private static let paperLight = EditorPalette(
        name: "paper-light", isDark: false,
        background: hex(0xF4F4F4), text: hex(0x4D4D4C), command: hex(0x4170AD),
        environment: hex(0x157A80), math: hex(0xAA5800), brace: hex(0x6E6E6E),
        comment: hex(0x6D6F6B), heading: hex(0x3A3A39),
        selection: hex(0xE0EFFF), cursor: hex(0x346AAC), grain: true)
    private static let paperDark = EditorPalette(
        name: "paper-dark", isDark: true,
        background: hex(0x202020), text: hex(0xE8E8E8), command: hex(0x89BDFF),
        environment: hex(0x00D7D7), math: hex(0xFFAA9B), brace: hex(0xBABABA),
        comment: hex(0x9CC59C), heading: hex(0xFBEEF1),
        selection: hex(0x1A3F63), cursor: hex(0x9CC7FF), grain: true)

    // Seaside: sky-blue paper, navy ink: aqua commands, periwinkle environments, orange
    // maths; a deep ocean night.
    private static let seasideLight = EditorPalette(
        name: "seaside-light", isDark: false,
        background: hex(0xE8F7FF), text: hex(0x32445A), command: hex(0x007A85),
        environment: hex(0x516DAC), math: hex(0x9F5F2F), brace: hex(0x617083),
        comment: hex(0x746F5B), heading: hex(0x1A314E),
        selection: hex(0xACF2F1), cursor: hex(0x007781))
    private static let seasideDark = EditorPalette(
        name: "seaside-dark", isDark: true,
        background: hex(0x001E29), text: hex(0xE8E8E8), command: hex(0x00D2E2),
        environment: hex(0x98B9FF), math: hex(0xFFB785), brace: hex(0xA2BECA),
        comment: hex(0xC0BAA5), heading: hex(0xE8F4FA),
        selection: hex(0x004747), cursor: hex(0x4DDAE9))

    // Coral: coral-pink paper, rosewood ink: coral commands, teal environments, sage-green
    // maths; a wine night.
    private static let coralLight = EditorPalette(
        name: "coral-light", isDark: false,
        background: hex(0xFFF1EC), text: hex(0x583A32), command: hex(0xA65752),
        environment: hex(0x007C77), math: hex(0x507938), brace: hex(0x826862),
        comment: hex(0x7D6B5E), heading: hex(0x4A241B),
        selection: hex(0xFFE0DB), cursor: hex(0xA34945))
    private static let coralDark = EditorPalette(
        name: "coral-dark", isDark: true,
        background: hex(0x340812), text: hex(0xE8E8E8), command: hex(0xFFA79F),
        environment: hex(0x00D9D1), math: hex(0x98E369), brace: hex(0xD0B2B4),
        comment: hex(0xC9B6A7), heading: hex(0xFAF0E8),
        selection: hex(0x5E2C26), cursor: hex(0xFFABA3))

    // Picnic: butter paper, espresso ink, peach selection: mustard commands, leaf-green
    // environments, tomato-red maths; an indigo night.
    private static let picnicLight = EditorPalette(
        name: "picnic-light", isDark: false,
        background: hex(0xFAF6D7), text: hex(0x533D28), command: hex(0x8B6912),
        environment: hex(0x417B44), math: hex(0xA75759), brace: hex(0x7E6B5A),
        comment: hex(0x627080), heading: hex(0x45290A),
        selection: hex(0xFFDFCA), cursor: hex(0x856300))
    private static let picnicDark = EditorPalette(
        name: "picnic-dark", isDark: true,
        background: hex(0x07183A), text: hex(0xE8E8E8), command: hex(0xFFC322),
        environment: hex(0x7AE680), math: hex(0xFFA4A3), brace: hex(0xADBAD0),
        comment: hex(0xABBBCC), heading: hex(0xF4F2E7),
        selection: hex(0x273C64), cursor: hex(0xE8BE62))

    // Fern: pale green paper, pine ink: green commands, indigo environments, ochre maths; a
    // pine night.
    private static let fernLight = EditorPalette(
        name: "fern-light", isDark: false,
        background: hex(0xE7FCE2), text: hex(0x2C4A3A), command: hex(0x397D4B),
        environment: hex(0x6C68AD), math: hex(0x9B6325), brace: hex(0x5E7568),
        comment: hex(0x796E5C), heading: hex(0x0D3926),
        selection: hex(0xCDF1C5), cursor: hex(0x287C42))
    private static let fernDark = EditorPalette(
        name: "fern-dark", isDark: true,
        background: hex(0x002118), text: hex(0xE8E8E8), command: hex(0x81E198),
        environment: hex(0xB4B2FF), math: hex(0xFFBB77), brace: hex(0xA2C0B5),
        comment: hex(0xC4B8A4), heading: hex(0xEDF4EB),
        selection: hex(0x26461F), cursor: hex(0x89DA9B))

    // Blossom: blush paper, plum ink: pink commands, violet environments, apricot maths,
    // sage comments; an aubergine night.
    private static let blossomLight = EditorPalette(
        name: "blossom-light", isDark: false,
        background: hex(0xFFF0F5), text: hex(0x563844), command: hex(0x9D5780),
        environment: hex(0x6A66AA), math: hex(0x9B6126), brace: hex(0x806770),
        comment: hex(0x5E7369), heading: hex(0x482232),
        selection: hex(0xFFDBE8), cursor: hex(0x984979))
    private static let blossomDark = EditorPalette(
        name: "blossom-dark", isDark: true,
        background: hex(0x2F0A23), text: hex(0xE8E8E8), command: hex(0xFC99D2),
        environment: hex(0xB4B1FF), math: hex(0xFFBA7C), brace: hex(0xCCB2C0),
        comment: hex(0xA8BFB4), heading: hex(0xFBEEF2),
        selection: hex(0x5B2B3F), cursor: hex(0xFCA4D6))

    // Lavender: lilac paper, violet ink: violet commands, sky-blue environments, gold maths,
    // sand comments; a violet night.
    private static let lavenderLight = EditorPalette(
        name: "lavender-light", isDark: false,
        background: hex(0xF6F2FF), text: hex(0x443E58), command: hex(0x7563A7),
        environment: hex(0x007892), math: hex(0x816D11), brace: hex(0x706B81),
        comment: hex(0x786D5B), heading: hex(0x332A4B),
        selection: hex(0xEAE0FF), cursor: hex(0x6F59A6))
    private static let lavenderDark = EditorPalette(
        name: "lavender-dark", isDark: true,
        background: hex(0x201136), text: hex(0xE8E8E8), command: hex(0xC2ADFF),
        environment: hex(0x00CAF4), math: hex(0xF2CB00), brace: hex(0xBDB5CE),
        comment: hex(0xC4B8A4), heading: hex(0xF3F0FB),
        selection: hex(0x43335E), cursor: hex(0xC8B7FF))
}
