import DiarumCore
import XCTest

final class PaletteTests: XCTestCase {
    private func luminance(_ hex: UInt32) -> Double {
        func linear(_ shift: UInt32) -> Double {
            let value = Double(hex >> shift & 0xFF) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(16) + 0.7152 * linear(8) + 0.0722 * linear(0)
    }

    private func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        let (a, b) = (luminance(a), luminance(b))
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// Text must stay readable: 4.5 to 1, as WCAG AA asks for small text.
    func testTextIsReadableInEveryPalette() {
        for palette in Palette.allCases {
            for dark in [false, true] {
                let colors = palette.colors(dark: dark)
                var pairs: [(String, UInt32, UInt32)] = []
                for (name, back) in [("paper", colors.paper), ("card", colors.card)] {
                    pairs += [("ink on \(name)", colors.ink, back), ("faded on \(name)", colors.faded, back), ("accent on \(name)", colors.accent, back)]
                }
                pairs.append(("ink on wash", colors.ink, colors.wash))
                for color in colors.hero { pairs.append(("text on the gradient", colors.onHero, color)) }
                for (name, front, back) in pairs {
                    let ratio = contrast(front, back)
                    XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(palette) \(dark ? "dark" : "light"): \(name) \(String(back, radix: 16))")
                }
                // Marks and the number of today, which is large.
                XCTAssertGreaterThanOrEqual(contrast(colors.accent, colors.wash), 3, "\(palette) \(dark ? "dark" : "light"): accent on wash")
            }
        }
    }
}
