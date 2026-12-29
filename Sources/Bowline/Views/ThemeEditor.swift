import BowlineCore
import SwiftUI

extension CustomTheme {
    /// A copy to start from. A solid bar's accent is its strip.
    init(copying theme: TerminalTheme, name: String) {
        self.init(name: name, background: theme.background, foreground: theme.foreground, cursor: theme.cursor,
                  selection: theme.selection, accent: theme.bar.shape == .solid ? theme.bar.bar : theme.bar.accent,
                  ansi: theme.ansi, shape: theme.bar.shape)
    }
}

extension BarPalette.Shape {
    var title: String {
        switch self {
        case .soft: "Rounded"
        case .pill: "Pill"
        case .square: "Square, underlined"
        case .floating: "Floating"
        case .bare: "Bare, monospaced"
        case .solid: "Solid color"
        }
    }
}

/// The choices of a theme menu. `picked` is listed even when its theme is gone, or the menu would show nothing.
struct ThemeOptions: View {
    let picked: String?

    var body: some View {
        ForEach(TerminalTheme.bundled) { Text($0.name).tag($0.id).tag(Optional($0.id)) }
        if !CustomThemes.shared.themes.isEmpty {
            Section("Custom") {
                ForEach(CustomThemes.shared.themes) { Text($0.name).tag($0.id).tag(Optional($0.id)) }
            }
        }
        if let picked, TerminalTheme.named(picked) == nil { Text("Deleted theme").tag(picked).tag(Optional(picked)) }
    }
}

/// Makes or edits a custom theme. Nothing changes outside until Save.
struct ThemeEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var theme: CustomTheme
    @State private var base: String
    private let isNew: Bool

    init(new base: TerminalTheme) {
        _theme = State(initialValue: CustomTheme(copying: base, name: ""))
        _base = State(initialValue: base.id)
        isNew = true
    }

    init(editing theme: CustomTheme) {
        _theme = State(initialValue: theme)
        _base = State(initialValue: "")
        isNew = false
    }

    private static let ansiNames = ["Black", "Red", "Green", "Yellow", "Blue", "Magenta", "Cyan", "White"]

    private var name: String { theme.name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var nameTaken: Bool {
        (TerminalTheme.bundled + CustomThemes.shared.themes).contains {
            $0.id != theme.key && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            SheetTitle(isNew ? "New theme" : "Edit theme", subtitle: nil)
            ThemePreview(theme: theme).padding(.horizontal, 20)
            Form {
                Section {
                    TextField("Name", text: $theme.name, prompt: Text("My theme"))
                    if nameTaken { Text("Another theme has this name").font(.caption).foregroundStyle(.red) }
                    if isNew {
                        Picker("Start from", selection: $base) { ThemeOptions(picked: base) }
                            .onChange(of: base) {
                                guard let start = TerminalTheme.named(base) else { return }
                                theme = CustomTheme(copying: start, name: theme.name)
                            }
                    }
                }
                Section("Terminal") {
                    well("Background", $theme.background)
                    well("Text", $theme.foreground)
                    if RGB.contrast(theme.foreground, theme.background) < 4.5 {
                        Label("This text is hard to read on this background", systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    well("Cursor", $theme.cursor)
                    well("Selection", $theme.selection)
                }
                Section {
                    Picker("Style", selection: $theme.shape) {
                        ForEach(BarPalette.Shape.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    well("Accent", $theme.accent)
                } header: {
                    Text("Command bar")
                } footer: {
                    Text("Its other colors come from the terminal's, adjusted to stay readable.").foregroundStyle(.secondary)
                }
                Section("ANSI colors (normal, bright)") {
                    ForEach(0..<8, id: \.self) { i in
                        LabeledContent(Self.ansiNames[i]) {
                            HStack {
                                well(Self.ansiNames[i], $theme.ansi[i]).labelsHidden()
                                well("Bright \(Self.ansiNames[i].lowercased())", $theme.ansi[i + 8]).labelsHidden()
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isNew ? "Add Theme" : "Save") {
                    theme.name = name
                    CustomThemes.shared.save(theme)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.isEmpty || nameTaken)
            }
            .padding()
        }
        .frame(width: 460, height: 640)
        // The system color panel would stay open, tied to a sheet that is gone.
        .onDisappear { if NSColorPanel.sharedColorPanelExists { NSColorPanel.shared.close() } }
    }

    private func well(_ title: String, _ color: Binding<UInt32>) -> some View {
        ColorPicker(title, selection: Binding(get: { Color(hex: color.wrappedValue) },
                                              set: { if let hex = NSColor($0).hex { color.wrappedValue = hex } }),
                    supportsOpacity: false)
    }
}

/// A few terminal lines and the bar, drawn in the theme being edited.
private struct ThemePreview: View {
    let theme: CustomTheme

    var body: some View {
        let bar = theme.bar
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text("\(ink("deploy@web-01", 2)):\(ink("~", 4))$ git status")
                Text("\(ink("modified:", 1)) app.conf  \(ink("warning:", 3)) 2 files")
                HStack(spacing: 0) {
                    Text("selected").background(Color(hex: theme.selection))
                    Text(" ")
                    Color(hex: theme.cursor).frame(width: 7, height: 14)
                }
            }
            .font(.system(size: 12, design: .monospaced))
            .foregroundStyle(Color(hex: theme.foreground))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(Color(hex: theme.background))
            HStack(spacing: 8) {
                BarMenuLabel(palette: bar, title: "AI").padding(.bottom, 4)  // as BarField has
                HStack(spacing: 8) {
                    Image(systemName: "sparkles").foregroundStyle(Color(hex: bar.accent))
                    Text("Why is nginx failing?").fontDesign(bar.shape == .bare ? .monospaced : nil)
                    Spacer(minLength: 0)
                    Image(systemName: "arrow.up").font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Color(hex: bar.onAccent))
                        .frame(width: BarField.controlHeight, height: BarField.controlHeight)
                        .background(Color(hex: bar.accent), in: bar.controlShape)
                }
                .modifier(BarField(palette: bar, focused: true) {})
            }
            .padding(.horizontal, 8)
            .frame(height: 36, alignment: .bottom)
            .background(Color(hex: bar.bar))
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func ink(_ text: String, _ ansi: Int) -> Text { Text(text).foregroundStyle(Color(hex: theme.ansi[ansi])) }
}
