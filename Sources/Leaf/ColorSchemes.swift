import AppKit

/// The editor's colour schemes, each in a light and a dark variant: Classic, plain white or
/// charcoal paper with the familiar code-editor colours, and six tinted ones. All are pastel,
/// by one rule in OKLCH (Ottosson 2020): light papers are pale tints (L 0.97), dark grounds soft
/// tinted charcoal (L 0.25), never black; text is a soft tinted ink, and the three code colours
/// share one lightness and one moderate chroma (light 0.105 at L ≈ 0.55, dark 0.095 at L 0.835),
/// so they differ only in hue, at least 55° apart. Each colour is moved toward contrast only as
/// far as the legibility floor needs (text 7:1, the rest 4.5:1 and APCA Lc 60). The colours
/// below are the Opaque look; `Contrast` adapts them to each background.
enum EditorColors: String, CaseIterable, Identifiable {
    case classic, seaside, coral, picnic, fern, blossom, sage
    var id: String { rawValue }

    var label: String {
        switch self {
        case .classic: return "Classic"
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
        case (.sage, false): return Self.sageLight
        case (.sage, true): return Self.sageDark
        }
    }

    private static func hex(_ v: UInt32) -> NSColor { EditorPalette.hex(v) }

    // Classic: no tint, white or charcoal paper, with the colours most code editors use by
    // default, softened: blue commands, teal environments, rose (dark: apricot) maths, green
    // comments.
    private static let classicLight = EditorPalette(
        name: "classic-light", isDark: false,
        background: hex(0xFDFDFD), text: hex(0x424242), command: hex(0x4C75B1),
        environment: hex(0x008186), math: hex(0xAD5D58), brace: hex(0x737373),
        comment: hex(0x537D54), heading: hex(0x303030),
        selection: hex(0xC8E3FF), cursor: hex(0x3A69AD))
    private static let classicDark = EditorPalette(
        name: "classic-dark", isDark: true,
        background: hex(0x202020), text: hex(0xDFDFDF), command: hex(0x9FCEFF),
        environment: hex(0x79DDD7), math: hex(0xFFB49A), brace: hex(0xBFBFBF),
        comment: hex(0xA3C49B), heading: hex(0xE8E8E8),
        selection: hex(0x1C3F61), cursor: hex(0xA2CFFF))

    // Seaside: cream paper, mint selection: blue commands, sea-green environments, orange
    // maths; the dark variant sets periwinkle, aqua and apricot on harbour blue (periwinkle,
    // not blue, so the commands don't sink into the blue ground).
    private static let seasideLight = EditorPalette(
        name: "seaside-light", isDark: false,
        background: hex(0xFCF6DE), text: hex(0x32445A), command: hex(0x4371AC),
        environment: hex(0x007F62), math: hex(0xA25E35), brace: hex(0x627183),
        comment: hex(0x5A7472), heading: hex(0x1A314E),
        selection: hex(0xBAECDD), cursor: hex(0x9E511E))
    private static let seasideDark = EditorPalette(
        name: "seaside-dark", isDark: true,
        background: hex(0x182334), text: hex(0xE5E0CB), command: hex(0xC3C2FF),
        environment: hex(0x79DDD7), math: hex(0xF6BB88), brace: hex(0xB4C0D3),
        comment: hex(0xC0BBA9), heading: hex(0xF0E8CA),
        selection: hex(0x2E3E55), cursor: hex(0xFEBA7E))

    // Coral: blush paper, teal ink: blue commands, green environments, coral maths; the dark
    // variant sets aqua, sea green and coral with peach text on deep teal.
    private static let coralLight = EditorPalette(
        name: "coral-light", isDark: false,
        background: hex(0xFFF3EF), text: hex(0x244853), command: hex(0x1A76A1),
        environment: hex(0x2F7D50), math: hex(0xA85853), brace: hex(0x58737C),
        comment: hex(0x5A7376), heading: hex(0x003744),
        selection: hex(0xFFD4CE), cursor: hex(0xA34945))
    private static let coralDark = EditorPalette(
        name: "coral-dark", isDark: true,
        background: hex(0x0C272E), text: hex(0xF1DAD1), command: hex(0x77DBE6),
        environment: hex(0x9CDBA8), math: hex(0xFFB3A6), brace: hex(0xD1BAB0),
        comment: hex(0xA9BFC6), heading: hex(0xFFE1D3),
        selection: hex(0x1F434D), cursor: hex(0xFFB5A9))

