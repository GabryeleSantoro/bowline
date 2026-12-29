import BowlineCore
import SwiftUI

/// The app's appearance, and the terminal theme for each one.
struct ThemeSettings: View {
    @AppStorage("darkTheme") private var darkTheme = TerminalTheme.defaultDark
    @AppStorage("lightTheme") private var lightTheme = TerminalTheme.defaultLight
    @AppStorage(AppAppearance.key) private var appearance = AppAppearance.system
    @Environment(\.colorScheme) private var colorScheme
    /// Which appearance the gallery picks for; the current one until the user says otherwise.
    @State private var picked: ColorScheme?
    @State private var addingTheme = false
    @State private var editedTheme: CustomTheme?
    @State private var deletedTheme: CustomTheme?

    private var slot: ColorScheme { picked ?? colorScheme }
    private var darkShown: TerminalTheme { .shown(host: nil, app: darkTheme) }
    private var lightShown: TerminalTheme { .shown(host: nil, app: lightTheme) }
    private var current: TerminalTheme { slot == .dark ? darkShown : lightShown }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 16) {
                Picker("Appearance", selection: $appearance) {
                    Text("Match macOS").tag(AppAppearance.system)
                    Text("Always light").tag(AppAppearance.light)
                    Text("Always dark").tag(AppAppearance.dark)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .onChange(of: appearance) {
                    appearance.apply()
                    picked = nil  // the gallery follows to the appearance now showing
                }
                HStack(spacing: 14) {
                    slotCard("In dark mode", icon: "moon.fill", .dark, darkShown)
                    slotCard("In light mode", icon: "sun.max.fill", .light, lightShown)
                }
            }
            .padding(20)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    // The ones that suit the appearance come first.
                    gallery(slot == .dark ? "Dark themes" : "Light themes", TerminalTheme.bundled.filter { $0.isDark == (slot == .dark) })
                    custom
                    gallery(slot == .dark ? "Light themes" : "Dark themes", TerminalTheme.bundled.filter { $0.isDark != (slot == .dark) })
                    Text("A host or group can have its own theme: set it in its editor.").font(.caption).foregroundStyle(.secondary)
                }
                .padding(20)
            }
        }
        .sheet(isPresented: $addingTheme) { ThemeEditor(new: current) }
        .sheet(item: $editedTheme) { ThemeEditor(editing: $0) }
        .confirmationDialog("Delete “\(deletedTheme?.name ?? "")”?", isPresented: Binding(get: { deletedTheme != nil }, set: { if !$0 { deletedTheme = nil } }),
                            presenting: deletedTheme) { theme in
            Button("Delete", role: .destructive) { CustomThemes.shared.delete(theme) }
        } message: { _ in
            Text("Hosts and groups that use it go back to the theme chosen in Settings.")
        }
    }

    private static let columns = [GridItem(.adaptive(minimum: 120), spacing: 12, alignment: .top)]
    private static let thumbnailFont = NSFont.monospacedSystemFont(ofSize: 9, weight: .regular)

    private func gallery(_ title: String, _ themes: [TerminalTheme]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            LazyVGrid(columns: Self.columns, alignment: .leading, spacing: 14) { ForEach(themes) { card($0) } }
        }
    }

    private var custom: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Your themes").font(.headline)
            LazyVGrid(columns: Self.columns, alignment: .leading, spacing: 14) {
                ForEach(CustomThemes.shared.list) { theme in
                    card(TerminalTheme(theme)).overlay(alignment: .topTrailing) {
                        Menu {
                            Button("Edit…", systemImage: "slider.horizontal.3") { editedTheme = theme }
                            Divider()
                            Button("Delete…", systemImage: "trash", role: .destructive) { deletedTheme = theme }
                        } label: {
                            Image(systemName: "ellipsis").frame(width: 22, height: 18).background(.regularMaterial, in: Capsule())
                        }
                        .barMenu()
                        .padding(6)
                        .accessibilityLabel("Edit or delete \(theme.name)")
                    }
                }
                Button { addingTheme = true } label: {
                    VStack(spacing: 6) {
                        Image(systemName: "plus").font(.title2).foregroundStyle(.tint)
                            .frame(maxWidth: .infinity).frame(height: 78)
                            .background(.primary.opacity(0.04), in: Self.shape)
                            .overlay(Self.shape.strokeBorder(.tertiary, style: StrokeStyle(lineWidth: 1, dash: [4])))
                            .padding(3)  // as a thumbnail has for its ring
                        Text("New Theme…").font(.callout)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private static let shape = RoundedRectangle(cornerRadius: ChoiceTile.radius)

    private func card(_ theme: TerminalTheme) -> some View {
        let selected = theme.id == current.id
        return Button {
            if slot == .dark { darkTheme = theme.id } else { lightTheme = theme.id }
        } label: {
            VStack(spacing: 6) {
                thumbnail(theme, height: 78, selected: selected)
                HStack(spacing: 4) {
                    if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint) }
                    Text(theme.name).lineLimit(1)
                }
                .font(.callout)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(theme.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func slotCard(_ title: String, icon: String, _ scheme: ColorScheme, _ theme: TerminalTheme) -> some View {
        Button { picked = scheme } label: {
            VStack(alignment: .leading, spacing: 8) {
                thumbnail(theme, height: 92, selected: slot == scheme)
                Label {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title).font(.caption).foregroundStyle(.secondary)
                        Text(theme.name).fontWeight(.medium).lineLimit(1)
                    }
                } icon: { Image(systemName: icon).foregroundStyle(slot == scheme ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary)) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title): \(theme.name)")
        .accessibilityHint("Choose its theme below")
        .accessibilityAddTraits(slot == scheme ? .isSelected : [])
    }

    /// The terminal's colors over the command bar's.
    private func thumbnail(_ theme: TerminalTheme, height: CGFloat, selected: Bool) -> some View {
        VStack(spacing: 0) {
            // An overlay, so text wider than the card is cut instead of widening it.
            Color(hex: theme.background)
                .overlay(alignment: .topLeading) { TerminalSample(theme: theme, font: Self.thumbnailFont).padding(7) }
            HStack(spacing: 5) {
                RoundedRectangle(cornerRadius: min(theme.bar.fieldRadius, 5)).fill(Color(hex: theme.bar.field)).frame(height: 10)
                Circle().fill(Color(hex: theme.bar.accent)).frame(width: 10, height: 10)
            }
            .padding(.horizontal, 6)
            .frame(height: 18)
            .background(Color(hex: theme.bar.bar))
        }
        .frame(height: height)
        .clipShape(Self.shape)
        .overlay(Self.shape.strokeBorder(.separator))
        .padding(3)
        .overlay(RoundedRectangle(cornerRadius: ChoiceTile.radius + 3).strokeBorder(.tint, lineWidth: 2).opacity(selected ? 1 : 0))
        .accessibilityHidden(true)
    }
}
