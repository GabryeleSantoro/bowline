import BowlineCore
import SwiftUI

/// The Settings window: one icon tab per subject.
struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().frame(width: 580, height: 500).tabItem { Label("General", systemImage: "gearshape") }
            TerminalSettings().frame(width: 580, height: 690).tabItem { Label("Terminal", systemImage: "terminal") }
            ThemeSettings().frame(width: 580, height: 620).tabItem { Label("Themes", systemImage: "paintpalette") }
            AISettingsPane().frame(width: 580, height: 620).tabItem { Label("AI", systemImage: "sparkles") }
        }
    }
}

struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage("autoReconnect") private var autoReconnect = true
    @AppStorage("restoreTabs") private var restoreTabs = true
    @AppStorage("recordLogs") private var recordLogs = false
    @AppStorage(OpenWithMemory.key) private var openWithApps = Data()

    private enum Suggestions { case on, offSession, offDay }

    private var suggestions: Binding<Suggestions> {
        Binding(get: { model.gate.isActive() ? .on : model.gate.sessionOff ? .offSession : .offDay }, set: {
            model.enableAutocomplete()  // clears the other kind of off
            switch $0 {
            case .on: break
            case .offSession: model.disableAutocomplete(for: nil)
            case .offDay: model.disableAutocomplete(for: .seconds(86400))
            }
        })
    }

    var body: some View {
        Form {
            Section("Sessions") {
                Toggle(isOn: $autoReconnect) {
                    SettingLabel("Reconnect dropped sessions", "Retries SSH for about two minutes", icon: "arrow.clockwise")
                }
                Toggle(isOn: $restoreTabs) {
                    SettingLabel("Reopen tabs on launch", icon: "rectangle.stack")
                }
                Toggle(isOn: $recordLogs) {
                    SettingLabel("Record session logs", "Encrypted. Mosh is not recorded", icon: "record.circle")
                }
            }
            Section("Command bar") {
                VStack(alignment: .leading, spacing: 10) {
                    SettingLabel("Suggestions", "From your history, snippets and paths", icon: "text.append")
                    Picker("Suggestions", selection: suggestions) {
                        Text("On").tag(Suggestions.on)
                        Text("Off until quit").tag(Suggestions.offSession)
                        Text("Off for a day").tag(Suggestions.offDay)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
            }
            Section("Remote files open with") {
                let apps = OpenWithMemory.decode(openWithApps)
                if apps.isEmpty {
                    SettingLabel("Default apps", "Right-click a file in SFTP, then Open With…, to always use another", icon: "doc")
                }
                ForEach(apps.keys.sorted(), id: \.self) { ext in
                    let path = apps[ext] ?? ""
                    HStack(spacing: 10) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().frame(width: 24, height: 24).accessibilityHidden(true)
                        Text(FileManager.default.displayName(atPath: path))
                        Text(".\(ext)").font(.callout.monospaced()).foregroundStyle(.secondary)
                        Spacer()
                        Button("Remove") {
                            var left = apps
                            left[ext] = nil
                            openWithApps = OpenWithMemory.encode(left)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

struct TerminalSettings: View {
    @AppStorage("localShell") private var localShell = ""
    @AppStorage("fontSize") private var fontSize = 13.0
    @AppStorage("fontFamily") private var fontFamily = ""
    @AppStorage("cursorStyle") private var cursorStyle = "block"
    @AppStorage("cursorBlink") private var cursorBlink = true
    @AppStorage("optionAsMeta") private var optionAsMeta = false
    @State private var choosingFont = false
    @AppStorage("darkTheme") private var darkTheme = TerminalTheme.defaultDark
    @AppStorage("lightTheme") private var lightTheme = TerminalTheme.defaultLight
    @Environment(\.colorScheme) private var colorScheme

    private var theme: TerminalTheme { .shown(host: nil, app: colorScheme == .dark ? darkTheme : lightTheme) }

    var body: some View {
        VStack(spacing: 0) {
            Color(hex: theme.background)  // the text is an overlay, so a big font is cut instead of widening the window
                .overlay(alignment: .topLeading) {
                    TerminalSample(theme: theme, font: terminalFont(family: fontFamily, size: fontSize), cursor: cursorStyle, blink: cursorBlink)
                        .padding(14)
                }
                .frame(height: 160)
                .clipShape(RoundedRectangle(cornerRadius: ChoiceTile.radius))
                .overlay(RoundedRectangle(cornerRadius: ChoiceTile.radius).strokeBorder(.separator))
                .padding([.horizontal, .top], 20)
                .accessibilityHidden(true)
            Form {
                Section("Text") {
                    LabeledContent("Font") {
                        Button { choosingFont = true } label: {
                            HStack(spacing: 6) {
                                Text(fontFamily.isEmpty ? "SF Mono" : fontFamily)
                                Image(systemName: "chevron.up.chevron.down").font(.caption2).foregroundStyle(.secondary).accessibilityHidden(true)
                            }
                        }
                        .popover(isPresented: $choosingFont, arrowEdge: .bottom) { FontList(family: $fontFamily) }
                    }
                    LabeledContent("Size") {
                        HStack(spacing: 8) {
                            Image(systemName: "textformat.size.smaller").foregroundStyle(.secondary).accessibilityHidden(true)
                            // Rounded here: a `step` would draw a tick for each of the 28 sizes.
                            Slider(value: Binding(get: { fontSize }, set: { fontSize = $0.rounded() }), in: 9...36).labelsHidden().frame(width: 200)
                                .accessibilityLabel("Font size")
                                .accessibilityValue("\(Int(fontSize)) points")
                            Image(systemName: "textformat.size.larger").foregroundStyle(.secondary).accessibilityHidden(true)
                            Text("\(Int(fontSize)) pt").monospacedDigit().frame(width: 44, alignment: .trailing)
                        }
                    }
                }
                Section("Cursor") {
                    HStack(spacing: 10) {
                        cursorTile("Block", "block")
                        cursorTile("Bar", "bar")
                        cursorTile("Underline", "underline")
                    }
                    Toggle("Blink", isOn: $cursorBlink)
                }
                Section("Input") {
                    Toggle("Use Option as Meta key", isOn: $optionAsMeta)
                    TextField("Local shell", text: $localShell,
                              prompt: Text(ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"))
                }
            }
            .formStyle(.grouped)
        }
    }

    private func cursorTile(_ title: String, _ style: String) -> some View {
        ChoiceTile(title: title, selected: cursorStyle == style) {
            CursorShape(style: style, color: .primary, size: CGSize(width: 11, height: 22))
        } action: { cursorStyle = style }
    }
}

/// The installed monospaced fonts, each in its own letters.
struct FontList: View {
    @Binding var family: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollViewReader { scroll in
            List(selection: Binding(get: { family }, set: { if let pick = $0 { family = pick } })) {
                ForEach([""] + monospacedFamilies, id: \.self) { name in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(name.isEmpty ? "SF Mono" : name).font(.caption).opacity(0.75)
                            Text("ssh web-01 {0O 1lI}").font(Font(terminalFont(family: name, size: 14))).lineLimit(1)
                        }
                        Spacer()
                        if name == family { Image(systemName: "checkmark").fontWeight(.semibold) }
                    }
                    .padding(.vertical, 3)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(name.isEmpty ? "SF Mono" : name)
                    .tag(name)
                }
            }
            .onAppear { scroll.scrollTo(family, anchor: .center) }
        }
        .onKeyPress(.return) { dismiss(); return .handled }
        .frame(width: 280, height: 320)
    }
}

// MARK: Shared parts

/// A setting's name with its icon and, only where the name isn't enough, a short note.
struct SettingLabel: View {
    let title: String
    let note: String?
    let icon: String

    init(_ title: String, _ note: String? = nil, icon: String) {
        self.title = title
        self.note = note
        self.icon = icon
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 15)).foregroundStyle(.tint).frame(width: 24).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
            }
        }
    }
}

/// One of a few choices, as a picture with a name.
struct ChoiceTile<Picture: View>: View {
    let title: String
    var note: String?
    let selected: Bool
    @ViewBuilder let picture: Picture
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ChoiceTile<EmptyView>.radius)
        Button(action: action) {
            VStack(spacing: 5) {
                picture.frame(height: 26)
                Text(title).fontWeight(selected ? .semibold : .regular)
                if let note {
                    Text(note).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).lineLimit(2, reservesSpace: true)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
            .background(selected ? AnyShapeStyle(.tint.opacity(0.14)) : AnyShapeStyle(.primary.opacity(hovering ? 0.08 : 0.04)), in: shape)
            .overlay(shape.strokeBorder(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator), lineWidth: selected ? 2 : 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

extension ChoiceTile where Picture == EmptyView {
    static var radius: CGFloat { 8 }
}

struct CursorShape: View {
    let style: String
    let color: Color
    let size: CGSize

    var body: some View {
        color
            .frame(width: style == "bar" ? 2 : size.width, height: style == "underline" ? 2 : size.height)
            .frame(width: size.width, height: size.height, alignment: style == "bar" ? .leading : .bottom)
    }
}

/// A few terminal lines in a theme's own colors.
struct TerminalSample: View {
    let theme: TerminalTheme
    let font: NSFont
    var cursor = "block"
    var blink = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let cell = CGSize(width: ("0" as NSString).size(withAttributes: [.font: font]).width, height: font.ascender - font.descender)
        VStack(alignment: .leading, spacing: 2) {
            Text("\(ink("web-01", 2)):\(ink("~", 4))$ ls")
            Text("\(ink("logs", 4)) \(ink("run", 2)) \(ink("key", 3)) \(ink("core", 1))")
            HStack(spacing: 0) {
                Text("\(ink("web-01", 2)):\(ink("~", 4))$ ")
                if blink, !reduceMotion {
                    TimelineView(.periodic(from: .now, by: 0.6)) { context in
                        shape(cell).opacity(Int(context.date.timeIntervalSinceReferenceDate / 0.6) % 2 == 0 ? 1 : 0)
                    }
                } else {
                    shape(cell)
                }
            }
        }
        .font(Font(font))
        .foregroundStyle(Color(hex: theme.foreground))
        .lineLimit(1)
        .fixedSize()
    }

    private func shape(_ cell: CGSize) -> some View { CursorShape(style: cursor, color: Color(hex: theme.cursor), size: cell) }
    private func ink(_ text: String, _ ansi: Int) -> Text { Text(text).foregroundStyle(Color(hex: theme.ansi[ansi])) }
}
