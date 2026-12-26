import AppKit

/// The editor's colour schemes, each in a light and a dark variant: Classic, plain white or black
/// paper with the familiar code-editor colours; Paper, textured white or charcoal paper with ink
/// colours; and six tinted ones, each designed by hand around its name, on its own part of the
/// colour wheel.
///
/// A scheme is either calm (Seaside, Fern, Lavender, Paper: soft inks) or crisp (the others:
/// livelier code colours on a deeper ink), whichever suits its name. Its commands, environments and
/// maths are told apart by hue. A dark variant is its light twin at night: the same colour names
/// on a deep ground of the scheme's own.
///
/// Every colour keeps the legibility floors of `Contrast` on its paper (text and headings 7:1 and
/// APCA Lc 75, code colours 5.5:1 and Lc 68, comments and braces 4.5:1 and Lc 60), and on the
/// selection 4:1 (comments and braces 3:1). The colours below are
/// the Opaque look; `Contrast` adapts them to each background, only as far as the floors need.
enum EditorColors: String, CaseIterable, Identifiable {
    case classic, paper, seaside, coral, picnic, fern, blossom, lavender
    var id: String { rawValue }

    var label: String { rawValue.capitalized }

    func palette(dark: Bool) -> EditorPalette { dark ? palettes.dark : palettes.light }

    private var palettes: (light: EditorPalette, dark: EditorPalette) {
        switch self {
        case .classic:  return (Self.classicLight, Self.classicDark)
        case .paper:    return (Self.paperLight, Self.paperDark)
        case .seaside:  return (Self.seasideLight, Self.seasideDark)
        case .coral:    return (Self.coralLight, Self.coralDark)
        case .picnic:   return (Self.picnicLight, Self.picnicDark)
        case .fern:     return (Self.fernLight, Self.fernDark)
        case .blossom:  return (Self.blossomLight, Self.blossomDark)
        case .lavender: return (Self.lavenderLight, Self.lavenderDark)
        }
    }

    private static func hex(_ v: UInt32) -> NSColor { EditorPalette.hex(v) }

    // Classic: plain white or black paper and neutral greys, with the colours most code editors
    // use by default: blue commands, violet environments, red (dark: orange) maths, green comments. Its
    // PDF pages lie on grey, as in Preview, to stand apart from the white paper.
    private static let classicLight = EditorPalette(
        name: "classic-light", isDark: false,
        background: hex(0xFFFFFF), text: hex(0x1F1F1F), command: hex(0x0058D4),
        environment: hex(0x8D1EBE), math: hex(0xB91218), brace: hex(0x5F5F5F),
        comment: hex(0x357A3A), heading: hex(0x000000),
        selection: hex(0xD1E7FF), cursor: hex(0x0058D4), pdfGround: hex(0xDADADA))
    private static let classicDark = EditorPalette(
        name: "classic-dark", isDark: true,
        background: hex(0x000000), text: hex(0xDEDEDE), command: hex(0x8CC4FF),
        environment: hex(0xE4A8FF), math: hex(0xFFB391), brace: hex(0xB2B2B2),
        comment: hex(0x8DBF87), heading: hex(0xFFFFFF),
        selection: hex(0x1D3F63), cursor: hex(0x8CC4FF), pdfGround: hex(0x3A3A3A))

    // Paper: warm white or charcoal paper with a paper texture. Light's F4F2EB is the paper's
    // average, about as light as its texture allows: the base under it is almost white (see
    // `PaperGrain.base`). Written in inks, blue commands, red environments and
    // bottle-green maths, with pencil-grey comments; in light, a highlighter's yellow selection.
    private static let paperLight = EditorPalette(
        name: "paper-light", isDark: false,
        background: hex(0xF4F2EB), text: hex(0x333333), command: hex(0x235193),
        environment: hex(0x982D27), math: hex(0x1B6142), brace: hex(0x636363),
        comment: hex(0x6C6C6C), heading: hex(0x1B1B1B),
        selection: hex(0xF9EAA5), cursor: hex(0x235193), grain: true)
    private static let paperDark = EditorPalette(
        name: "paper-dark", isDark: true,
        background: hex(0x202020), text: hex(0xDCDBD8), command: hex(0xA4CAFF),
        environment: hex(0xFFAE9D), math: hex(0x9FE0B5), brace: hex(0xBABABA),
        comment: hex(0xB6B6B6), heading: hex(0xF2F2F2),
        selection: hex(0x364355), cursor: hex(0xA4CAFF), grain: true)

    // Seaside: a calm day at the shore: sea-blue commands, lagoon environments, driftwood maths
    // (dark: sand), pebble-grey comments and a sandy selection on sky-blue paper; a deep ocean
    // night. Comments are warm grey so they never read as the lagoon's teal.
    private static let seasideLight = EditorPalette(
        name: "seaside-light", isDark: false,
        background: hex(0xDFF5FF), text: hex(0x395367), command: hex(0x2662A1),
        environment: hex(0x166D56), math: hex(0x905200), brace: hex(0x5B707B),
        comment: hex(0x746A5C), heading: hex(0x193E5A),
        selection: hex(0xF6E5BC), cursor: hex(0x2662A1))
    private static let seasideDark = EditorPalette(
        name: "seaside-dark", isDark: true,
        background: hex(0x031E2E), text: hex(0xD4E4EE), command: hex(0x94C6FF),
        environment: hex(0x5FDEB7), math: hex(0xF7BF63), brace: hex(0xA6B8C2),
        comment: hex(0xBEB2A3), heading: hex(0xE4F3F9),
        selection: hex(0x154257), cursor: hex(0x94C6FF))