    // Picnic: cream paper, cocoa ink, peach selection: red commands, leaf-green environments,
    // amber maths; the dark variant sets rose, lime and gold with cream text on cocoa.
    private static let picnicLight = EditorPalette(
        name: "picnic-light", isDark: false,
        background: hex(0xFFF5DE), text: hex(0x573A30), command: hex(0xA7575B),
        environment: hex(0x417C45), math: hex(0x916717), brace: hex(0x607183),
        comment: hex(0x627180), heading: hex(0x492518),
        selection: hex(0xFED7BE), cursor: hex(0xA2484E))
    private static let picnicDark = EditorPalette(
        name: "picnic-dark", isDark: true,
        background: hex(0x311D14), text: hex(0xE8DFCB), command: hex(0xFFB0B9),
        environment: hex(0xA6D9A0), math: hex(0xEAC280), brace: hex(0xB1C1D2),
        comment: hex(0xAFBDCB), heading: hex(0xF4E6CA),
        selection: hex(0x52352B), cursor: hex(0xFFB3BB))

    // Fern: pale green paper, navy ink: indigo commands, teal environments (a step off the
    // green paper), ochre maths; the dark variant sets lilac, green and gold on deep spruce
    // (blue-green, so it stays apart from Seaside's navy and Sage's moss).
    private static let fernLight = EditorPalette(
        name: "fern-light", isDark: false,
        background: hex(0xEFFAE4), text: hex(0x37425B), command: hex(0x646AAE),
        environment: hex(0x007D78), math: hex(0x9B6325), brace: hex(0x7B6E59),
        comment: hex(0x796E5C), heading: hex(0x212F4F),
        selection: hex(0xD5E7C1), cursor: hex(0x007974))
    private static let fernDark = EditorPalette(
        name: "fern-dark", isDark: true,
        background: hex(0x0D2823), text: hex(0xDAE4D0), command: hex(0xD7BAFB),
        environment: hex(0xA2DAA3), math: hex(0xE5C580), brace: hex(0xCABEAA),
        comment: hex(0xC4BAA9), heading: hex(0xE0EDD1),
        selection: hex(0x1F453E), cursor: hex(0x9DDE9E))

    // Blossom: blush paper, plum ink: rose commands, violet environments, apricot maths, sage
    // comments; the dark variant sets pink, lavender and gold on plum, with sage-grey braces
    // and comments.
    private static let blossomLight = EditorPalette(
        name: "blossom-light", isDark: false,
        background: hex(0xFFF2F6), text: hex(0x563844), command: hex(0xA45771),
        environment: hex(0x7B62A6), math: hex(0x9C6127), brace: hex(0x5B7469),
        comment: hex(0x5E746A), heading: hex(0x482232),
        selection: hex(0xFFD1E1), cursor: hex(0x9E4766))
    private static let blossomDark = EditorPalette(
        name: "blossom-dark", isDark: true,
        background: hex(0x301C25), text: hex(0xF1DAD2), command: hex(0xFBAFCC),
        environment: hex(0xCDBDFF), math: hex(0xE8C380), brace: hex(0xB0C6B9),
        comment: hex(0xADC0B5), heading: hex(0xFFE0D6),
        selection: hex(0x4F3340), cursor: hex(0xFFB0CE))

    // Sage: mint paper, moss ink: blue commands, teal environments (a step off the mint
    // paper), terracotta maths; the dark variant sets sky blue, mint and peach on moss (mint,
    // a step off the moss's green).
    private static let sageLight = EditorPalette(
        name: "sage-light", isDark: false,
        background: hex(0xE9FCE9), text: hex(0x364831), command: hex(0x3275A8),
        environment: hex(0x007E74), math: hex(0xA75B48), brace: hex(0x657461),
        comment: hex(0x667463), heading: hex(0x1F3819),
        selection: hex(0xCAEACA), cursor: hex(0x007A70))
    private static let sageDark = EditorPalette(
        name: "sage-dark", isDark: true,
        background: hex(0x1A2717), text: hex(0xD5E5D5), command: hex(0x89D3FE),
        environment: hex(0x88DDBD), math: hex(0xFCB791), brace: hex(0xB6C4B2),
        comment: hex(0xB2BFAF), heading: hex(0xD8EFD8),
        selection: hex(0x30432C), cursor: hex(0x7CE2BD))
}
