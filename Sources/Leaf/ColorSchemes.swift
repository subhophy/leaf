import AppKit

/// The editor's colour schemes, each in a light and a dark variant: Classic, white or warm charcoal
/// paper (an orange sidebar in dark), the familiar code-editor colours and its PDFs on grey; Paper, textured white or
/// charcoal paper with cool code colours; and six tinted ones, each in its own
/// part of the colour wheel (pink, coral, butter, green, sky-blue and lilac papers), and
/// with its own command colour, the one seen most.
///
/// Every scheme follows one rule in OKLCH (Ottosson 2020). Light variants are pastel: papers
/// are pale tints at L 0.96–0.97 with chroma at least 0.025, each as light as its hue allows (Classic's is plain white; Paper's a textured white, set apart from a PDF's plain white
/// pages) with a soft tinted ink. The three code colours sit at the lightness, near 0.55, that just
/// clears the legibility floor, where they are most vivid (chroma 0.12–0.18), at least 40° apart.
/// Hues that sRGB can't show vividly at that depth (teal, olive, mustard) are left out, and orange,
/// which on light paper is the warnings' colour, stays off code but for Picnic's tomato commands.
///
/// A dark variant is its light twin at night, on a deep jewel-toned ground like Ubuntu's
/// aubergine terminal (L 0.22, C 0.07): each scheme its own cool or red-violet hue (navy,
/// wine, indigo, pine, aubergine, violet; never the 40–110° band, which turns muddy brown).
/// Text is plain white-grey, as there. Code colours keep their colour names, each hue leaning up to
/// 35° to where it is most vivid at the lightness a dark ground needs (L 0.75–0.80, C 0.12–0.18).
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

    // Classic: plain white paper (dark: charcoal with a breath of orange and an orange sidebar), with the
    // colours most code editors use by default, kept vivid: blue commands, violet environments, red
    // (dark: orange) maths, green comments. Its PDF pages lie on grey, as in Preview, to stand
    // apart from the white paper.
    private static let classicLight = EditorPalette(
        name: "classic-light", isDark: false,
        background: hex(0xFFFFFF), text: hex(0x424242), command: hex(0x2471DC),
        environment: hex(0x9557C5), math: hex(0xCA4737), brace: hex(0x727272),
        comment: hex(0x4E7F4F), heading: hex(0x303030),
        selection: hex(0xE0EFFF), cursor: hex(0x2471DC), pdfGround: hex(0xDADADA))
    private static let classicDark = EditorPalette(
        name: "classic-dark", isDark: true,
        background: hex(0x26201C), text: hex(0xE8E8E8), command: hex(0x7BBCFF),
        environment: hex(0xDF9FFF), math: hex(0xFFA064), brace: hex(0xBABABA),
        comment: hex(0x91C491), heading: hex(0xFBEEF1),
        selection: hex(0x1A3F63), cursor: hex(0x7BBCFF), pdfGround: hex(0x3A3A3A), sidebar: hex(0x43291B))

    // Paper: white or charcoal paper with a faint paper texture. Light's F4F4F4 is the paper's
    // average, at the other papers' L 0.97 so a PDF's white pages stand apart from it (texture
    // over a lighter base, see `PaperGrain.base`). Blue commands, violet
    // environments, green maths, slate comments.
    private static let paperLight = EditorPalette(
        name: "paper-light", isDark: false,
        background: hex(0xF4F4F4), text: hex(0x4D4D4C), command: hex(0x156FC1),
        environment: hex(0x8E50BE), math: hex(0x1B7E29), brace: hex(0x6E6E6E),
        comment: hex(0x587273), heading: hex(0x3A3A39),
        selection: hex(0xE0EFFF), cursor: hex(0x156FC1), grain: true)
    private static let paperDark = EditorPalette(
        name: "paper-dark", isDark: true,
        background: hex(0x202020), text: hex(0xE8E8E8), command: hex(0x6EBEFF),
        environment: hex(0xDF9EFF), math: hex(0x69CC6F), brace: hex(0xBABABA),
        comment: hex(0xA1BDBE), heading: hex(0xFBEEF1),
        selection: hex(0x1A3F63), cursor: hex(0x6EBEFF), grain: true)

    // Seaside: sky-blue paper, navy ink: ocean-blue commands, violet environments, sea-green
    // maths; a deep ocean night.
    private static let seasideLight = EditorPalette(
        name: "seaside-light", isDark: false,
        background: hex(0xE1F4FF), text: hex(0x32445A), command: hex(0x0071AC),
        environment: hex(0x8055BE), math: hex(0x007C37), brace: hex(0x617083),
        comment: hex(0x746F5B), heading: hex(0x1A314E),
        selection: hex(0xACF2F1), cursor: hex(0x0071AC))
    private static let seasideDark = EditorPalette(
        name: "seaside-dark", isDark: true,
        background: hex(0x001E29), text: hex(0xE8E8E8), command: hex(0x00C3FC),
        environment: hex(0xCEA4FF), math: hex(0x45CE78), brace: hex(0xA2BECA),
        comment: hex(0xC0BAA5), heading: hex(0xE8F4FA),
        selection: hex(0x004747), cursor: hex(0x00C3FC))

    // Coral: coral-pink paper, rosewood ink: coral commands, leaf-green environments, blue
    // maths; a wine night.
    private static let coralLight = EditorPalette(
        name: "coral-light", isDark: false,
        background: hex(0xFFECE6), text: hex(0x583A32), command: hex(0xC4343E),
        environment: hex(0x267A1E), math: hex(0x186AC5), brace: hex(0x826862),
        comment: hex(0x676D57), heading: hex(0x4A241B),
        selection: hex(0xFFE0DB), cursor: hex(0xC4343E))
    private static let coralDark = EditorPalette(
        name: "coral-dark", isDark: true,
        background: hex(0x340812), text: hex(0xE8E8E8), command: hex(0xFF9B8E),
        environment: hex(0x61CC68), math: hex(0x45C1FF), brace: hex(0xD0B2B4),
        comment: hex(0xB3B9A1), heading: hex(0xFAF0E8),
        selection: hex(0x5E2C26), cursor: hex(0xFF9B8E))

    // Picnic: butter paper, espresso ink, peach selection: tomato commands (dark: golden), berry
    // environments, leaf-green maths; an indigo night.
    private static let picnicLight = EditorPalette(
        name: "picnic-light", isDark: false,
        background: hex(0xFAF6D7), text: hex(0x533D28), command: hex(0xBF451E),
        environment: hex(0xBB3E79), math: hex(0x297E22), brace: hex(0x7E6B5A),
        comment: hex(0x627080), heading: hex(0x45290A),
        selection: hex(0xFFDFCA), cursor: hex(0xBF451E))
    private static let picnicDark = EditorPalette(
        name: "picnic-dark", isDark: true,
        background: hex(0x07183A), text: hex(0xE8E8E8), command: hex(0xF8A410),
        environment: hex(0xFF92D2), math: hex(0x60CC68), brace: hex(0xC4B4A3),
        comment: hex(0xABBBCC), heading: hex(0xF4F2E7),
        selection: hex(0x273C64), cursor: hex(0xF8A410))

    // Fern: pale green paper, pine ink: green commands, indigo environments, raspberry maths; a
    // pine night.
    private static let fernLight = EditorPalette(
        name: "fern-light", isDark: false,
        background: hex(0xE7FCE2), text: hex(0x2C4A3A), command: hex(0x008035),
        environment: hex(0x6F5EC9), math: hex(0xC33971), brace: hex(0x5E7568),
        comment: hex(0x796E5C), heading: hex(0x0D3926),
        selection: hex(0xCDF1C5), cursor: hex(0x008035))
    private static let fernDark = EditorPalette(
        name: "fern-dark", isDark: true,
        background: hex(0x002118), text: hex(0xE8E8E8), command: hex(0x43CE6F),
        environment: hex(0xC7A7FF), math: hex(0xFF95C9), brace: hex(0xA2C0B5),
        comment: hex(0xC4B8A4), heading: hex(0xEDF4EB),
        selection: hex(0x26461F), cursor: hex(0x43CE6F))

    // Blossom: blush paper, plum ink: pink commands, violet environments, leaf-green maths,
    // sage comments; an aubergine night.
    private static let blossomLight = EditorPalette(
        name: "blossom-light", isDark: false,
        background: hex(0xFFEBF1), text: hex(0x563844), command: hex(0xB93780),
        environment: hex(0x7558C2), math: hex(0x087C31), brace: hex(0x806770),
        comment: hex(0x5E7369), heading: hex(0x482232),
        selection: hex(0xFFDBE8), cursor: hex(0xB93780))
    private static let blossomDark = EditorPalette(
        name: "blossom-dark", isDark: true,
        background: hex(0x2F0A23), text: hex(0xE8E8E8), command: hex(0xFF92D2),
        environment: hex(0xCBA5FF), math: hex(0x4ECD73), brace: hex(0xCCB2C0),
        comment: hex(0xA8BFB4), heading: hex(0xFBEEF2),
        selection: hex(0x5B2B3F), cursor: hex(0xFF92D2))

    // Lavender: lilac paper, violet ink: violet commands, raspberry environments, green maths,
    // sand comments; a violet night.
    private static let lavenderLight = EditorPalette(
        name: "lavender-light", isDark: false,
        background: hex(0xF3EEFF), text: hex(0x443E58), command: hex(0x8152C3),
        environment: hex(0xBF346D), math: hex(0x007C3A), brace: hex(0x706B81),
        comment: hex(0x786D5B), heading: hex(0x332A4B),
        selection: hex(0xEAE0FF), cursor: hex(0x8152C3))
    private static let lavenderDark = EditorPalette(
        name: "lavender-dark", isDark: true,
        background: hex(0x201136), text: hex(0xE8E8E8), command: hex(0xD2A2FF),
        environment: hex(0xFF93C8), math: hex(0x35CE7E), brace: hex(0xBDB5CE),
        comment: hex(0xC4B8A4), heading: hex(0xF3F0FB),
        selection: hex(0x43335E), cursor: hex(0xD2A2FF))
}
