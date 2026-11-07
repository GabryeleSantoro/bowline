import Foundation

public struct KnownHostTarget: Equatable, Sendable {
    public var address: String
    public var port: Int?
}

/// One key line of a known_hosts file. `id` is its 0-based line index, so edits keep every other line verbatim.
public struct KnownHostEntry: Identifiable, Equatable, Sendable {
    public let id: Int
    /// `@cert-authority` or `@revoked`.
    public let marker: String?
    /// Raw host field: `a.com,10.0.0.1`, `[a.com]:2222`, or hashed `|1|salt|hash`.
    public let hosts: String
    public let keyType: String
    public let key: String

    public var isHashed: Bool { hosts.hasPrefix("|1|") }
    public var fingerprint: String? { KeyTool.fingerprint("\(keyType) \(key)") }

    /// Where "New Host from Entry" points: the first plain host name (not hashed, not a pattern).
    public var target: KnownHostTarget? {
        guard marker == nil else { return nil }
        for h in hosts.split(separator: ",") where !h.hasPrefix("|") && !h.contains(where: { "*?!".contains($0) }) {
            guard h.hasPrefix("["), let close = h.firstIndex(of: "]") else { return KnownHostTarget(address: String(h), port: nil) }
            let rest = h[h.index(after: close)...]
            return KnownHostTarget(address: String(h[h.index(after: h.startIndex)..<close]),
                                   port: rest.hasPrefix(":") ? Int(rest.dropFirst()) : nil)
        }
        return nil
    }
}

public enum KnownHosts {
    public static func parse(_ text: String) -> [KnownHostEntry] {
        lines(text).enumerated().compactMap { entry($1, id: $0) }
    }

    public static func removing(_ ids: Set<Int>, from text: String) -> String {
        lines(text).enumerated().filter { !ids.contains($0.offset) }.map(\.element).joined(separator: "\n")
    }

    /// Appends the entries of `incoming` that `text` lacks; comments and malformed lines are skipped.
    public static func merging(_ incoming: String, into text: String) -> (text: String, added: Int) {
        func identity(_ e: KnownHostEntry) -> [String] { [e.marker ?? "", e.hosts, e.keyType, e.key] }
        var seen = Set(parse(text).map(identity))
        var additions: [String] = []
        for (i, line) in lines(incoming).enumerated() {
            if let e = entry(line, id: i), seen.insert(identity(e)).inserted { additions.append(String(line)) }
        }
        guard !additions.isEmpty else { return (text, 0) }
        let base = text.isEmpty || text.hasSuffix("\n") ? text : text + "\n"
        return (base + additions.joined(separator: "\n") + "\n", additions.count)
    }

    static func lines(_ text: String) -> [Substring] {
        text.split(separator: "\n", omittingEmptySubsequences: false)
    }

    static func entry(_ line: Substring, id: Int) -> KnownHostEntry? {
        var fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard let first = fields.first, !first.hasPrefix("#") else { return nil }
        var marker: String?
        if first.hasPrefix("@") {
            marker = first
            fields.removeFirst()
        }
        guard fields.count >= 3 else { return nil }
        return KnownHostEntry(id: id, marker: marker, hosts: fields[0], keyType: fields[1], key: fields[2])
    }
}
