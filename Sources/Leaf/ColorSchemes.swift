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
/// APCA Lc 75, the rest 4.5:1 and Lc 60) and at least 4:1 on the selection. The colours below are
/// the Opaque look; `Contrast` adapts them to each background, only as far as the floors need.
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

    // Classic: plain white or black paper and neutral greys, with the colours most code editors
    // use by default: blue commands, violet environments, red (dark: orange) maths, green comments. Its
    // PDF pages lie on grey, as in Preview, to stand apart from the white paper.
    private static let classicLight = EditorPalette(
        name: "classic-light", isDark: false,
        background: hex(0xFFFFFF), text: hex(0x1F1F1F), command: hex(0x0559D2),
        environment: hex(0x8831B3), math: hex(0xB02B27), brace: hex(0x5F5F5F),
        comment: hex(0x357A3A), heading: hex(0x000000),
        selection: hex(0xD1E7FF), cursor: hex(0x0559D2), pdfGround: hex(0xDADADA))
    private static let classicDark = EditorPalette(
        name: "classic-dark", isDark: true,
        background: hex(0x000000), text: hex(0xDEDEDE), command: hex(0x74B7FB),
        environment: hex(0xD79BF2), math: hex(0xFAA178), brace: hex(0xB2B2B2),
        comment: hex(0x8DBF87), heading: hex(0xFFFFFF),
        selection: hex(0x1D3F63), cursor: hex(0x74B7FB), pdfGround: hex(0x3A3A3A))

    // Paper: warm white or charcoal paper with a paper texture. Light's F4F2EB is the paper's
    // average, about as light as its texture allows: the base under it is almost white (see
    // `PaperGrain.base`). Written in inks, blue commands, red environments and
    // bottle-green maths, with pencil-grey comments; in light, a highlighter's yellow selection.
    private static let paperLight = EditorPalette(
        name: "paper-light", isDark: false,
        background: hex(0xF4F2EB), text: hex(0x333333), command: hex(0x2B528B),
        environment: hex(0x91362F), math: hex(0x275F44), brace: hex(0x636363),
        comment: hex(0x6C6C6C), heading: hex(0x1B1B1B),
        selection: hex(0xF8ECB3), cursor: hex(0x2B528B), grain: true)
    private static let paperDark = EditorPalette(
        name: "paper-dark", isDark: true,
        background: hex(0x202020), text: hex(0xDCDBD8), command: hex(0x97BDF0),
        environment: hex(0xEFA291), math: hex(0x99D0AB), brace: hex(0xBABABA),
        comment: hex(0xB6B6B6), heading: hex(0xF2F2F2),
        selection: hex(0x364355), cursor: hex(0x97BDF0), grain: true)

    // Seaside: a calm day at the shore: sea-blue commands, lagoon environments, driftwood maths
    // (dark: sand), pebble-grey comments and a sandy selection on sky-blue paper; a deep ocean
    // night. Comments are warm grey so they never read as the lagoon's teal.
    private static let seasideLight = EditorPalette(
        name: "seaside-light", isDark: false,
        background: hex(0xDFF5FF), text: hex(0x395367), command: hex(0x1D73AA),
        environment: hex(0x007B76), math: hex(0xA05D0B), brace: hex(0x5B707B),
        comment: hex(0x746A5C), heading: hex(0x193E5A),
        selection: hex(0xF6E5BD), cursor: hex(0x1D73AA))
    private static let seasideDark = EditorPalette(
        name: "seaside-dark", isDark: true,
        background: hex(0x031E2E), text: hex(0xD4E4EE), command: hex(0x72C5F9),
        environment: hex(0x65D4C6), math: hex(0xEBBC6F), brace: hex(0xA6B8C2),
        comment: hex(0xBEB2A3), heading: hex(0xE4F3F9),
        selection: hex(0x154257), cursor: hex(0x72C5F9))

    // Coral: a reef: coral commands, lagoon environments, anemone-violet maths and rosewood ink on
    // shell-pink paper; a wine night.
    private static let coralLight = EditorPalette(
        name: "coral-light", isDark: false,
        background: hex(0xFFEEEB), text: hex(0x5A373A), command: hex(0xC33F2C),
        environment: hex(0x13797E), math: hex(0x8959AA), brace: hex(0x7F6867),
        comment: hex(0x82685A), heading: hex(0x4C1B24),
        selection: hex(0xFFE2CB), cursor: hex(0xC33F2C))
    private static let coralDark = EditorPalette(
        name: "coral-dark", isDark: true,
        background: hex(0x2C0E12), text: hex(0xEFDFDC), command: hex(0xFE9984),
        environment: hex(0x77CFCF), math: hex(0xCDA8EF), brace: hex(0xC5B0AF),
        comment: hex(0xC9B0A2), heading: hex(0xFFEBE5),
        selection: hex(0x582F35), cursor: hex(0xFE9984))

    // Picnic: crisp: leaf-green commands, tomato environments, gingham-blue maths and cocoa ink on
    // butter paper; an indigo dusk.
    private static let picnicLight = EditorPalette(
        name: "picnic-light", isDark: false,
        background: hex(0xFFF6D5), text: hex(0x4C382D), command: hex(0x31802A),
        environment: hex(0xCC3B27), math: hex(0x2970C9), brace: hex(0x7C6D5D),
        comment: hex(0x7B6E59), heading: hex(0x43241C),
        selection: hex(0xFFE4E3), cursor: hex(0x31802A))
    private static let picnicDark = EditorPalette(
        name: "picnic-dark", isDark: true,
        background: hex(0x111733), text: hex(0xEAE4D5), command: hex(0x84D17C),
        environment: hex(0xFF9989), math: hex(0x80BDFB), brace: hex(0xBCB4A6),
        comment: hex(0xBBB4A1), heading: hex(0xFAF0D2),
        selection: hex(0x2D3B62), cursor: hex(0x84D17C))

    // Fern: a calm forest floor: fern-green commands, bark environments, stream-blue maths and
    // forest ink on pale green paper; a forest night.
    private static let fernLight = EditorPalette(
        name: "fern-light", isDark: false,
        background: hex(0xE9FAE5), text: hex(0x2E4636), command: hex(0x327E3C),
        environment: hex(0x996432), math: hex(0x337798), brace: hex(0x647466),
        comment: hex(0x6C725B), heading: hex(0x133621),
        selection: hex(0xD6F3BF), cursor: hex(0x327E3C))
    private static let fernDark = EditorPalette(
        name: "fern-dark", isDark: true,
        background: hex(0x091E14), text: hex(0xDCE6DA), command: hex(0x86CF8B),
        environment: hex(0xE4B478), math: hex(0x80C6E1), brace: hex(0xAAB8AC),
        comment: hex(0xB1B89F), heading: hex(0xEAF5E0),
        selection: hex(0x29452F), cursor: hex(0x86CF8B))

    // Blossom: a cherry tree in spring: cherry-pink commands, young-leaf environments, sky-blue
    // maths and plum ink on blush paper; a plum night.
    private static let blossomLight = EditorPalette(
        name: "blossom-light", isDark: false,
        background: hex(0xFFECF2), text: hex(0x4E3343), command: hex(0xBC3D75),
        environment: hex(0x327B41), math: hex(0x4F69B6), brace: hex(0x7C6770),
        comment: hex(0x7A6778), heading: hex(0x481C33),
        selection: hex(0xFFDBEA), cursor: hex(0xBC3D75))
    private static let blossomDark = EditorPalette(
        name: "blossom-dark", isDark: true,
        background: hex(0x29111F), text: hex(0xECDFE4), command: hex(0xFA98BC),
        environment: hex(0x8CD195), math: hex(0x96B8F5), brace: hex(0xC1B0B7),
        comment: hex(0xC0B0C1), heading: hex(0xFFEAF1),
        selection: hex(0x533044), cursor: hex(0xFA98BC))

    // Lavender: a calm field: violet commands, sage environments, dusty-rose maths and violet ink on
    // lilac paper; a violet night.
    private static let lavenderLight = EditorPalette(
        name: "lavender-light", isDark: false,
        background: hex(0xF4EDFF), text: hex(0x413B55), command: hex(0x7A5ABD),
        environment: hex(0x397862), math: hex(0xAD4C6C), brace: hex(0x6E6A7D),
        comment: hex(0x666B81), heading: hex(0x322755),
        selection: hex(0xE9DEFF), cursor: hex(0x7A5ABD))
    private static let lavenderDark = EditorPalette(
        name: "lavender-dark", isDark: true,
        background: hex(0x1D1530), text: hex(0xE4E0ED), command: hex(0xC4A8F8),
        environment: hex(0x90CEB2), math: hex(0xF19CAF), brace: hex(0xB6B3C2),
        comment: hex(0xAFB4C9), heading: hex(0xF2EDFF),
        selection: hex(0x3F355E), cursor: hex(0xC4A8F8))
}
