import Foundation

public enum ConfigError: Error, Equatable {
    case invalid(field: String)
}

/// Renders one `Host` block for `ssh -F`. Values come from user/imported data, so they are
/// validated against allow-lists: a newline in a username would otherwise inject directives.
public enum SSHConfig {
    public static func alias(for id: UUID) -> String {
        "bowline-" + id.uuidString.lowercased()
    }

    /// The host's block, preceded by one block per jump hop. The first link (hop 1, or the host when it has no chain)
    /// goes through the proxy; the host reaches the rest with `ProxyJump`. Only the host's own connection becomes a ControlMaster.
    public static func render(_ c: ResolvedConnection, alias: String, paths: RuntimePaths) throws -> String {
        let proxy = try (c.jumps.first?.connection.proxy ?? c.proxy).map(proxyCommand)
        var blocks = try c.jumps.enumerated().map { i, hop in
            try block(hop.connection, alias: hop.alias, paths: paths, route: i == 0 ? proxy : nil, isHost: false)
        }
        let route = c.jumps.isEmpty ? proxy : "ProxyJump " + c.jumps.map(\.alias).joined(separator: ",")
        blocks.append(try block(c, alias: alias, paths: paths, route: route, isHost: true))
        return blocks.joined(separator: "\n")
    }

    private static func block(_ c: ResolvedConnection, alias: String, paths: RuntimePaths, route: String?, isHost: Bool) throws -> String {
        let host = try validAddress(c.address)
        guard (1...65535).contains(c.port) else { throw ConfigError.invalid(field: "port") }
        var lines = [
            "Host \(alias)",
            "  HostName \(host.replacingOccurrences(of: "%", with: "%%"))",
            "  Port \(c.port)",
        ]
        if let user = c.username {
            guard isValidUsername(user) else { throw ConfigError.invalid(field: "username") }
            lines.append("  User \(user)")
        }
        if let key = c.key {
            // ssh gets only the public half; the private key is served by our agent.
            lines.append("  IdentityAgent \(quote(paths.agentSocket.path))")
            lines.append("  IdentityFile \(quote(paths.publicKeyFile(for: key.id).path))")
            if key.certificate != nil {
                lines.append("  CertificateFile \(quote(paths.certificateFile(for: key.id).path))")
            }
            lines.append("  IdentitiesOnly yes")
        }
        if let route { lines.append("  " + route) }
        // Forwards Bowline's private agent (the keys loaded this run), not the user's own.
        if isHost, c.forwardAgent { lines.append("  ForwardAgent \(quote(paths.agentSocket.path))") }
        lines += [
            "  UserKnownHostsFile \(quote(paths.knownHosts.path)) \"~/.ssh/known_hosts\"",
            "  StrictHostKeyChecking ask",
            // A hop reuses an open session to that host but never becomes a master itself.
            "  ControlMaster \(isHost ? "auto" : "no")",
            "  ControlPath \(quote(paths.controlDir.path + "/%C"))",
        ]
        if isHost { lines.append("  ControlPersist 60") }
        lines += [
            "  ServerAliveInterval 30",
            "  ServerAliveCountMax 3",
        ]
        return lines.joined(separator: "\n") + "\n"
    }

    /// `ProxyCommand` for a proxy URL, through macOS's `nc`. ponytail: nc can't send proxy passwords, so credentials
    /// are refused; an authenticated proxy needs our own relay (spec §5, `Bowline --proxy`).
    public static func proxyCommand(_ url: String) throws -> String {
        guard let u = URLComponents(string: url), let scheme = u.scheme?.lowercased(), let rawHost = u.host,
              let flag = ["socks5": "5", "socks4": "4", "http": "connect"][scheme],
              u.user == nil, u.password == nil, u.query == nil, u.fragment == nil, u.path.isEmpty || u.path == "/" else {
            throw ConfigError.invalid(field: "proxy")
        }
        let port = u.port ?? (scheme == "http" ? 8080 : 1080)
        guard let host = try? validAddress(rawHost), (1...65535).contains(port) else { throw ConfigError.invalid(field: "proxy") }
        let target = host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
        return "ProxyCommand /usr/bin/nc -X \(flag) -x \(target.replacingOccurrences(of: "%", with: "%%")) %h %p"
    }

    public static func isValidProxy(_ url: String) -> Bool {
        (try? proxyCommand(url)) != nil
    }

    public static func isValidUsername(_ u: String) -> Bool {
        !u.isEmpty && u.unicodeScalars.allSatisfy { s in
            !CharacterSet.whitespacesAndNewlines.contains(s) && !CharacterSet.controlCharacters.contains(s)
                && !"\"'\\%#".unicodeScalars.contains(s)
        }
    }

    public static func isValidAddress(_ a: String) -> Bool {
        (try? validAddress(a)) != nil
    }

    /// Returns the address ready for `HostName` (IPv6 brackets stripped) or throws.
    public static func validAddress(_ a: String) throws -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._:%-[]")
        guard !a.isEmpty, !a.hasPrefix("-"), a.unicodeScalars.allSatisfy(allowed.contains) else {
            throw ConfigError.invalid(field: "address")
        }
        let host = a.hasPrefix("[") && a.hasSuffix("]") ? String(a.dropFirst().dropLast()) : a
        guard !host.isEmpty, !host.contains("["), !host.contains("]") else { throw ConfigError.invalid(field: "address") }
        return host
    }

    static func quote(_ path: String) -> String {
        "\"\(path)\""
    }
}
