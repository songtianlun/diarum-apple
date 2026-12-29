/// A colour scheme of the app, with a light and a dark version. The colours
/// are 0xRRGGBB. They live here so that tests can check their contrast.
public enum Palette: String, CaseIterable, Sendable {
    case citrus, sky, mint, grape, sunny, paper

    /// Used until another is chosen. AccentColor and LaunchBackground in the
    /// asset catalog have its colours.
    public static let standard = Palette.citrus

    public struct Colors: Sendable, Equatable {
        /// Behind everything.
        public let paper: UInt32
        /// Cards on the paper.
        public let card: UInt32
        /// Text, and less important text.
        public let ink: UInt32, faded: UInt32
        /// Thin borders.
        public let line: UInt32
        /// Buttons, links and whatever is chosen.
        public let accent: UInt32
        /// A soft fill of the same hue.
        public let wash: UInt32
        /// The gradient of the most prominent things, and what is on top of it.
        public let hero: [UInt32]
        public let onHero: UInt32
    }

    public func colors(dark: Bool) -> Colors { dark ? self.dark : light }

    private var light: Colors {
        switch self {
        case .citrus:
            Colors(paper: 0xFFF7F2, card: 0xFFFFFF, ink: 0x33201B, faded: 0x8A6255, line: 0xFBE0D4, accent: 0xC74300, wash: 0xFFE3D5,
                   hero: [0xFF6F91, 0xFF8552, 0xFFB84A], onHero: 0x40140A)
        case .sky:
            Colors(paper: 0xF3F9FF, card: 0xFFFFFF, ink: 0x14263D, faded: 0x54708F, line: 0xD8E8FA, accent: 0x0969DA, wash: 0xD9EBFF,
                   hero: [0x007FA8, 0x0E72E8, 0x5457EA], onHero: 0xFFFFFF)
        case .mint:
            Colors(paper: 0xF1FCF7, card: 0xFFFFFF, ink: 0x11302A, faded: 0x4B7266, line: 0xCFF0E3, accent: 0x057D5C, wash: 0xCCF5E5,
                   hero: [0x74E89B, 0x35DBB0, 0x3CCBE0], onHero: 0x06302A)
        case .grape:
            Colors(paper: 0xFAF7FF, card: 0xFFFFFF, ink: 0x281C44, faded: 0x6E6192, line: 0xE8DEFB, accent: 0x7C3AED, wash: 0xEADFFF,
                   hero: [0x6A45F0, 0x9A35EA, 0xCB2A9C], onHero: 0xFFFFFF)
        case .sunny:
            Colors(paper: 0xFFFCEF, card: 0xFFFFFF, ink: 0x33280D, faded: 0x79673A, line: 0xF6E8B4, accent: 0xA65A00, wash: 0xFFEDA6,
                   hero: [0xFFE04A, 0xFFC21F, 0xFF9B3D], onHero: 0x3D2700)
        case .paper:
            Colors(paper: 0xFAF8F4, card: 0xFFFFFF, ink: 0x4A3526, faded: 0x826D58, line: 0xEAE2D7, accent: 0x9A5B2B, wash: 0xF3ECE0,
                   hero: [0x9E6338, 0x5C3821], onHero: 0xFFFFFF)
        }
    }

    private var dark: Colors {
        switch self {
        case .citrus:
            Colors(paper: 0x17100E, card: 0x261A17, ink: 0xFCEEE8, faded: 0xC9A79B, line: 0x422D27, accent: 0xFF8B66, wash: 0x47271C,
                   hero: [0xF0587F, 0xF5743F, 0xF5A135], onHero: 0x380F06)
        case .sky:
            Colors(paper: 0x0B121C, card: 0x152131, ink: 0xEAF3FD, faded: 0x9BB3CE, line: 0x26384E, accent: 0x66B5FF, wash: 0x173556,
                   hero: [0x00708F, 0x0D63CC, 0x4A4DD6], onHero: 0xFFFFFF)
        case .mint:
            Colors(paper: 0x0A1512, card: 0x13231E, ink: 0xE6F8F1, faded: 0x94BAAC, line: 0x233C34, accent: 0x4ADEB0, wash: 0x123F32,
                   hero: [0x52D488, 0x25C6A0, 0x2BB4CA], onHero: 0x052923)
        case .grape:
            Colors(paper: 0x120E1C, card: 0x1F1830, ink: 0xF2EDFE, faded: 0xB3A5D3, line: 0x35294E, accent: 0xBD9BFF, wash: 0x38245F,
                   hero: [0x5B38D8, 0x842AD0, 0xB02387], onHero: 0xFFFFFF)
        case .sunny:
            Colors(paper: 0x15120A, card: 0x242012, ink: 0xFBF4DE, faded: 0xC4B486, line: 0x3E3720, accent: 0xFFCC40, wash: 0x463910,
                   hero: [0xFFD83D, 0xFFB91A, 0xF98F2E], onHero: 0x3D2700)
        case .paper:
            Colors(paper: 0x1A140F, card: 0x261E17, ink: 0xF0ECE5, faded: 0xB3A694, line: 0x3A2F25, accent: 0xE0A66B, wash: 0x32271D,
                   hero: [0x9E6338, 0x5C3821], onHero: 0xFFFFFF)
        }
    }
}
