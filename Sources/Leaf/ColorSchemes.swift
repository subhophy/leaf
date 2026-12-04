import AppKit

/// The editor's colour schemes, each in a light and a dark variant, built from six palettes of
/// four colours each (the backgrounds, text, selections and the hues of the code colours come
/// from them). The colours below are the Opaque look; `Contrast` adapts them to each background
/// and decides which schemes stay legible there (`Look.legible`), so the Colors menu offers only
/// those. Code colours are vivid (near the most colourful sRGB allows at their lightness) and a
/// lightness step apart, so the kinds stay apart under every common colour-vision deficiency.
enum EditorColors: String, CaseIterable, Identifiable {
    case seaside, coral, picnic, fern, blossom, sage
    var id: String { rawValue }

    var label: String {
        switch self {
        case .seaside: return "Seaside"
        case .coral: return "Coral"
        case .picnic: return "Picnic"
        case .fern: return "Fern"
        case .blossom: return "Blossom"
        case .sage: return "Sage"
        }
    }

    func palette(dark: Bool) -> EditorPalette {
        switch (self, dark) {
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
        case (.sage, false): return Self.sageLight
        case (.sage, true): return Self.sageDark
        }
    }

    private static func hex(_ v: UInt32) -> NSColor { EditorPalette.hex(v) }

