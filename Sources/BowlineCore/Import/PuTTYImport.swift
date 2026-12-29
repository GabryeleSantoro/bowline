import Foundation

/// PuTTY sessions from a registry export of `HKEY_CURRENT_USER\Software\SimonTatham\PuTTY`.
public enum PuTTYImport {
    public static func parse(_ text: String) -> ImportPreview {
        var hosts: [ImportedHost] = []
        var skipped: [SkippedImport] = []
        for (name, values) in sessions(text) where name != "Default Settings" {
            let kind = values["Protocol"] ?? "ssh"
            guard let transport = ["ssh": Transport.ssh, "telnet": .telnet][kind] else {
                skipped.append(.init(name: name, reason: "“\(kind)” sessions are not supported"))
                continue
            }
            var h = ImportedHost(label: name, address: values["HostName"] ?? "", port: number(values["PortNumber"]), transport: transport)
            if let at = h.address.lastIndex(of: "@") {
                h.username = String(h.address[..<at])
                h.address = String(h.address[h.address.index(after: at)...])
            }
            if let user = values["UserName"], !user.isEmpty { h.username = user }
            if number(values["AgentFwd"]) == 1 { h.forwardAgent = true }
            if let key = values["PublicKeyFile"], !key.isEmpty { h.notes.append(ImportFile.keyNote(key)) }
            ImportFile.setProxy(type: number(values["ProxyMethod"]) ?? 0, host: values["ProxyHost"] ?? "", port: number(values["ProxyPort"]),
                                user: values["ProxyUsername"] ?? "", on: &h)
            for item in pairs(values["PortForwardings"] ?? "") {
                if let rule = forward(item.key, item.value) { h.forwards.append(rule) } else {
                    h.notes.append("Port forward \(item.key) left out: not supported")
                }
            }
            hosts.append(h)
        }
        return ImportPreview(hosts: hosts, skipped: skipped)
    }

    /// Session names (`%20` decoded) with their values; dwords stay as `dword:…`.
    private static func sessions(_ text: String) -> [(String, [String: String])] {
        var result: [(String, [String: String])] = []
        var inSession = false
        for line in text.split(separator: "\n") {
            if line.hasPrefix("[") {
                let parts = line.dropFirst().prefix { $0 != "]" }.components(separatedBy: "\\PuTTY\\Sessions\\")
                inSession = parts.count == 2 && !parts[1].isEmpty
                if inSession { result.append((parts[1].removingPercentEncoding ?? parts[1], [:])) }
            } else if inSession, line.hasPrefix("\""), let split = line.range(of: "\"=") {
                let raw = line[split.upperBound...].trimmingCharacters(in: .whitespaces)
                let value = raw.hasPrefix("\"") ? unescape(raw.dropFirst().dropLast()) : raw
                result[result.count - 1].1[String(line[line.index(after: line.startIndex)..<split.lowerBound])] = value
            }
        }
        return result
    }

    private static func unescape(_ s: Substring) -> String {
        var out = "", escaped = false
        for c in s {
            if !escaped, c == "\\" { escaped = true } else { out.append(c); escaped = false }
        }
        return out
    }

    private static func number(_ value: String?) -> Int? {
        value.flatMap { $0.hasPrefix("dword:") ? Int($0.dropFirst(6), radix: 16) : nil }
    }

    /// `NAME=VALUE,NAME=VALUE`, with `\` before a literal `=`, `,` or `\`.
    private static func pairs(_ s: String) -> [(key: String, value: String)] {
        var result: [(key: String, value: String)] = []
        var key = "", value: String?, escaped = false
        func add(_ c: Character) { if value == nil { key.append(c) } else { value!.append(c) } }
        for c in s + "," {
            if escaped { add(c); escaped = false }
            else if c == "\\" { escaped = true }
            else if c == "=", value == nil { value = "" }
            else if c == "," {
                if !key.isEmpty { result.append((key, value ?? "")) }
                key = ""
                value = nil
            } else { add(c) }
        }
        return result
    }

    /// `L8080` / `4R127.0.0.1:9000` / `D1080`, and `host:port`.
    private static func forward(_ key: String, _ value: String) -> PortForward? {
        let spec = key.drop { $0 == "4" || $0 == "6" }
        guard let letter = spec.first, let kind = ["L": PortForward.Kind.local, "R": .remote, "D": .dynamic][letter] else { return nil }
        let listen = SSHConfigImport.splitHop(String(spec.dropFirst()))
        guard let port = listen.port ?? Int(listen.host) else { return nil }
        let bind = listen.port == nil ? nil : listen.host
        if kind == .dynamic { return PortForward(kind: kind, bindAddress: bind, bindPort: port) }
        let target = SSHConfigImport.splitHop(value)
        guard let targetPort = target.port else { return nil }
        return PortForward(kind: kind, bindAddress: bind, bindPort: port, destinationHost: target.host, destinationPort: targetPort)
    }
}

extension ImportFile {
    static func keyNote(_ path: String) -> String {
        "Key \(path) left out: add it with Keychain → Import Key"
    }

    /// PuTTY and MobaXterm number proxies alike: 0 none, 1 SOCKS4, 2 SOCKS5, 3 HTTP.
    static func setProxy(type: Int, host: String, port: Int?, user: String, on h: inout ImportedHost) {
        guard type != 0 else { return }
        guard let scheme = [1: "socks4", 2: "socks5", 3: "http"][type] else {
            h.notes.append("Proxy left out: this type is not supported")
            return
        }
        h.proxy = "\(scheme)://\(host.contains(":") ? "[\(host)]" : host)" + (port.map { ":\($0)" } ?? "")
        if !user.isEmpty { h.notes.append("Proxy login left out: only proxies without a login are supported") }
    }
}
