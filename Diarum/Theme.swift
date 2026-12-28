import SwiftUI

// The web app's palette: warm paper and dark brown ink.
extension UIColor {
    private static func dynamic(_ light: UInt32, _ dark: UInt32) -> UIColor {
        UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
    }

    static let paper = dynamic(0xFAF8F4, 0x1A140F)
    static let card = dynamic(0xFFFFFF, 0x261E17)
    static let ink = dynamic(0x4A3526, 0xF0ECE5)
    static let faded = dynamic(0x8C7762, 0xB3A694)
    static let line = dynamic(0xEAE2D7, 0x3A2F25)
    static let accent = dynamic(0x9A5B2B, 0xE0A66B)
    static let wash = dynamic(0xF3ECE0, 0x32271D)
}

extension Color {
    static let paper = Color(uiColor: .paper)
    static let card = Color(uiColor: .card)
    static let ink = Color(uiColor: .ink)
    static let faded = Color(uiColor: .faded)
    static let line = Color(uiColor: .line)
    static let accent = Color(uiColor: .accent)
    static let wash = Color(uiColor: .wash)
}

extension ShapeStyle where Self == Color {
    static var paper: Color { .init(uiColor: .paper) }
    static var card: Color { .init(uiColor: .card) }
    static var ink: Color { .init(uiColor: .ink) }
    static var faded: Color { .init(uiColor: .faded) }
    static var line: Color { .init(uiColor: .line) }
    static var accent: Color { .init(uiColor: .accent) }
    static var wash: Color { .init(uiColor: .wash) }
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
