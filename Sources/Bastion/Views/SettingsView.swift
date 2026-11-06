import SwiftUI

struct SettingsView: View {
    @AppStorage("localShell") private var localShell = ""
    @AppStorage("fontSize") private var fontSize = 13.0

    var body: some View {
        Form {
            Section("Terminal") {
                TextField("Local shell", text: $localShell,
                          prompt: Text(ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"))
                Stepper("Font size: \(Int(fontSize)) pt", value: $fontSize, in: 9...24)
            }
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .padding()
    }
}
