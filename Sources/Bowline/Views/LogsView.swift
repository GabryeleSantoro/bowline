import BowlineCore
import SwiftTerm
import SwiftUI

/// Session logs: a list on the left, a replay on the right (a read-only terminal fed from the log, so colours stay).
struct LogsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("fontSize") private var fontSize = 13.0
    @AppStorage("fontFamily") private var fontFamily = ""
    @State private var selected: LogEntry?
    @State private var log: LoadedLog?
    @State private var position = 0.0
    @State private var committed = 0
    @State private var noteDraft: String?
    @State private var loading = false

    var body: some View {
        VStack(spacing: 0) {
            ScreenHeader(title: "Session Logs", subtitle: model.logEntries.count == 1 ? "1 log" : "\(model.logEntries.count) logs") {}
            Divider()
            HStack(spacing: 0) {
                list.frame(width: 240)
                Divider()
                detail.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear { model.reloadLogs() }
        .onChange(of: model.selection) { if model.selection == .vault { model.reloadLogs() } }
    }

    private var list: some View {
        List(model.logEntries, selection: Binding(get: { selected }, set: { select($0) })) { entry in
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.header.title).lineLimit(1)
                Text("\(entry.header.started.formatted(date: .abbreviated, time: .shortened)) · \(ByteCountFormatter.string(fromByteCount: Int64(entry.size), countStyle: .file))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .tag(entry)
            .contextMenu { Button("Delete Log", role: .destructive) { delete(entry) } }
        }
        .overlay {
            if model.logEntries.isEmpty {
                ContentUnavailableView("No session logs", systemImage: "text.document",
                                       description: Text("Turn on “Record session logs” in Settings, then open a session."))
            }
        }
    }

    @ViewBuilder private var detail: some View {
        if let log {
            VStack(spacing: 0) {
                HStack {
                    Slider(value: $position, in: 0...Double(max(log.totalBytes, 1)),
                           onEditingChanged: { if !$0 { committed = Int(position) } })
                    Button("Bookmark…", systemImage: "bookmark") { noteDraft = "" }
                        .help("Pin a note at this point of the replay")
                }
                .padding(8)
                if log.truncated { Text("This log ends mid-write (the app quit or crashed). Everything before that is shown.").font(.caption).foregroundStyle(.secondary) }
                GeometryReader { geo in
                    let cell = cellSize
                    ScrollView([.horizontal, .vertical]) {
                        LogReplay(log: log, upTo: committed, font: terminalFont(family: fontFamily, size: fontSize))
                            .frame(width: max(CGFloat(log.entry.header.cols) * cell.width + 16, geo.size.width),
                                   height: max(CGFloat(log.entry.header.rows) * cell.height, geo.size.height))
                    }
                }
                if !log.bookmarks.isEmpty {
                    Divider()
                    List(log.bookmarks) { mark in
                        HStack {
                            Button { committed = mark.offset; position = Double(mark.offset) } label: {
                                Label(mark.note.isEmpty ? "Bookmark" : mark.note, systemImage: "bookmark.fill")
                            }.buttonStyle(.plain)
                            Spacer()
                            Button("Remove", systemImage: "xmark") { removeMark(mark) }.buttonStyle(.plain).labelStyle(.iconOnly)
                        }
                    }
                    .frame(height: min(CGFloat(log.bookmarks.count) * 28 + 8, 130))
                }
            }
            .alert("Bookmark", isPresented: Binding(get: { noteDraft != nil }, set: { if !$0 { noteDraft = nil } })) {
                TextField("Comment", text: Binding(get: { noteDraft ?? "" }, set: { noteDraft = $0 }))
                Button("Add") { addMark(noteDraft ?? "") }
                Button("Cancel", role: .cancel) {}
            }
        } else if loading {
            ProgressView()
        } else {
            ContentUnavailableView("Select a log", systemImage: "text.document")
        }
    }

    private var cellSize: CGSize {
        let font = terminalFont(family: fontFamily, size: fontSize)
        return CGSize(width: ("W" as NSString).size(withAttributes: [.font: font]).width,
                      height: ceil(font.ascender - font.descender + font.leading))
    }

    private func select(_ entry: LogEntry?) {
        selected = entry
        log = nil
        guard let entry else { return }
        loading = true
        Task {
            let loaded = await model.loadLog(entry)
            guard selected == entry else { return }
            log = loaded
            position = Double(loaded?.totalBytes ?? 0)
            committed = loaded?.totalBytes ?? 0
            loading = false
        }
    }

    private func delete(_ entry: LogEntry) {
        if selected == entry { select(nil) }
        model.deleteLog(entry)
    }

    private func addMark(_ note: String) {
        guard var l = log else { return }
        l.bookmarks.append(LogBookmark(offset: Int(position), note: note))
        l.bookmarks.sort { $0.offset < $1.offset }
        log = l
        model.saveBookmarks(l.bookmarks, for: l.entry)
    }

    private func removeMark(_ mark: LogBookmark) {
        guard var l = log else { return }
        l.bookmarks.removeAll { $0.id == mark.id }
        log = l
        model.saveBookmarks(l.bookmarks, for: l.entry)
    }
}

/// A read-only terminal that replays `log` up to `upTo` output bytes. Going forward feeds the difference; going back starts over.
private struct LogReplay: NSViewRepresentable {
    let log: LoadedLog
    let upTo: Int
    let font: NSFont
    @AppStorage("darkTheme") private var darkTheme = TerminalTheme.defaultDark

    final class Coordinator {
        var logID: URL?
        var fed = 0, index = 0, intra = 0
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> TerminalView {
        let view = TerminalView(frame: .zero, options: TerminalOptions(scrollback: 100_000))
        view.allowMouseReporting = false
        return view
    }

    func updateNSView(_ view: TerminalView, context: Context) {
        let c = context.coordinator
        if view.font != font { view.font = font }
        (TerminalTheme.named(darkTheme) ?? TerminalTheme.all[0]).apply(to: view)
        if c.logID != log.entry.id || upTo < c.fed {
            view.feed(text: "\u{1B}c") // full reset
            view.resize(cols: log.entry.header.cols, rows: log.entry.header.rows)
            c.logID = log.entry.id
            c.fed = 0; c.index = 0; c.intra = 0
        }
        var remaining = upTo - c.fed
        while remaining > 0, c.index < log.events.count {
            switch log.events[c.index] {
            case let .output(d):
                let take = min(d.count - c.intra, remaining)
                let start = d.startIndex + c.intra
                view.feed(byteArray: [UInt8](d[start..<start + take])[...])
                c.intra += take; c.fed += take; remaining -= take
                if c.intra == d.count { c.index += 1; c.intra = 0 }
            case let .resize(cols, rows):
                view.resize(cols: cols, rows: rows)
                c.index += 1
            }
        }
    }
}