    // Coral: a reef: coral commands, lagoon environments, anemone-violet maths and rosewood ink on
    // shell-pink paper; a wine night.
    private static let coralLight = EditorPalette(
        name: "coral-light", isDark: false,
        background: hex(0xFFEEEB), text: hex(0x5A373A), command: hex(0xBE1B03),
        environment: hex(0x006C71), math: hex(0x7F48A5), brace: hex(0x7F6867),
        comment: hex(0x82685A), heading: hex(0x4C1B24),
        selection: hex(0xFFD7AA), cursor: hex(0xBE1B03))
    private static let coralDark = EditorPalette(
        name: "coral-dark", isDark: true,
        background: hex(0x2C0E12), text: hex(0xEFDFDC), command: hex(0xFFAC9B),
        environment: hex(0x74DEDE), math: hex(0xDAB3FF), brace: hex(0xC5B0AF),
        comment: hex(0xC9B0A2), heading: hex(0xFFEBE5),
        selection: hex(0x582F35), cursor: hex(0xFFAC9B))

    // Picnic: crisp: leaf-green commands, tomato environments, gingham-blue maths and cocoa ink on
    // butter paper; an indigo dusk.
    private static let picnicLight = EditorPalette(
        name: "picnic-light", isDark: false,
        background: hex(0xFFF6D5), text: hex(0x4C382D), command: hex(0x0A7400),
        environment: hex(0xC21800), math: hex(0x0060C2), brace: hex(0x7C6D5D),
        comment: hex(0x7B6E59), heading: hex(0x43241C),
        selection: hex(0xFFDBEA), cursor: hex(0x0A7400))
    private static let picnicDark = EditorPalette(
        name: "picnic-dark", isDark: true,
        background: hex(0x111733), text: hex(0xEAE4D5), command: hex(0x86E07C),
        environment: hex(0xFFAC9E), math: hex(0x93C8FF), brace: hex(0xBCB4A6),
        comment: hex(0xBBB4A1), heading: hex(0xFAF0D2),
        selection: hex(0x2D3B62), cursor: hex(0x86E07C))

    // Fern: a calm forest floor: fern-green commands, bark environments, stream-blue maths and
    // forest ink on pale green paper; a forest night.
    private static let fernLight = EditorPalette(
        name: "fern-light", isDark: false,
        background: hex(0xE9FAE5), text: hex(0x2E4636), command: hex(0x097324),
        environment: hex(0x905410), math: hex(0x0B6B90), brace: hex(0x647466),
        comment: hex(0x6C725B), heading: hex(0x133621),
        selection: hex(0xCDEFAB), cursor: hex(0x097324))
    private static let fernDark = EditorPalette(
        name: "fern-dark", isDark: true,
        background: hex(0x091E14), text: hex(0xDCE6DA), command: hex(0x81D788),
        environment: hex(0xEEB771), math: hex(0x7ACCEC), brace: hex(0xAAB8AC),
        comment: hex(0xB1B89F), heading: hex(0xEAF5E0),
        selection: hex(0x29452F), cursor: hex(0x81D788))

    // Blossom: a cherry tree in spring: cherry-pink commands, young-leaf environments, sky-blue
    // maths and plum ink on blush paper; a plum night.
    private static let blossomLight = EditorPalette(
        name: "blossom-light", isDark: false,
        background: hex(0xFFECF2), text: hex(0x4E3343), command: hex(0xB61968),
        environment: hex(0x0C702D), math: hex(0x3F5AB2), brace: hex(0x7C6770),
        comment: hex(0x7A6778), heading: hex(0x481C33),
        selection: hex(0xFEC9E0), cursor: hex(0xB61968))
    private static let blossomDark = EditorPalette(
        name: "blossom-dark", isDark: true,
        background: hex(0x29111F), text: hex(0xECDFE4), command: hex(0xFFA8C7),
        environment: hex(0x8EDF99), math: hex(0xA2C3FF), brace: hex(0xC1B0B7),
        comment: hex(0xC0B0C1), heading: hex(0xFFEAF1),
        selection: hex(0x533044), cursor: hex(0xFFA8C7))

    // Lavender: a calm field: violet commands, sage environments, dusty-rose maths and violet ink on
    // lilac paper; a violet night.
    private static let lavenderLight = EditorPalette(
        name: "lavender-light", isDark: false,
        background: hex(0xF4EDFF), text: hex(0x413B55), command: hex(0x7047B9),
        environment: hex(0x1B6D55), math: hex(0xA4365F), brace: hex(0x6E6A7D),
        comment: hex(0x666B81), heading: hex(0x322755),
        selection: hex(0xDFD0FF), cursor: hex(0x7047B9))
    private static let lavenderDark = EditorPalette(
        name: "lavender-dark", isDark: true,
        background: hex(0x1D1530), text: hex(0xE4E0ED), command: hex(0xD0B7FF),
        environment: hex(0x95DDBD), math: hex(0xFFA9BC), brace: hex(0xB6B3C2),
        comment: hex(0xAFB4C9), heading: hex(0xF2EDFF),
        selection: hex(0x3F355E), cursor: hex(0xD0B7FF))
}
