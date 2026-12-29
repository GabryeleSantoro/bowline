import Foundation

/// MobaXterm bookmarks: the `[Bookmarks]` sections of a `.mobaconf`, `.mxtsessions` or `MobaXterm.ini` file.
/// The format is undocumented; field positions come from https://gist.github.com/Ruzgfpegk/ab597838e4abbe8de30d7224afd062ea.
public enum MobaXtermImport {
    public static func parse(_ text: String) -> ImportPreview {
        var hosts: [ImportedHost] = []
        var skipped: [SkippedImport] = []
        var gateways: [UUID: [ImportedHost]] = [:]
        var inBookmarks = false
        var folder: [String] = []
        for line in text.split(separator: "\n") {
            if line.hasPrefix("[") {
                inBookmarks = isBookmarks(line)
                folder = []
                continue
            }
            guard inBookmarks, let equals = line.firstIndex(of: "=") else { continue }
            let name = String(line[..<equals]), value = String(line[line.index(after: equals)...])
            if name == "SubRep" { folder = value.split(separator: "\\").map(String.init); continue }
            if name == "ImgNum" { continue }

            // "<flag>#<icon>#<settings>#<terminal settings>#…", settings separated by %.
            let parts = value.components(separatedBy: "#")
            let fields = parts.count > 2 ? parts[2].components(separatedBy: "%") : []
            func raw(_ i: Int) -> String { i < fields.count ? fields[i] : "" }
            func field(_ i: Int) -> String { decode(raw(i)) }
            func list(_ i: Int) -> [String] { raw(i).components(separatedBy: "__PIPE__").map(decode) }
            guard let transport = ["0": Transport.ssh, "1": .telnet][field(0)] else {
                skipped.append(.init(name: name, reason: field(0).isEmpty ? "Not a session" : "Session type \(field(0)) is not supported"))
                continue
            }
            var h = ImportedHost(label: name, address: field(1), port: Int(field(2)), transport: transport, groupPath: folder)
            if transport == .ssh {
                h.username = user(field(3))
                if !field(14).isEmpty { h.notes.append(ImportFile.keyNote(drive(field(14)))) }
                ImportFile.setProxy(type: Int(field(19)) ?? 0, host: field(20), port: Int(field(21)), user: field(22), on: &h)
                let ports = list(9), users = list(10), keys = list(15)
                gateways[h.id] = list(8).enumerated().filter { !$0.element.isEmpty }.map { i, address in
                    let login = i < users.count ? user(users[i]) : nil
                    let port = i < ports.count ? Int(ports[i]) ?? 22 : 22
                    var hop = ImportedHost(label: (login.map { $0 + "@" } ?? "") + address + (port == 22 ? "" : ":\(port)"),
                                           address: address, port: port, username: login, transport: .ssh)
                    if i < keys.count, !keys[i].isEmpty { hop.notes.append(ImportFile.keyNote(drive(keys[i]))) }
                    return hop
                }
            }
            hosts.append(h)
        }
        // A gateway that is also a session, or shared by several, is one host.
        for i in hosts.indices {
            for hop in gateways[hosts[i].id] ?? [] {
                if let same = hosts.first(where: {
                    $0.id != hosts[i].id && $0.address == hop.address && ($0.port ?? 22) == hop.port
                        && $0.username == hop.username && $0.transport == .ssh
                }) {
                    hosts[i].jumps.append(same.id)
                } else {
                    hosts[i].jumps.append(hop.id)
                    hosts.append(hop)
                }
            }
        }
        return ImportPreview(hosts: hosts, skipped: skipped)
    }

    static func isBookmarks(_ line: Substring) -> Bool { line.hasPrefix("[Bookmarks]") || line.hasPrefix("[Bookmarks_") }

    private static func user(_ s: String) -> String? { s.isEmpty || s == "<default>" ? nil : s }

    private static func drive(_ path: String) -> String { path.replacingOccurrences(of: "_CurrentDrive_", with: "C") }

    private static func decode(_ s: String) -> String {
        [("__PIPE__", "|"), ("__PERCENT__", "%"), ("__PTVIRG__", ";"), ("__DIEZE__", "#"), ("__DBLQUO__", "\"")]
            .reduce(s) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }
}
