import Foundation
import Testing
@testable import BowlineCore

/// Background, foreground, blue, red of bundled themes, the faint ones included.
@Test(arguments: [
    [0xFAFAFA, 0x383A42, 0x4078F2, 0xE45649],  // One Light
    [0xFDF6E3, 0x657B83, 0x268BD2, 0xDC322F],  // Solarized Light
    [0x002B36, 0x839496, 0x268BD2, 0xDC322F],  // Solarized Dark
    [0x2E3440, 0xD8DEE9, 0x81A1C1, 0xBF616A],  // Nord
    [0xFBF1C7, 0x3C3836, 0x458588, 0xCC241D],  // Gruvbox Light
] as [[UInt32]])
func derivedBarIsReadable(_ c: [UInt32]) {
    for shape in BarPalette.Shape.allCases { checkReadable(BarPalette(shape, background: c[0], foreground: c[1], accent: c[2], red: c[3]), c) }
}

/// Any colours can be picked in the theme editor, clashing ones too.
@Test func barFromHostileColorsIsReadable() {
    let picks: [UInt32] = [0x000000, 0xFFFFFF, 0x777777, 0xFF0000, 0x00FF00, 0x0000FF]
    for shape in BarPalette.Shape.allCases {
        for b in picks { for f in picks { for a in picks {
            checkReadable(BarPalette(shape, background: b, foreground: f, accent: a, red: 0xFF0000), [b, f, a, 0xFF0000])
        } } }
    }
}

private func checkReadable(_ p: BarPalette, _ c: [UInt32]) {
    for ground in [p.bar, p.field] {
        for ink in [p.text, p.secondary, p.danger] { #expect(RGB.contrast(ink, ground) >= 4.5) }
        #expect(RGB.contrast(p.accent, ground) >= 3)
    }
    #expect(RGB.contrast(p.onAccent, p.accent) >= 4.5)
}

@Test func rgbMath() {
    #expect(RGB.mix(0x000000, 0xFF8000, 0.5) == 0x804000)
    #expect(abs(RGB.contrast(0xFFFFFF, 0x000000) - 21) < 0.001)
    #expect(RGB.readable(0x111111, on: [0xFFFFFF], ratio: 4.5) == 0x111111)  // already readable: untouched
}

@Test func customThemesRoundTripAndRejectBadData() throws {
    var theme = CustomTheme(name: "Mine", background: 0x101010, foreground: 0xEEEEEE, cursor: 1, selection: 2,
                            accent: 0x3366FF, ansi: Array(0..<16), shape: .pill)
    #expect(CustomTheme.decode(try JSONEncoder().encode([theme])) == [theme])
    let key = theme.key
    theme.name = "Renamed"
    #expect(theme.key == key)  // hosts store the key
    theme.ansi = [1, 2]  // would crash the terminal
    #expect(CustomTheme.decode(try JSONEncoder().encode([theme])) == nil)
    #expect(CustomTheme.decode(Data("{}".utf8)) == nil)
}
