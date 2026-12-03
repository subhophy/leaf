import AppKit

/// The editor's colour schemes, each in a light and a dark variant. Apart from Leaf's own two
/// (Leaf and Postcard), the colours come from each scheme's published palette (all under the MIT
/// licence; credited in the README).
///
/// Every scheme maps them to LaTeX the same way, as a split-complementary harmony: commands a cool
/// blue or violet, environment names a green or teal beside it, maths the one warm accent, braces
/// and comments muted greys; red is left for errors. `ladder` lists the accents from faintest to
/// strongest, the order that keeps neighbours apart under colour-blindness simulations. Every
/// scheme then goes through the same tuning (`Contrast`): APCA and WCAG floors, lightness steps
/// between the kinds, dusty accents and a ceiling against glow.
enum EditorColors: String, CaseIterable, Identifiable {
    case leaf, postcard, solarized, nord, catppuccin, github, gruvbox
    var id: String { rawValue }

    var label: String {
        switch self {
        case .leaf: return "Leaf"
        case .postcard: return "Postcard"
        case .solarized: return "Solarized"
        case .nord: return "Nord"
        case .catppuccin: return "Catppuccin"
        case .github: return "GitHub"
        case .gruvbox: return "Gruvbox"
        }
    }

    func palette(dark: Bool) -> EditorPalette {
        switch (self, dark) {
        case (.leaf, false): return .paper
        case (.leaf, true): return .graphite
        case (.postcard, false): return Self.postcardLight
        case (.postcard, true): return Self.postcardDark
        case (.solarized, false): return Self.solarizedLight
        case (.solarized, true): return Self.solarizedDark
        case (.nord, false): return Self.nordLight
        case (.nord, true): return Self.nordDark
        case (.catppuccin, false): return Self.catppuccinLatte
        case (.catppuccin, true): return Self.catppuccinMocha
        case (.github, false): return Self.githubLight
        case (.github, true): return Self.githubDark
        case (.gruvbox, false): return Self.gruvboxLight
        case (.gruvbox, true): return Self.gruvboxDark
        }
    }

    private static let hex = EditorPalette.hex

    // Postcard, Leaf's own soft pastels: powder-blue commands and mint environments against salmon
    // maths, with sand braces and mauve-grey comments. The dark variant shows
    // them as they are on dusk plum; the light one puts them on blush paper, where the tuning
    // deepens them into dusty mid-tones of the same hues.
    private static let postcardLight = EditorPalette(
        name: "postcard-light", isDark: false,
        background: hex(0xF8E8E3, 1), text: hex(0x4A3A40, 1), command: hex(0x9DB8D6, 1),
        environment: hex(0xA8D8C0, 1), math: hex(0xF6B49A, 1), brace: hex(0xE6C27A, 1),
        comment: hex(0xB8A8B8, 1), heading: hex(0x3A2B31, 1),
        selection: hex(0xD6E4F0, 1), cursor: hex(0xC46A7A, 1),
        ladder: [.command, .environment, .math])
    private static let postcardDark = EditorPalette(
        name: "postcard-dark", isDark: true,
        background: hex(0x2A2630, 1), text: hex(0xEDE3DA, 1), command: hex(0x9DB8D6, 1),
        environment: hex(0xA8D8C0, 1), math: hex(0xF6B49A, 1), brace: hex(0xE6C27A, 1),
        comment: hex(0xB8A8B8, 1), heading: hex(0xF6D8DC, 1),
        selection: hex(0x4A4058, 1), cursor: hex(0xF2A7B5, 1),
        ladder: [.environment, .math, .command])

    // Solarized (Ethan Schoonover): blue commands, green environments, orange maths on the base tones.
    private static let solarizedLight = EditorPalette(
        name: "solarized-light", isDark: false,
        background: hex(0xFDF6E3, 1), text: hex(0x657B83, 1), command: hex(0x268BD2, 1),
        environment: hex(0x859900, 1), math: hex(0xCB4B16, 1), brace: hex(0x93A1A1, 1),
        comment: hex(0x93A1A1, 1), heading: hex(0x586E75, 1),
        selection: hex(0xEEE8D5, 1), cursor: hex(0x586E75, 1),
        ladder: [.math, .environment, .command])
    private static let solarizedDark = EditorPalette(
        name: "solarized-dark", isDark: true,
        background: hex(0x002B36, 1), text: hex(0x839496, 1), command: hex(0x268BD2, 1),
        environment: hex(0x859900, 1), math: hex(0xCB4B16, 1), brace: hex(0x586E75, 1),
        comment: hex(0x586E75, 1), heading: hex(0x93A1A1, 1),
        selection: hex(0x073642, 1), cursor: hex(0x93A1A1, 1),
        ladder: [.command, .environment, .math])

