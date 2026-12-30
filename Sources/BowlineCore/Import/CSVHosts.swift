import Foundation

/// Hosts as a spreadsheet, in the column layout of Termius's template.
public enum CSVHosts {
    public static let header = ["Groups", "Label", "Tags", "Hostname/IP", "Protocol", "Port", "Username", "Password"]
    /// The header row alone, to fill in.
    public static var template: String { line(header) }

    private static let names: [[String]] = [["groups", "group"], ["label", "name"], ["tags"],
                                            ["hostname/ip", "hostname", "host", "address", "ip"],
                                            ["protocol"], ["port"], ["username"], ["password"]]

    /// Columns are matched by name, in any order; only the address is required. Blank cells inherit from the group.
    public static func parse(_ text: String) throws -> ImportPreview {
        let rows = try rows(text)
        let titles = (rows.first ?? []).map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        let columns = names.map { options in titles.firstIndex { options.contains($0) } }
        guard columns[3] != nil else {
            throw ToolError(message: "The first row must name the columns, with one called “Hostname/IP”.")
        }
        var hosts: [ImportedHost] = []
        var skipped: [SkippedImport] = []
        for (i, row) in rows.enumerated().dropFirst() {
            func raw(_ column: Int) -> String? {
                guard let c = columns[column], c < row.count, !row[c].isEmpty else { return nil }
                return row[c]
            }
            func cell(_ column: Int) -> String? {
                raw(column).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
            }
            guard (0..<names.count).contains(where: { cell($0) != nil }) else { continue }
            let name = cell(1) ?? cell(3) ?? "Row \(i + 1)"
            if let port = cell(5), Int(port) == nil {
                skipped.append(.init(name: name, reason: "Row \(i + 1): “\(port)” is not a port"))
                continue
            }
            if let kind = cell(4), Transport(rawValue: kind.lowercased()) == nil {
                skipped.append(.init(name: name, reason: "Row \(i + 1): “\(kind)” is not supported"))
                continue
            }
            let tags = (cell(2) ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            hosts.append(ImportedHost(label: cell(1) ?? "", address: cell(3) ?? "", port: cell(5).flatMap(Int.init),
                                      username: cell(6), password: raw(7),
                                      transport: cell(4).flatMap { Transport(rawValue: $0.lowercased()) },
                                      groupPath: cell(0).map(splitPath) ?? [], tags: tags))
        }
        return ImportPreview(hosts: hosts, skipped: skipped)
    }

    /// Every host with its resolved settings. The Password column stays empty: a CSV is a plaintext file.
    public static func render(_ vault: VaultData) -> String {
        line(header) + vault.hosts.map { host in
            let r = vault.resolve(host, withJumps: false)
            let path = vault.ancestors(of: host.groupID).reversed().map { escape($0.label) }.joined(separator: "/")
            return line([path, host.label, host.tags.joined(separator: ","), host.address, r.transport.rawValue,
                         String(r.port), r.username ?? "", ""])
        }.joined()
    }

    /// RFC 4180 records. The separator is the one the first line uses most: Excel writes `;` in many locales.
    /// Works on unicode scalars, because Swift reads "\r\n" as a single character.
    static func rows(_ text: String) throws -> [[String]] {
        var scalars = Array(text.unicodeScalars)
        if scalars.first == "\u{FEFF}" { scalars.removeFirst() }
        var counts: [Unicode.Scalar: Int] = [:]
        for s in scalars.prefix(while: { $0 != "\n" && $0 != "\r" }) { counts[s, default: 0] += 1 }
        let separator = ([",", ";", "\t"] as [Unicode.Scalar]).max { counts[$0, default: 0] < counts[$1, default: 0] }!

        var rows: [[String]] = []
        var row: [String] = []
        var field = String.UnicodeScalarView()
        var quoted = false
        func endField() { row.append(String(field)); field = .init() }
        func endRow() {
            endField()
            if row != [""] { rows.append(row) } // an empty line is not a record
            row = []
        }
        var i = 0
        while i < scalars.count {
            let s = scalars[i]
            if quoted {
                if s != "\"" { field.append(s) }
                else if i + 1 < scalars.count, scalars[i + 1] == "\"" { field.append(s); i += 1 }
                else { quoted = false }
            } else if s == "\"", field.isEmpty { quoted = true } // elsewhere it is just a character
            else if s == separator { endField() }
            else if s == "\n" { endRow() }
            else if s == "\r" { if i + 1 >= scalars.count || scalars[i + 1] != "\n" { endRow() } }
            else { field.append(s) }
            i += 1
        }
        guard !quoted else { throw ToolError(message: "A quoted cell is never closed: look for a stray \" at the start of a cell.") }
        if !row.isEmpty || !field.isEmpty { endRow() }
        return rows
    }

    private static func line(_ fields: [String]) -> String {
        fields.map { f in
            f.unicodeScalars.contains { ",;\t\"\r\n".unicodeScalars.contains($0) }
                ? "\"" + f.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : f
        }.joined(separator: ",") + "\r\n"
    }

    /// Groups nest with `/`; one inside a name is written `\/`.
    private static func escape(_ label: String) -> String {
        label.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "/", with: "\\/")
    }

    private static func splitPath(_ path: String) -> [String] {
        var parts = [""]
        var escaped = false
        for c in path {
            if escaped { parts[parts.count - 1] += "/\\".contains(c) ? String(c) : "\\" + String(c); escaped = false }
            else if c == "\\" { escaped = true }
            else if c == "/" { parts.append("") }
            else { parts[parts.count - 1].append(c) }
        }
        return parts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}
