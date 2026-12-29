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
    let p = BarPalette(background: c[0], foreground: c[1], blue: c[2], red: c[3])
    for ground in [p.bar, p.field] {
        for ink in [p.text, p.secondary, p.danger] { #expect(RGB.contrast(ink, ground) >= 4.5) }
        #expect(RGB.contrast(p.accent, ground) >= 3)
        #expect(ground != 0xFFFFFF)
    }
    #expect(RGB.contrast(p.onAccent, p.accent) >= 4.5)
    #expect(p.isDark == (RGB.contrast(0xFFFFFF, c[0]) > RGB.contrast(0, c[0])))
}

@Test func rgbMath() {
    #expect(RGB.mix(0x000000, 0xFF8000, 0.5) == 0x804000)
    #expect(abs(RGB.contrast(0xFFFFFF, 0x000000) - 21) < 0.001)
    #expect(RGB.readable(0x111111, on: [0xFFFFFF], ratio: 4.5) == 0x111111)  // already readable: untouched
}