    // Nord (Arctic Ice Studio): a Frost blue for commands, Aurora green and orange for environments
    // and maths, Polar Night grey for comments; the light variant puts them on Snow Storm.
    private static let nordLight = EditorPalette(
        name: "nord-light", isDark: false,
        background: hex(0xECEFF4, 1), text: hex(0x2E3440, 1), command: hex(0x5E81AC, 1),
        environment: hex(0xA3BE8C, 1), math: hex(0xD08770, 1), brace: hex(0x4C566A, 1),
        comment: hex(0x4C566A, 1), heading: hex(0x3B4252, 1),
        selection: hex(0xD8DEE9, 1), cursor: hex(0x2E3440, 1),
        ladder: [.environment, .command, .math])
    private static let nordDark = EditorPalette(
        name: "nord-dark", isDark: true,
        background: hex(0x2E3440, 1), text: hex(0xD8DEE9, 1), command: hex(0x5E81AC, 1),
        environment: hex(0xA3BE8C, 1), math: hex(0xD08770, 1), brace: hex(0x4C566A, 1),
        comment: hex(0x4C566A, 1), heading: hex(0xECEFF4, 1),
        selection: hex(0x434C5E, 1), cursor: hex(0xD8DEE9, 1),
        ladder: [.environment, .command, .math])

    // Catppuccin, Latte (light) and Mocha (dark): mauve commands, green environments, peach maths.
    private static let catppuccinLatte = EditorPalette(
        name: "catppuccin-latte", isDark: false,
        background: hex(0xEFF1F5, 1), text: hex(0x4C4F69, 1), command: hex(0x8839EF, 1),
        environment: hex(0x40A02B, 1), math: hex(0xFE640B, 1), brace: hex(0x7C7F93, 1),
        comment: hex(0x8C8FA1, 1), heading: hex(0x4C4F69, 1),
        selection: hex(0xCCD0DA, 1), cursor: hex(0xDC8A78, 1),
        ladder: [.environment, .command, .math])
    private static let catppuccinMocha = EditorPalette(
        name: "catppuccin-mocha", isDark: true,
        background: hex(0x1E1E2E, 1), text: hex(0xCDD6F4, 1), command: hex(0xCBA6F7, 1),
        environment: hex(0xA6E3A1, 1), math: hex(0xFAB387, 1), brace: hex(0x9399B2, 1),
        comment: hex(0x7F849C, 1), heading: hex(0xB4BEFE, 1),
        selection: hex(0x45475A, 1), cursor: hex(0xF5E0DC, 1),
        ladder: [.math, .command, .environment])

    // GitHub's syntax colours from Primer, light and dark: purple commands, green environments,
    // orange maths.
    private static let githubLight = EditorPalette(
        name: "github-light", isDark: false,
        background: hex(0xFFFFFF, 1), text: hex(0x1F2328, 1), command: hex(0x8250DF, 1),
        environment: hex(0x116329, 1), math: hex(0x953800, 1), brace: hex(0x57606A, 1),
        comment: hex(0x6E7781, 1), heading: hex(0x1F2328, 1),
        selection: hex(0xB6E3FF, 1), cursor: hex(0x1F2328, 1),
        ladder: [.math, .environment, .command])
    private static let githubDark = EditorPalette(
        name: "github-dark", isDark: true,
        background: hex(0x0D1117, 1), text: hex(0xE6EDF3, 1), command: hex(0xD2A8FF, 1),
        environment: hex(0x7EE787, 1), math: hex(0xFFA657, 1), brace: hex(0xB1BAC4, 1),
        comment: hex(0x8B949E, 1), heading: hex(0xF0F6FC, 1),
        selection: hex(0x264F78, 1), cursor: hex(0xE6EDF3, 1),
        ladder: [.math, .command, .environment])

    // Gruvbox (Pavel Pertsev), light and dark: blue commands, aqua environments, yellow maths on
    // cream or charcoal.
    private static let gruvboxLight = EditorPalette(
        name: "gruvbox-light", isDark: false,
        background: hex(0xFBF1C7, 1), text: hex(0x3C3836, 1), command: hex(0x076678, 1),
        environment: hex(0x427B58, 1), math: hex(0xB57614, 1), brace: hex(0x7C6F64, 1),
        comment: hex(0x928374, 1), heading: hex(0x282828, 1),
        selection: hex(0xD5C4A1, 1), cursor: hex(0x3C3836, 1),
        ladder: [.command, .environment, .math])
    private static let gruvboxDark = EditorPalette(
        name: "gruvbox-dark", isDark: true,
        background: hex(0x282828, 1), text: hex(0xEBDBB2, 1), command: hex(0x83A598, 1),
        environment: hex(0x8EC07C, 1), math: hex(0xFABD2F, 1), brace: hex(0xA89984, 1),
        comment: hex(0x928374, 1), heading: hex(0xFBF1C7, 1),
        selection: hex(0x504945, 1), cursor: hex(0xEBDBB2, 1),
        ladder: [.environment, .math, .command])
}
