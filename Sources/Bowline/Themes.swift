import AppKit
import SwiftTerm

/// A terminal palette. Bundled themes are the upstream palettes of each project (all MIT or similar).
struct TerminalTheme: Identifiable {
    let name: String
    let background: UInt32
    let foreground: UInt32
    let cursor: UInt32
    let selection: UInt32
    /// ANSI 0–15.
    let ansi: [UInt32]

    var id: String { name }

    init(_ name: String, _ background: UInt32, _ foreground: UInt32, _ cursor: UInt32, _ selection: UInt32, _ ansi: [UInt32]) {
        self.name = name
        self.background = background
        self.foreground = foreground
        self.cursor = cursor
        self.selection = selection
        self.ansi = ansi
    }

    @MainActor func apply(to view: TerminalView) {
        view.nativeBackgroundColor = NSColor(hex: background)
        view.nativeForegroundColor = NSColor(hex: foreground)
        view.caretColor = NSColor(hex: cursor)
        view.selectedTextBackgroundColor = NSColor(hex: selection)
        view.installColors(ansi.map { SwiftTerm.Color(red8: UInt16($0 >> 16 & 0xFF), green8: UInt16($0 >> 8 & 0xFF), blue8: UInt16($0 & 0xFF)) })
    }

    static let defaultDark = "Bowline"
    static let defaultLight = "One Light"

    static func named(_ name: String?) -> TerminalTheme? { all.first { $0.name == name } }

    /// The theme a pane shows: the host's own pick, else the Settings choice for the current appearance.
    static func current(host: String?, dark: Bool) -> TerminalTheme {
        let defaults = UserDefaults.standard
        let app = dark ? defaults.string(forKey: "darkTheme") ?? defaultDark : defaults.string(forKey: "lightTheme") ?? defaultLight
        return named(host) ?? named(app) ?? all[0]
    }