    // Seaside: cream, sage mint, dusty blue and orange: blue commands, sea-green
    // environments, burnt-orange maths; the dark variant sets them on deep harbour blue.
    private static let seasideLight = EditorPalette(
        name: "seaside-light", isDark: false,
        background: hex(0xFDF5D3), text: hex(0x1D2F44), command: hex(0x1769BE),
        environment: hex(0x166C48), math: hex(0xA23D14), brace: hex(0x607187),
        comment: hex(0x5E756E), heading: hex(0x08203B),
        selection: hex(0xC1DFD5), cursor: hex(0x8F3800)), cursor: hex(0x8F3800))
    private static let seasideDark = EditorPalette(
        name: "seaside-dark", isDark: true,
        background: hex(0x172433), text: hex(0xEDE5C4), command: hex(0x82C3FA),
        environment: hex(0x3BE5D4), math: hex(0xFBAF75), brace: hex(0xBEB5A1),
        comment: hex(0xBBB5A8), heading: hex(0xF2E5B0),
        selection: hex(0x32445A), cursor: hex(0xFFC2A2)), cursor: hex(0xFFC2A2))

    // Coral: dark teal, coral, peach and sage teal: teal commands, green environments,
    // coral-red maths on blush paper; the dark variant sets sky blue, sea green and coral on
    // deep teal.
    private static let coralLight = EditorPalette(
        name: "coral-light", isDark: false,
        background: hex(0xFFF1ED), text: hex(0x1D3947), command: hex(0x196EA9),
        environment: hex(0x166D34), math: hex(0xB31C25), brace: hex(0x577482),
        comment: hex(0x5C7571), heading: hex(0x042B3A),
        selection: hex(0xF4CDC6), cursor: hex(0x9A2929)), cursor: hex(0x9A2929))
    private static let coralDark = EditorPalette(
        name: "coral-dark", isDark: true,
        background: hex(0x0F2934), text: hex(0xF7DFD5), command: hex(0x39D9F9),
        environment: hex(0x6BE6AA), math: hex(0xFAA38D), brace: hex(0xA9B9CA),
        comment: hex(0xADB8C3), heading: hex(0xFFDCD1),
        selection: hex(0x2E5263), cursor: hex(0xFFC1BB)), cursor: hex(0xFFC1BB))

    // Picnic: tomato red, peach, cream and lime: red commands, leaf-green environments,
    // amber maths on cream; the dark variant sets salmon, lime and gold on dark cocoa.
    private static let picnicLight = EditorPalette(
        name: "picnic-light", isDark: false,
        background: hex(0xFEF2D9), text: hex(0x402218), command: hex(0xBC1F28),
        environment: hex(0x177137), math: hex(0x764C10), brace: hex(0x637181),
        comment: hex(0x67717B), heading: hex(0x3A0F09),
        selection: hex(0xF9CDB4), cursor: hex(0xA80A00)), cursor: hex(0xA80A00))
    private static let picnicDark = EditorPalette(
        name: "picnic-dark", isDark: true,
        background: hex(0x251814), text: hex(0xDDE6EE), command: hex(0xFCC0B5),
        environment: hex(0x94DD84), math: hex(0xE6B542), brace: hex(0xA6B6C7),
        comment: hex(0xAAB5C0), heading: hex(0xFFDDC9),
        selection: hex(0x5A3930), cursor: hex(0xFFBEB2)), cursor: hex(0xFFBEB2))

    // Fern: navy, slate and two pale greens: indigo commands, fern-green environments, ochre
    // maths on pale green; the dark variant sets periwinkle, green and gold on navy.
    private static let fernLight = EditorPalette(
        name: "fern-light", isDark: false,
        background: hex(0xF2FBE5), text: hex(0x212733), command: hex(0x314DC6),
        environment: hex(0x197827), math: hex(0x9F5517), brace: hex(0x7A715F),
        comment: hex(0x787265), heading: hex(0x1A233A),
        selection: hex(0xD3E6BB), cursor: hex(0x425D00)), cursor: hex(0x425D00))
    private static let fernDark = EditorPalette(
        name: "fern-dark", isDark: true,
        background: hex(0x212733), text: hex(0xDDEBC7), command: hex(0xCFDBFC),
        environment: hex(0x99E289), math: hex(0xF0D25C), brace: hex(0xC0B6A2),
        comment: hex(0xBDB6A9), heading: hex(0xD6EFB6),
        selection: hex(0x36415A), cursor: hex(0xB8DC85)), cursor: hex(0xB8DC85))

    // Blossom: pinks, cream and apricot: rose commands, violet environments, apricot maths
    // on cream; the dark variant sets pale pink, orchid and gold on deep plum.
    private static let blossomLight = EditorPalette(
        name: "blossom-light", isDark: false,
        background: hex(0xFCF4DF), text: hex(0x45252D), command: hex(0xAE1B5A),
        environment: hex(0x6E34B3), math: hex(0x9C5416), brace: hex(0x637281),
        comment: hex(0x68717C), heading: hex(0x3E121F),
        selection: hex(0xF8D0D8), cursor: hex(0xA0194D)), cursor: hex(0xA0194D))
    private static let blossomDark = EditorPalette(
        name: "blossom-dark", isDark: true,
        background: hex(0x2F1D21), text: hex(0xEFE4C7), command: hex(0xFCC7DF),
        environment: hex(0xE3AEFB), math: hex(0xFBC565), brace: hex(0xA7B7C8),
        comment: hex(0xACB7C2), heading: hex(0xFFDAD9),
        selection: hex(0x57383F), cursor: hex(0xFFBECB)), cursor: hex(0xFFBECB))

    // Sage: greys of sage and a mint white: blue commands, green environments, terracotta
    // maths on mint; the dark variant sets them on deep moss.
    private static let sageLight = EditorPalette(
        name: "sage-light", isDark: false,
        background: hex(0xEBF8EA), text: hex(0x253221), command: hex(0x1561B4),
        environment: hex(0x266C13), math: hex(0xBE2517), brace: hex(0x64755E),
        comment: hex(0x677362), heading: hex(0x16270E),
        selection: hex(0xC8DFC7), cursor: hex(0x345D21)), cursor: hex(0x345D21))
    private static let sageDark = EditorPalette(
        name: "sage-dark", isDark: true,
        background: hex(0x1E251B), text: hex(0xD6ECD5), command: hex(0x7CD2FB),
        environment: hex(0x9BE48B), math: hex(0xFAA86E), brace: hex(0xAABCA3),
        comment: hex(0xADBBA8), heading: hex(0xD2EFC7),
        selection: hex(0x3A4734), cursor: hex(0xB6DAA5)), cursor: hex(0xB6DAA5))
}
