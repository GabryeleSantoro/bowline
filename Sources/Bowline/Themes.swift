import AppKit
import BowlineCore
import SwiftTerm

/// A terminal palette. Bundled themes are the upstream palettes of each project (all MIT or similar), except Bowline's
/// own: Bowline, Ormeggio, Laguna, Officina, Malva, Fosforo and Terracotta. The last six also bring their own bar.
struct TerminalTheme: Identifiable, Equatable {
    /// What settings and hosts store: the name, or a custom theme's key.
    let id: String
    let name: String
    let background: UInt32
    let foreground: UInt32
    let cursor: UInt32
    let selection: UInt32
    /// ANSI 0–15.
    let ansi: [UInt32]
    /// The command bar under a terminal with this theme.
    let bar: BarPalette

    init(_ name: String, _ background: UInt32, _ foreground: UInt32, _ cursor: UInt32, _ selection: UInt32, _ ansi: [UInt32],
         bar: BarPalette? = nil) {
        id = name
        self.name = name
        self.background = background
        self.foreground = foreground
        self.cursor = cursor
        self.selection = selection
        self.ansi = ansi
        self.bar = bar ?? BarPalette(background: background, foreground: foreground, accent: ansi[4], red: ansi[1])
    }

    init(_ custom: CustomTheme) {
        id = custom.key
        name = custom.name
        background = custom.background
        foreground = custom.foreground
        cursor = custom.cursor
        selection = custom.selection
        ansi = custom.ansi
        bar = custom.bar
    }

    @MainActor func apply(to view: TerminalView) {
        view.nativeBackgroundColor = NSColor(hex: background)
        view.nativeForegroundColor = NSColor(hex: foreground)
        view.caretColor = NSColor(hex: cursor)
        view.selectedTextBackgroundColor = NSColor(hex: selection)
        view.installColors(ansi.map { SwiftTerm.Color(red8: UInt16($0 >> 16 & 0xFF), green8: UInt16($0 >> 8 & 0xFF), blue8: UInt16($0 & 0xFF)) })
    }

    /// By its background, whatever the app's appearance.
    var isDark: Bool { RGB.contrast(0xFFFFFF, background) > RGB.contrast(0, background) }

    static let defaultDark = "Bowline"
    static let defaultLight = "One Light"

    @MainActor static func named(_ id: String?) -> TerminalTheme? {
        bundled.first { $0.id == id } ?? CustomThemes.shared.themes.first { $0.id == id }
    }

    /// The theme a pane shows: the host's own pick, else `app`, the Settings choice for the current appearance.
    @MainActor static func shown(host: String?, app: String) -> TerminalTheme { named(host) ?? named(app) ?? bundled[0] }