    static let all: [TerminalTheme] = [
        .init("Bowline", 0x15171C, 0xD6DAE1, 0xE8B04B, 0x34405A, [
            0x1E2128, 0xD9706B, 0x8FBF7F, 0xE2B866, 0x6FA3D9, 0xB48ED6, 0x67B8B0, 0xC5CAD3,
            0x5A6170, 0xEB8580, 0xA6D394, 0xEFCB84, 0x8DB8E6, 0xC9A6E4, 0x86CEC6, 0xEEF0F4]),
        .init("Catppuccin Latte", 0xEFF1F5, 0x4C4F69, 0xDC8A78, 0xACB0BE, [
            0x5C5F77, 0xD20F39, 0x40A02B, 0xDF8E1D, 0x1E66F5, 0xEA76CB, 0x179299, 0xACB0BE,
            0x6C6F85, 0xD20F39, 0x40A02B, 0xDF8E1D, 0x1E66F5, 0xEA76CB, 0x179299, 0xBCC0CC]),
        .init("Catppuccin Mocha", 0x1E1E2E, 0xCDD6F4, 0xF5E0DC, 0x585B70, [
            0x45475A, 0xF38BA8, 0xA6E3A1, 0xF9E2AF, 0x89B4FA, 0xF5C2E7, 0x94E2D5, 0xBAC2DE,
            0x585B70, 0xF38BA8, 0xA6E3A1, 0xF9E2AF, 0x89B4FA, 0xF5C2E7, 0x94E2D5, 0xA6ADC8]),
        .init("Dracula", 0x282A36, 0xF8F8F2, 0xF8F8F2, 0x44475A, [
            0x21222C, 0xFF5555, 0x50FA7B, 0xF1FA8C, 0xBD93F9, 0xFF79C6, 0x8BE9FD, 0xF8F8F2,
            0x6272A4, 0xFF6E6E, 0x69FF94, 0xFFFFA5, 0xD6ACFF, 0xFF92DF, 0xA4FFFF, 0xFFFFFF]),
        .init("Gruvbox Dark", 0x282828, 0xEBDBB2, 0xEBDBB2, 0x504945, [
            0x282828, 0xCC241D, 0x98971A, 0xD79921, 0x458588, 0xB16286, 0x689D6A, 0xA89984,
            0x928374, 0xFB4934, 0xB8BB26, 0xFABD2F, 0x83A598, 0xD3869B, 0x8EC07C, 0xEBDBB2]),
        .init("Gruvbox Light", 0xFBF1C7, 0x3C3836, 0x3C3836, 0xD5C4A1, [
            0xFBF1C7, 0xCC241D, 0x98971A, 0xD79921, 0x458588, 0xB16286, 0x689D6A, 0x7C6F64,
            0x928374, 0x9D0006, 0x79740E, 0xB57614, 0x076678, 0x8F3F71, 0x427B58, 0x3C3836]),
        .init("Monokai", 0x272822, 0xF8F8F2, 0xF8F8F0, 0x49483E, [
            0x272822, 0xF92672, 0xA6E22E, 0xF4BF75, 0x66D9EF, 0xAE81FF, 0xA1EFE4, 0xF8F8F2,
            0x75715E, 0xF92672, 0xA6E22E, 0xF4BF75, 0x66D9EF, 0xAE81FF, 0xA1EFE4, 0xF9F8F5]),
        .init("Nord", 0x2E3440, 0xD8DEE9, 0xD8DEE9, 0x434C5E, [
            0x3B4252, 0xBF616A, 0xA3BE8C, 0xEBCB8B, 0x81A1C1, 0xB48EAD, 0x88C0D0, 0xE5E9F0,
            0x4C566A, 0xBF616A, 0xA3BE8C, 0xEBCB8B, 0x81A1C1, 0xB48EAD, 0x8FBCBB, 0xECEFF4]),
        .init("One Dark", 0x282C34, 0xABB2BF, 0x528BFF, 0x3E4451, [
            0x282C34, 0xE06C75, 0x98C379, 0xE5C07B, 0x61AFEF, 0xC678DD, 0x56B6C2, 0xABB2BF,
            0x5C6370, 0xE06C75, 0x98C379, 0xE5C07B, 0x61AFEF, 0xC678DD, 0x56B6C2, 0xFFFFFF]),
        .init("One Light", 0xFAFAFA, 0x383A42, 0x526FFF, 0xE5E5E6, [
            0x383A42, 0xE45649, 0x50A14F, 0xC18401, 0x4078F2, 0xA626A4, 0x0184BC, 0xA0A1A7,
            0x4F525D, 0xE45649, 0x50A14F, 0xC18401, 0x4078F2, 0xA626A4, 0x0184BC, 0xFFFFFF]),
        .init("Rosé Pine", 0x191724, 0xE0DEF4, 0x524F67, 0x403D52, [
            0x26233A, 0xEB6F92, 0x31748F, 0xF6C177, 0x9CCFD8, 0xC4A7E7, 0xEBBCBA, 0xE0DEF4,
            0x6E6A86, 0xEB6F92, 0x31748F, 0xF6C177, 0x9CCFD8, 0xC4A7E7, 0xEBBCBA, 0xE0DEF4]),
        .init("Rosé Pine Dawn", 0xFAF4ED, 0x575279, 0x9893A5, 0xDFDAD9, [
            0xF2E9E1, 0xB4637A, 0x286983, 0xEA9D34, 0x56949F, 0x907AA9, 0xD7827E, 0x575279,
            0x9893A5, 0xB4637A, 0x286983, 0xEA9D34, 0x56949F, 0x907AA9, 0xD7827E, 0x575279]),
        .init("Solarized Dark", 0x002B36, 0x839496, 0x93A1A1, 0x073642, [
            0x073642, 0xDC322F, 0x859900, 0xB58900, 0x268BD2, 0xD33682, 0x2AA198, 0xEEE8D5,
            0x002B36, 0xCB4B16, 0x586E75, 0x657B83, 0x839496, 0x6C71C4, 0x93A1A1, 0xFDF6E3]),
        .init("Solarized Light", 0xFDF6E3, 0x657B83, 0x586E75, 0xEEE8D5, [
            0x073642, 0xDC322F, 0x859900, 0xB58900, 0x268BD2, 0xD33682, 0x2AA198, 0xEEE8D5,
            0x002B36, 0xCB4B16, 0x586E75, 0x657B83, 0x839496, 0x6C71C4, 0x93A1A1, 0xFDF6E3]),
        .init("Tokyo Night", 0x1A1B26, 0xC0CAF5, 0xC0CAF5, 0x283457, [
            0x15161E, 0xF7768E, 0x9ECE6A, 0xE0AF68, 0x7AA2F7, 0xBB9AF7, 0x7DCFFF, 0xA9B1D6,
            0x414868, 0xF7768E, 0x9ECE6A, 0xE0AF68, 0x7AA2F7, 0xBB9AF7, 0x7DCFFF, 0xC0CAF5]),
    ]
}

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

/// Terminal font from Settings: an installed family, or SF Mono when unset or missing.
@MainActor func terminalFont(family: String, size: Double) -> NSFont {
    NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: size)
        ?? .monospacedSystemFont(ofSize: size, weight: .regular)
}

/// Installed fixed-pitch families for the font picker.
@MainActor let monospacedFamilies: [String] = NSFontManager.shared.availableFontFamilies.filter {
    NSFontManager.shared.font(withFamily: $0, traits: [], weight: 5, size: 12)?.isFixedPitch == true
}
