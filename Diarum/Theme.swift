import DiarumCore
import Observation
import SwiftUI

/// Holds the chosen palette. Views that use its colours, through `Color.paper`
/// and the like, read it while drawing, so they redraw by themselves when
/// another is chosen.
@Observable
final class Theme {
    static let shared = Theme()

    var palette: Palette {
        didSet { UserDefaults.standard.set(palette.rawValue, forKey: "palette") }
    }

    private init() {
        palette = UserDefaults.standard.string(forKey: "palette").flatMap(Palette.init) ?? .standard
    }
}

/// A palette's colours, each following light and dark mode.
struct PaletteColors {
    let paper, card, ink, faded, line, accent, wash, onHero: UIColor
    let hero: [UIColor]

    /// Made once, so that equal colours are the same object: the editor joins
    /// neighbouring text only when its attributes are equal.
    private static let all = Dictionary(uniqueKeysWithValues: Palette.allCases.map { ($0, PaletteColors($0)) })

    static func of(_ palette: Palette) -> PaletteColors { all[palette]! }
    static var current: PaletteColors { of(Theme.shared.palette) }

    private init(_ palette: Palette) {
        let light = palette.colors(dark: false), dark = palette.colors(dark: true)
        func color(_ value: (Palette.Colors) -> UInt32) -> UIColor {
            let light = UIColor(hex: value(light)), dark = UIColor(hex: value(dark))
            return UIColor { $0.userInterfaceStyle == .dark ? dark : light }
        }
        paper = color(\.paper)
        card = color(\.card)
        ink = color(\.ink)
        faded = color(\.faded)
        line = color(\.line)
        accent = color(\.accent)
        wash = color(\.wash)
        onHero = color(\.onHero)
        hero = light.hero.indices.map { index in color { $0.hero[index] } }
    }

    var gradient: LinearGradient {
        LinearGradient(colors: hero.map { Color(uiColor: $0) }, startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

extension UIColor {
    fileprivate convenience init(hex: UInt32) {
        self.init(red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }

    static var paper: UIColor { PaletteColors.current.paper }
    static var card: UIColor { PaletteColors.current.card }
    static var ink: UIColor { PaletteColors.current.ink }
    static var faded: UIColor { PaletteColors.current.faded }
    static var line: UIColor { PaletteColors.current.line }
    static var accent: UIColor { PaletteColors.current.accent }
    static var wash: UIColor { PaletteColors.current.wash }
}

extension Color {
    static var paper: Color { Color(uiColor: .paper) }
    static var card: Color { Color(uiColor: .card) }
    static var ink: Color { Color(uiColor: .ink) }
    static var faded: Color { Color(uiColor: .faded) }
    static var line: Color { Color(uiColor: .line) }
    static var accent: Color { Color(uiColor: .accent) }
    static var wash: Color { Color(uiColor: .wash) }
    static var onHero: Color { Color(uiColor: PaletteColors.current.onHero) }
}

extension ShapeStyle where Self == Color {
    static var paper: Color { Color(uiColor: .paper) }
    static var card: Color { Color(uiColor: .card) }
    static var ink: Color { Color(uiColor: .ink) }
    static var faded: Color { Color(uiColor: .faded) }
    static var line: Color { Color(uiColor: .line) }
    static var accent: Color { Color(uiColor: .accent) }
    static var wash: Color { Color(uiColor: .wash) }
}

extension ShapeStyle where Self == LinearGradient {
    /// For the few things that should catch the eye.
    static var hero: LinearGradient { PaletteColors.current.gradient }
}

extension Palette {
    var title: LocalizedStringKey {
        switch self {
        case .citrus: "橘子汽水"
        case .sky: "晴空"
        case .mint: "薄荷"
        case .grape: "葡萄"
        case .sunny: "向日葵"
        case .paper: "纸墨"
        }
    }
}

extension View {
    func cardStyle(radius: CGFloat = 18) -> some View {
        background(Color.card, in: .rect(cornerRadius: radius))
            .overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(Color.line, lineWidth: 0.5) }
    }
}

/// Shrinks a little while pressed.
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}
