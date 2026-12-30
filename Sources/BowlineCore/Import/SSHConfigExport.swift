import Foundation

/// The vault's SSH hosts as a config file any OpenSSH can use. Unlike `SSHConfig.render`, nothing points at Bowline's
/// own sockets and files. Passwords and private keys stay in the vault; a comment names the key.
public enum SSHConfigExport {
    public static func render(_ vault: VaultData) -> (text: String, skipped: [SkippedImport]) {
        var skipped: [SkippedImport] = []
        var alias: [UUID: String] = [:]
        var taken: Set<String> = ["none"] // `ProxyJump none` means no jump host
        var usable: [(host: Host, connection: ResolvedConnection, address: String)] = []
        for host in vault.hosts {
            let c = vault.resolve(host)
            let name = host.label.isEmpty ? host.address : host.label
            func skip(_ reason: String) { skipped.append(.init(name: name, reason: reason)) }
            if c.transport == .telnet { skip("Telnet hosts can't go in an SSH config"); continue }
            guard let address = try? SSHConfig.validAddress(c.address) else { skip("Invalid address"); continue }
            guard (1...65535).contains(c.port), c.username.map(SSHConfig.isValidUsername) ?? true,
                  c.proxy.map(SSHConfig.isValidProxy) ?? true else { skip("Invalid port, username or proxy"); continue }
            let base = [host.label, host.address, "host"].lazy.map(safe).first { !$0.isEmpty }!
            var unique = base, n = 2
            while !taken.insert(unique.lowercased()).inserted { unique = "\(base)-\(n)"; n += 1 }
            alias[host.id] = unique
            usable.append((host, c, address))
        }
        // Dropping a host can break the chain of another, so repeat until every chain is whole.
        while let i = usable.firstIndex(where: { $0.connection.jumps.contains { alias[$0.hostID] == nil } }) {
            let host = usable.remove(at: i).host
            alias[host.id] = nil
            skipped.append(.init(name: host.label.isEmpty ? host.address : host.label, reason: "Its jump host can't be exported"))
        }
        var blocks = ["# Exported from Bowline. Passwords and private keys are not included.\n"]
        for (host, c, address) in usable {
            let hops = c.jumps.compactMap { alias[$0.hostID] }
            var lines = ["Host \(alias[host.id]!)", "  HostName \(address.replacingOccurrences(of: "%", with: "%%"))"]
            if let key = c.key { lines.insert("# Key: " + key.label.split(whereSeparator: \.isNewline).joined(separator: " "), at: 0) }
            if c.port != VaultData.defaultPort { lines.append("  Port \(c.port)") }
            if let user = c.username { lines.append("  User \(user)") }
            if !hops.isEmpty, c.proxy != nil, c.jumps[0].connection.proxy == nil {
                skipped.append(.init(name: host.label.isEmpty ? host.address : host.label, reason: "Exported without its proxy: ssh can't combine one with jump hosts"))
            }
            if !hops.isEmpty { lines.append("  ProxyJump " + hops.joined(separator: ",")) }
            else if let proxy = c.proxy.flatMap({ try? SSHConfig.proxyCommand($0) }) { lines.append("  " + proxy) }
            if c.forwardAgent { lines.append("  ForwardAgent yes") }
            blocks.append(lines.joined(separator: "\n") + "\n")
        }
        return (blocks.joined(separator: "\n"), skipped)
    }

    /// A label as a `Host` name: no spaces, patterns or option-like dashes.
    private static func safe(_ label: String) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        return String(label.map { allowed.contains($0) ? $0 : "-" }).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }
}