    static let bundled: [TerminalTheme] = [
        .init("Bowline", 0x15171C, 0xD6DAE1, 0xE8B04B, 0x34405A, [
            0x1E2128, 0xD9706B, 0x8FBF7F, 0xE2B866, 0x6FA3D9, 0xB48ED6, 0x67B8B0, 0xC5CAD3,
            0x5A6170, 0xEB8580, 0xA6D394, 0xEFCB84, 0x8DB8E6, 0xC9A6E4, 0x86CEC6, 0xEEF0F4]),
        .init("Ormeggio Dark", 0x15171C, 0xD6DAE1, 0xE8B04B, 0x43464B, [
            0x1E2128, 0xD9706B, 0x8FBF7F, 0xE2B866, 0x6FA3D9, 0xB48ED6, 0x67B8B0, 0xC5CAD3,
            0x5A6170, 0xEB8580, 0xA6D394, 0xEFCB84, 0x8DB8E6, 0xC9A6E4, 0x86CEC6, 0xEEF0F4],
            bar: .init(.soft, bar: 0x20242D, field: 0x2B303B, text: 0xE6E9EF, secondary: 0xA0A8B8,
                       accent: 0xE8B04B, onAccent: 0x2A1C00, danger: 0xFF8A85)),
        .init("Ormeggio Light", 0xDFE3EA, 0x34405A, 0x8A5300, 0xB6BCC7, [
            0xC7CCD6, 0xA42933, 0x2E6E3C, 0x7F5A0B, 0x2555AD, 0x80358A, 0x0F6B76, 0x49546B,
            0x727A8E, 0x86222A, 0x265A31, 0x684A09, 0x1E468E, 0x692B71, 0x0C5861, 0x34405A],
            bar: .init(.soft, bar: 0xCBD2DE, field: 0xE8ECF2, text: 0x2F3B56, secondary: 0x4A5672,
                       accent: 0x8A5300, onAccent: 0xFFF6E5, danger: 0xA81F2B)),
        .init("Laguna Dark", 0x0B2326, 0xC4E4E0, 0x4FD1C5, 0x375153, [
            0x253E40, 0xDD817B, 0x93C888, 0xDEBD75, 0x7EAFE0, 0xBE9EDC, 0x71C3BB, 0xAECDCA,
            0x718D8C, 0xE39893, 0xA6D29D, 0xE4C98E, 0x95BDE6, 0xCAAFE2, 0x8BCEC7, 0xDCEFEC],
            bar: .init(.pill, bar: 0x123236, field: 0x1B4246, text: 0xDCF3F0, secondary: 0x92BDB9,
                       accent: 0x4FD1C5, onAccent: 0x04282A, danger: 0xFF958F)),
        .init("Laguna Light", 0xD3E9E6, 0x14504F, 0x00696B, 0xA5C4C2, [
            0xB8D4D1, 0xA02B32, 0x2A703B, 0x806009, 0x2157AB, 0x7C3689, 0x0C6C75, 0x2B6261,
            0x558483, 0x832329, 0x225C30, 0x694F07, 0x1B478C, 0x662C70, 0x0A5960, 0x14504F],
            bar: .init(.pill, bar: 0xB9DAD6, field: 0xE0F1EE, text: 0x0F4A4A, secondary: 0x2B605E,
                       accent: 0x00696B, onAccent: 0xE9FFFC, danger: 0xA3202F)),
        .init("Officina Dark", 0x101A2B, 0xC5D3EA, 0x7FB0FF, 0x3B4659, [
            0x293446, 0xDD7F7C, 0x93C689, 0xDFBB76, 0x7EADE1, 0xBE9CDE, 0x71C1BC, 0xAFBDD3,
            0x748094, 0xE39694, 0xA6D09E, 0xE5C78F, 0x95BCE6, 0xCAAEE4, 0x8BCCC8, 0xDCE5F2],
            bar: .init(.square, bar: 0x182641, field: 0x213254, text: 0xDDE7F8, secondary: 0x98ABCB,
                       accent: 0x7FB0FF, onAccent: 0x081A38, danger: 0xFF918E)),
        .init("Officina Light", 0xD5DEEB, 0x26436D, 0x1F55B5, 0xABB9CD, [
            0xBCC8D9, 0xA22936, 0x2A6A3B, 0x7D5A0C, 0x2355AF, 0x7E358D, 0x0D6674, 0x3B567C,
            0x627898, 0x85222C, 0x225730, 0x664A0A, 0x1D4690, 0x672B74, 0x0B545F, 0x26436D],
            bar: .init(.square, bar: 0xBECBDE, field: 0xDFE7F2, text: 0x213D66, secondary: 0x405373,
                       accent: 0x1F55B5, onAccent: 0xF0F5FF, danger: 0xA61C2C)),
        .init("Malva Dark", 0x241826, 0xE6D2E3, 0xF29AC4, 0x534553, [
            0x3F3240, 0xE17E7B, 0x97C688, 0xE2BB75, 0x82ADE0, 0xC29BDD, 0x75C1BB, 0xCFBCCC,
            0x8F7E8E, 0xE69593, 0xAAD09D, 0xE7C78E, 0x98BCE6, 0xCDADE3, 0x8ECCC7, 0xF0E4EE],
            bar: .init(.floating, bar: 0x241826, field: 0x38263A, text: 0xF3E4F0, secondary: 0xBD9FB8,
                       accent: 0xF29AC4, onAccent: 0x3A0C26, danger: 0xFF8D85)),
        .init("Malva Light", 0xEADBE6, 0x5A2F55, 0x9C2F6B, 0xC7B2C3, [
            0xD6C3D2, 0xA82733, 0x326C3B, 0x84580A, 0x2A53AC, 0x84338A, 0x136976, 0x6B4466,
            0x91708C, 0x8A202A, 0x295930, 0x6C4808, 0x22448D, 0x6C2A71, 0x105661, 0x5A2F55],
            bar: .init(.floating, bar: 0xEADBE6, field: 0xF5EAF2, text: 0x552A50, secondary: 0x76506F,
                       accent: 0x9C2F6B, onAccent: 0xFFF0F8, danger: 0xA81A24)),
        .init("Fosforo Dark", 0x0C150D, 0xA6E3A0, 0x7EE787, 0x314630, [
            0x223222, 0xCC9A7F, 0x95CF89, 0xCDC77A, 0x86BDCA, 0xB5B0C7, 0x7CCCAE, 0x94CA8E,
            0x61865E, 0xD5AC96, 0xA8D89E, 0xD6D192, 0x9CC9D4, 0xC2BED1, 0x94D5BD, 0xCAEEC6],
            bar: .init(.bare, bar: 0x121F13, field: 0x121F13, text: 0xC0F2BA, secondary: 0x7FB37A,
                       accent: 0x7EE787, onAccent: 0x06230A, danger: 0xFF8F80)),
        .init("Fosforo Light", 0xDBE6CB, 0x31501F, 0x386318, 0xB2C2A2, [
            0xC3D1B3, 0x863529, 0x306B31, 0x6E5C0B, 0x285582, 0x6B3D69, 0x18685E, 0x456234,
            0x688156, 0x6E2B22, 0x275828, 0x5A4B09, 0x21466B, 0x583256, 0x14554D, 0x31501F],
            bar: .init(.bare, bar: 0xCDDBB9, field: 0xCDDBB9, text: 0x2C4A1B, secondary: 0x4B6239,
                       accent: 0x386318, onAccent: 0xF3FFE6, danger: 0xA11D1D)),
        .init("Terracotta Dark", 0x241713, 0xF0D6CB, 0xFFC0A3, 0x55453F, [
            0x41322D, 0xE27F78, 0x98C685, 0xE4BC72, 0x83AEDD, 0xC39CDA, 0x77C2B9, 0xD8BFB5,
            0x948078, 0xE79690, 0xABD09B, 0xE9C88B, 0x99BDE3, 0xCEAEE1, 0x8FCDC6, 0xF6E6E0],
            bar: .init(.solid, bar: 0x7A3420, field: 0x5E2616, text: 0xFFEEE6, secondary: 0xEABFAE,
                       accent: 0xFFC0A3, onAccent: 0x4D1C0C, danger: 0xFFBDB6)),
        .init("Terracotta Light", 0xF0D9CD, 0x6B2F1C, 0x9A4327, 0xD0B0A3, [
            0xDDC1B4, 0xAA272C, 0x346C34, 0x805503, 0x2C53A5, 0x863383, 0x16696F, 0x7B4331,
            0x9B6D5C, 0x8B2024, 0x2B592B, 0x694602, 0x244487, 0x6E2A6B, 0x12565B, 0x6B2F1C],
            bar: .init(.solid, bar: 0x9A4327, field: 0x7F341C, text: 0xFFEEE6, secondary: 0xF8D8CA,
                       accent: 0xFFD9C7, onAccent: 0x6B2812, danger: 0xFFC9C4)),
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

/// Light or dark for the whole app, whatever macOS uses. Everything else, terminal themes included, follows from it.
enum AppAppearance: String, CaseIterable {
    case system, light, dark
    static let key = "appearance"

    @MainActor func apply() {
        NSApp.appearance = switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    @MainActor static func applySaved() { (UserDefaults.standard.string(forKey: key).flatMap(Self.init) ?? .system).apply() }
}

extension NSColor {
    /// 0xRRGGBB in sRGB, clipped to it; `nil` for a colour that has no such form (a pattern).
    var hex: UInt32? {
        guard let c = usingColorSpace(.sRGB) else { return nil }
        return [c.redComponent, c.greenComponent, c.blueComponent].reduce(0) { $0 << 8 | UInt32((min(max($1, 0), 1) * 255).rounded()) }
    }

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
