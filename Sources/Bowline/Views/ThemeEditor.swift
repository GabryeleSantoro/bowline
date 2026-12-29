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

/// The choices of a theme menu, each with its colors. `picked` is listed even when its theme is gone, or the menu would show nothing.
struct ThemeOptions: View {
    let picked: String?

    var body: some View {
        Section("Dark") { options(TerminalTheme.bundled.filter(\.isDark)) }
        Section("Light") { options(TerminalTheme.bundled.filter { !$0.isDark }) }
        if !CustomThemes.shared.themes.isEmpty { Section("Your themes") { options(CustomThemes.shared.themes) } }
        if let picked, TerminalTheme.named(picked) == nil { Text("Deleted theme").tag(picked).tag(Optional(picked)) }
    }

    private func options(_ themes: [TerminalTheme]) -> some View {
        ForEach(themes) { theme in
            Label { Text(theme.name) } icon: { Image(nsImage: theme.swatch) }
                .labelStyle(.titleAndIcon)
                .tag(theme.id).tag(Optional(theme.id))
        }
    }
}

extension TerminalTheme {
    /// Background, red, green and blue as a menu icon. An image, since a menu item can't draw views.
    var swatch: NSImage {
        let colors = [background, ansi[1], ansi[2], ansi[4]]
        return NSImage(size: NSSize(width: 30, height: 14), flipped: false) { rect in
            let box = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4)
            NSColor(hex: colors[0]).setFill()
            box.fill()
            NSColor.gray.withAlphaComponent(0.6).setStroke()
            box.stroke()
            for i in 1...3 {
                NSColor(hex: colors[i]).setFill()
                NSBezierPath(ovalIn: NSRect(x: CGFloat(i) * 8 - 4, y: 4, width: 6, height: 6)).fill()
            }
            return true
        }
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
            ThemePreview(theme: theme).padding(.horizontal, 20).padding(.vertical, 12)
            Form {
                Section {
                    TextField("Name", text: $theme.name, prompt: Text("My theme"))
                    if nameTaken { Label("Another theme has this name", systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.red) }
                    if isNew {
                        Picker("Start from", selection: $base) { ThemeOptions(picked: base) }
                            .onChange(of: base) {
                                guard let start = TerminalTheme.named(base) else { return }
                                theme = CustomTheme(copying: start, name: theme.name)
                            }
                    }
                }
                Section("Terminal") {
                    HStack(alignment: .top) {
                        swatch("Background", $theme.background)
                        swatch("Text", $theme.foreground)
                        swatch("Cursor", $theme.cursor)
                        swatch("Selection", $theme.selection)
                    }
                    if RGB.contrast(theme.foreground, theme.background) < 4.5 {
                        Label("This text is hard to read on this background", systemImage: "exclamationmark.triangle.fill")
                            .font(.callout).foregroundStyle(.orange)
                    }
                }
                Section("Palette") {
                    Grid(horizontalSpacing: 4, verticalSpacing: 8) {
                        GridRow {
                            Text("")
                            ForEach(Self.ansiNames, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity) }
                        }
                        ansiRow("Normal", 0)
                        ansiRow("Bright", 8)
                    }
                }
                Section("Command bar") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
                        ForEach(BarPalette.Shape.allCases, id: \.self) { shape in
                            ChoiceTile(title: shape.title, selected: theme.shape == shape) { barSample(shape) } action: { theme.shape = shape }
                        }
                    }
                    well("Accent", $theme.accent)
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
        .frame(width: 600, height: 700)
        // The system color panel would stay open, tied to a sheet that is gone.
        .onDisappear { if NSColorPanel.sharedColorPanelExists { NSColorPanel.shared.close() } }
    }

    /// A color over its name, for a row of them.
    private func swatch(_ title: String, _ color: Binding<UInt32>) -> some View {
        VStack(spacing: 5) {
            well(title, color).labelsHidden()
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private func ansiRow(_ title: String, _ offset: Int) -> some View {
        GridRow {
            Text(title).font(.caption).foregroundStyle(.secondary).gridColumnAlignment(.leading)
            ForEach(0..<8, id: \.self) { i in
                well("\(title) \(Self.ansiNames[i].lowercased())", $theme.ansi[i + offset]).labelsHidden()
            }
        }
    }

    /// The bar this theme would have in another shape.
    private func barSample(_ shape: BarPalette.Shape) -> some View {
        var other = theme
        other.shape = shape
        let bar = other.bar
        let field = RoundedRectangle(cornerRadius: min(bar.fieldRadius, 8), style: .circular)
        return HStack(spacing: 5) {
            field.fill(Color(hex: bar.field))
                .overlay { if shape != .bare, shape != .square { field.strokeBorder(Color(hex: bar.text).opacity(0.3)) } }
                .overlay(alignment: .bottom) { if shape == .square { Color(hex: bar.accent).frame(height: 1.5) } }
                .overlay(alignment: .leading) {
                    Text("ls").font(.system(size: 9, design: .monospaced)).foregroundStyle(Color(hex: bar.text)).padding(.leading, 6)
                }
                .frame(height: 16)
            RoundedRectangle(cornerRadius: shape == .square || shape == .bare ? 2 : 6).fill(Color(hex: bar.accent)).frame(width: 12, height: 12)
        }
        .padding(.horizontal, 6)
        .frame(width: 120, height: 26)
        .background(Color(hex: bar.bar), in: RoundedRectangle(cornerRadius: 5))
        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.separator))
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
