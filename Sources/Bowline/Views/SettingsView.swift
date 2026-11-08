import SwiftUI

struct SettingsView: View {
    @AppStorage("localShell") private var localShell = ""
    @AppStorage("fontSize") private var fontSize = 13.0
    @AppStorage("fontFamily") private var fontFamily = ""
    @AppStorage("darkTheme") private var darkTheme = TerminalTheme.defaultDark
    @AppStorage("lightTheme") private var lightTheme = TerminalTheme.defaultLight
    @AppStorage("cursorStyle") private var cursorStyle = "block"
    @AppStorage("cursorBlink") private var cursorBlink = true
    @AppStorage("optionAsMeta") private var optionAsMeta = false
    @AppStorage("autoReconnect") private var autoReconnect = true

    var body: some View {
        Form {
            Section {
                Toggle("Reconnect automatically when a connection drops", isOn: $autoReconnect)
            } header: {
                Text("Connection")
            } footer: {
                Text("Retries SSH sessions for about two minutes. Mosh sessions survive drops on their own.").foregroundStyle(.secondary)
            }
            Section("Terminal") {
                TextField("Local shell", text: $localShell,
                          prompt: Text(ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"))
                Picker("Font", selection: $fontFamily) {
                    Text("SF Mono").tag("")
                    ForEach(monospacedFamilies, id: \.self) { Text($0).tag($0) }
                }
                Stepper("Font size: \(Int(fontSize)) pt", value: $fontSize, in: 9...36)
                Picker("Cursor", selection: $cursorStyle) {
                    Text("Block").tag("block")
                    Text("Bar").tag("bar")
                    Text("Underline").tag("underline")
                }
                Toggle("Blinking cursor", isOn: $cursorBlink)
                Toggle("Use Option as Meta key", isOn: $optionAsMeta)
            }
            Section {
                themePicker("Dark appearance", $darkTheme)
                themePicker("Light appearance", $lightTheme)
            } header: {
                Text("Theme")
            } footer: {
                Text("Hosts and groups can pick their own theme in their editor.").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .padding()
    }

    private func themePicker(_ title: String, _ selection: Binding<String>) -> some View {
        Picker(title, selection: selection) {
            ForEach(TerminalTheme.all) { Text($0.name).tag($0.name) }
        }
    }
}
