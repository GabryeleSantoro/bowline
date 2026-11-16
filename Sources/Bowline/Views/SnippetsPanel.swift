import BowlineCore
import SwiftUI

/// ⌘.: saved commands for the focused terminal pane. Double-click runs; the buttons paste or run the selection.
struct SnippetsPanel: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var selection: UUID?
    @State private var newPackageName = ""
    @State private var askPackage = false

    private var shown: [Snippet] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return model.vault.snippets.filter {
            q.isEmpty || $0.label.localizedCaseInsensitiveContains(q) || $0.text.localizedCaseInsensitiveContains(q)
        }
    }

    private var selected: Snippet? { model.vault.snippets.first { $0.id == selection } }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("Search snippets", text: $query).textFieldStyle(.roundedBorder)
                Button { model.snippetDraft = .init(snippet: Snippet(label: "", text: ""), isNew: true) } label: { Image(systemName: "plus") }
                    .help("New snippet")
                Button { newPackageName = ""; askPackage = true } label: { Image(systemName: "folder.badge.plus") }
                    .help("New package")
            }
            .padding(8)
            List(selection: $selection) {
                section(nil, snippets: shown.filter { $0.packageID == nil })
                ForEach(model.vault.snippetPackages) { package in
                    section(package, snippets: shown.filter { $0.packageID == package.id })
                }
            }
            .overlay {
                if model.vault.snippets.isEmpty { ContentUnavailableView("No snippets", systemImage: "text.append") }
            }
            Divider()
            HStack {
                Button("Paste") { if let s = selected { model.send(s, run: false) } }
                Button("Run") { if let s = selected { model.send(s, run: true) } }
                    .keyboardShortcut(.defaultAction)
            }
            .disabled(selected == nil || model.focusedPane == nil)
            .padding(8)
        }
        .inspectorColumnWidth(min: 220, ideal: 280, max: 420)
        .alert("New package", isPresented: $askPackage) {
            TextField("Name", text: $newPackageName)
            Button("Add") {
                let name = newPackageName.trimmingCharacters(in: .whitespaces)
                if !name.isEmpty { model.upsert(SnippetPackage(label: name)) }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    @ViewBuilder
    private func section(_ package: SnippetPackage?, snippets: [Snippet]) -> some View {
        if package != nil || !snippets.isEmpty {
            Section {
                ForEach(snippets) { snippet in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(snippet.displayName).lineLimit(1)
                        Text(snippet.text.split(whereSeparator: \.isNewline).first.map(String.init) ?? "")
                            .font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .tag(snippet.id)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { model.send(snippet, run: true) }
                    .contextMenu {
                        Button("Paste") { model.send(snippet, run: false) }.disabled(model.focusedPane == nil)
                        Button("Run") { model.send(snippet, run: true) }.disabled(model.focusedPane == nil)
                        Divider()
                        Button("Edit…") { model.snippetDraft = .init(snippet: snippet, isNew: false) }
                        Button("Delete", role: .destructive) { model.deleteSnippets([snippet.id]) }
                    }
                }
            } header: {
                if let package {
                    Text(package.label).contextMenu {
                        Button("Delete Package", role: .destructive) { model.deletePackage(package.id) }
                    }
                }
            }
        }
    }
}

struct SnippetEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let draft: SnippetDraft
    @State private var snippet: Snippet

    init(draft: SnippetDraft) {
        self.draft = draft
        _snippet = State(initialValue: draft.snippet)
    }

    var body: some View {
        VStack(spacing: 0) {
            SheetTitle(draft.isNew ? "New snippet" : "Edit snippet", subtitle: draft.isNew ? nil : draft.snippet.displayName)
            Form {
                TextField("Name", text: $snippet.label, prompt: Text("Disk usage"))
                Picker("Package", selection: $snippet.packageID) {
                    Text("None").tag(UUID?.none)
                    ForEach(model.vault.snippetPackages) { Text($0.label).tag(Optional($0.id)) }
                }
                TextEditor(text: $snippet.text)
                    .font(.body.monospaced())
                    .frame(minHeight: 120)
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(draft.isNew ? "Add Snippet" : "Save") {
                    snippet.label = snippet.label.trimmingCharacters(in: .whitespaces)
                    model.upsert(snippet)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!snippet.isSavable)
            }
            .padding()
        }
        .frame(width: 460)
    }
}
