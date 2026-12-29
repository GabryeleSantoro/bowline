import BowlineCore
import Foundation

/// The themes made in Settings, kept in the preferences. Observed: open terminals follow an edit at once.
@MainActor @Observable
final class CustomThemes {
    static let shared = CustomThemes()
    private static let key = "customThemes"

    private(set) var list: [CustomTheme]
    /// `list` as terminal themes, built once per change: every pane looks its theme up while drawing.
    private(set) var themes: [TerminalTheme]

    private init() {
        let defaults = UserDefaults.standard
        let data = defaults.data(forKey: Self.key)
        let saved = data.map(CustomTheme.decode) ?? []
        // Unreadable (a newer version's, say): set aside, or the next save would destroy it.
        if saved == nil { defaults.set(data, forKey: Self.key + ".unreadable") }
        list = saved ?? []
        themes = (saved ?? []).map(TerminalTheme.init)
    }

    func save(_ theme: CustomTheme) {
        var new = list
        if let i = new.firstIndex(where: { $0.id == theme.id }) { new[i] = theme } else { new.append(theme) }
        store(new)
    }

    /// Hosts that picked it fall back to the app's theme; the app's own picks go back to the default.
    func delete(_ theme: CustomTheme) {
        let defaults = UserDefaults.standard
        for pick in ["darkTheme", "lightTheme"] where defaults.string(forKey: pick) == theme.key { defaults.removeObject(forKey: pick) }
        store(list.filter { $0.id != theme.id })
    }

    private func store(_ new: [CustomTheme]) {
        guard let data = try? JSONEncoder().encode(new) else { return }
        UserDefaults.standard.set(data, forKey: Self.key)
        list = new
        themes = new.map(TerminalTheme.init)
    }
}
