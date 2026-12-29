import Foundation

/// The command bar's look under one terminal theme: its colours (0xRRGGBB) and the shape of its field.
public struct BarPalette: Equatable, Sendable {
    public enum Shape: String, Codable, CaseIterable, Sendable {
        case soft      // rounded box
        case pill      // fully round
        case square    // sharp corners, accent line under the field
        case floating  // no strip behind the field
        case bare      // no box, monospaced
        case solid     // strip filled with colour
    }

    public var shape: Shape
    public var bar, field, text, secondary, accent, onAccent, danger: UInt32

    public init(_ shape: Shape, bar: UInt32, field: UInt32, text: UInt32, secondary: UInt32,
                accent: UInt32, onAccent: UInt32, danger: UInt32) {
        self.shape = shape
        self.bar = bar
        self.field = field
        self.text = text
        self.secondary = secondary
        self.accent = accent
        self.onAccent = onAccent
        self.danger = danger
    }

    /// For a theme without a bar of its own: tints of its background, an accent and its red, moved only as far as
    /// reading them needs (some palettes, such as Solarized, are too faint for small text).
    public init(_ shape: Shape = .soft, background: UInt32, foreground: UInt32, accent: UInt32, red: UInt32) {
        if shape == .solid {
            let ink: UInt32 = RGB.contrast(0xFFFFFF, accent) >= RGB.contrast(0, accent) ? 0xFFFFFF : 0
            let field = RGB.mix(accent, 0xFFFFFF - ink, 0.18)  // away from the text, so that only gets clearer
            self.init(shape, bar: accent, field: field, text: ink,
                      secondary: RGB.readable(RGB.mix(ink, accent, 0.25), on: [accent, field], ratio: 4.5),
                      accent: ink, onAccent: RGB.readable(accent, on: [ink], ratio: 4.5),
                      danger: RGB.readable(red, on: [accent, field], ratio: 4.5))
            return
        }
        var bar = shape == .floating ? background : RGB.mix(background, foreground, 0.12)
        var field = shape == .bare ? bar : RGB.mix(background, foreground, shape == .floating ? 0.1 : 0.05)
        // Around mid grey the tints can leave no ink that reads on both; one colour always has one (black or white).
        if [0, 0xFFFFFF].allSatisfy({ min(RGB.contrast($0, bar), RGB.contrast($0, field)) < 4.5 }) {
            bar = background
            field = background
        }
        let text = RGB.readable(foreground, on: [bar, field], ratio: 4.5)
        let accent = RGB.readable(accent, on: [bar, field], ratio: 3)
        self.init(shape, bar: bar, field: field, text: text,
                  secondary: RGB.readable(RGB.mix(text, background, 0.3), on: [bar, field], ratio: 4.5),
                  accent: accent,
                  onAccent: RGB.contrast(0xFFFFFF, accent) >= RGB.contrast(0, accent) ? 0xFFFFFF : 0,
                  danger: RGB.readable(red, on: [bar, field], ratio: 4.5))
    }

    /// The strip is dark, whatever the app's appearance: a host can pick a dark theme in light mode.
    public var isDark: Bool { RGB.contrast(0xFFFFFF, bar) > RGB.contrast(0, bar) }
}

/// WCAG contrast and mixing on 0xRRGGBB colours.
public enum RGB {
    private static func channels(_ c: UInt32) -> [Double] { [16, 8, 0].map { Double(c >> $0 & 0xFF) } }

    public static func mix(_ a: UInt32, _ b: UInt32, _ amount: Double) -> UInt32 {
        zip(channels(a), channels(b)).reduce(0) { $0 << 8 | UInt32(($1.0 + ($1.1 - $1.0) * amount).rounded()) }
    }

    public static func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        let x = luminance(a), y = luminance(b)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    private static func luminance(_ c: UInt32) -> Double {
        let linear = channels(c).map { v in
            let s = v / 255
            return s <= 0.04045 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
    }

    /// `color` moved toward black or white in small steps until it reaches `ratio` on every background.
    static func readable(_ color: UInt32, on backgrounds: [UInt32], ratio: Double) -> UInt32 {
        func worst(_ c: UInt32) -> Double { backgrounds.map { contrast(c, $0) }.min() ?? 21 }
        let end: UInt32 = worst(0xFFFFFF) > worst(0) ? 0xFFFFFF : 0
        return stride(from: 0, through: 1, by: 0.05).lazy.map { mix(color, end, $0) }.first { worst($0) >= ratio } ?? end
    }
}
