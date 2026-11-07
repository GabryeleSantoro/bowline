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

    public static func render(_ c: ResolvedConnection, alias: String, paths: RuntimePaths) throws -> String {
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
        lines += [
            "  UserKnownHostsFile \(quote(paths.knownHosts.path)) \"~/.ssh/known_hosts\"",
            "  StrictHostKeyChecking ask",
            "  ControlMaster auto",
            "  ControlPath \(quote(paths.controlDir.path + "/%C"))",
            "  ControlPersist 60",
            "  ServerAliveInterval 30",
            "  ServerAliveCountMax 3",
        ]
        return lines.joined(separator: "\n") + "\n"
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
    static func validAddress(_ a: String) throws -> String {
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
