import CryptoKit
import Foundation

public enum KeyKind: String, CaseIterable, Identifiable, Sendable {
    case ed25519, ecdsa256, ecdsa384, ecdsa521, rsa3072, rsa4096

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .ed25519: "Ed25519"
        case .ecdsa256: "ECDSA P-256"
        case .ecdsa384: "ECDSA P-384"
        case .ecdsa521: "ECDSA P-521"
        case .rsa3072: "RSA 3072"
        case .rsa4096: "RSA 4096"
        }
    }

    public var keygenArgs: [String] {
        switch self {
        case .ed25519: ["-t", "ed25519"]
        case .ecdsa256: ["-t", "ecdsa", "-b", "256"]
        case .ecdsa384: ["-t", "ecdsa", "-b", "384"]
        case .ecdsa521: ["-t", "ecdsa", "-b", "521"]
        case .rsa3072: ["-t", "rsa", "-b", "3072"]
        case .rsa4096: ["-t", "rsa", "-b", "4096"]
        }
    }
}

/// Key handling on top of OpenSSH. Private keys travel over stdin and passphrases over askpass,
/// so neither appears in argv; the only file written is ssh-keygen's output, which is always encrypted.
public enum KeyTool {
    /// `environment` must carry an askpass that answers ssh-keygen's two passphrase prompts with a non-empty passphrase.
    public static func generate(_ kind: KeyKind, comment: String,
                                environment: [String: String]) async throws -> (privateKey: String, publicKey: String) {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appending(path: "bowline-keygen-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: dir) }
        let file = dir.appending(path: "k")
        // No -N: the passphrase would sit in argv. ssh-keygen asks for it through askpass instead.
        _ = try await Tool.run("/usr/bin/ssh-keygen", ["-q"] + kind.keygenArgs + ["-C", comment, "-f", file.path],
                               environment: environment).checked()
        let privateKey = try String(contentsOf: file, encoding: .utf8)
        // A failed askpass reads as an empty passphrase, so ssh-keygen would have written plaintext.
        guard isEncrypted(privateKey) else { throw ToolError(message: "generated key was not encrypted") }
        let publicKey = try String(contentsOf: file.appendingPathExtension("pub"), encoding: .utf8)
        return (privateKey, publicKeyFields(publicKey))
    }

    /// Validates a private key (any format ssh-add reads) by loading it into a throwaway agent, and returns its public key.
    /// `ssh-keygen -y -f /dev/stdin` can't do this: it rejects a pipe as "too open".
    public static func publicKey(of privateKey: String, scratchSocket: String,
                                 environment: [String: String]) async throws -> String {
        let agent = try await SSHAgent.start(socket: scratchSocket)
        defer { agent.stop() }
        try await agent.add(privateKey: privateKey, environment: environment)
        guard let key = try await agent.publicKeys().first else { throw ToolError(message: "The key could not be read.") }
        return key
    }

    public static func isEncrypted(_ privateKey: String) -> Bool {
        let lines = privateKey.split(whereSeparator: \.isNewline)
        guard lines.first?.contains("OPENSSH PRIVATE KEY") == true else { return privateKey.contains("ENCRYPTED") }
        let body = lines.dropFirst().prefix { !$0.hasPrefix("-----") }.joined()
        let magic = Data("openssh-key-v1\0".utf8)
        guard let blob = Data(base64Encoded: body), blob.starts(with: magic), blob.count >= magic.count + 4 else { return false }
        let length = blob[magic.count..<magic.count + 4].reduce(0) { $0 << 8 | Int($1) }
        let start = magic.count + 4
        guard blob.count >= start + length else { return false }
        return String(decoding: blob[start..<start + length], as: UTF8.self) != "none"
    }

    /// The public key stored in clear inside an OpenSSH private key, even an encrypted one. `nil` for PEM and damaged keys.
    public static func embeddedPublicKey(_ privateKey: String) -> String? {
        let lines = privateKey.split(whereSeparator: \.isNewline)
        guard lines.first?.contains("OPENSSH PRIVATE KEY") == true else { return nil }
        let magic = Data("openssh-key-v1\0".utf8)
        guard let blob = Data(base64Encoded: lines.dropFirst().prefix { !$0.hasPrefix("-----") }.joined()), blob.starts(with: magic) else { return nil }
        var head = WireReader(blob.dropFirst(magic.count))
        guard head.string() != nil, head.string() != nil, head.string() != nil else { return nil } // cipher, kdf, kdf options
        head.skip(4) // number of keys, always 1
        guard let key = head.string() else { return nil }
        var fields = WireReader(key)
        guard let type = fields.string().flatMap({ String(data: $0, encoding: .utf8) }), !type.isEmpty else { return nil }
        return type + " " + key.base64EncodedString()
    }

    /// Pasted keys arrive with CRLF line endings and stray whitespace; ssh-add wants neither.
    public static func normalize(_ privateKey: String) -> String {
        privateKey.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }

    /// `type base64` without the comment.
    public static func publicKeyFields(_ line: String) -> String {
        line.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ").prefix(2).joined(separator: " ")
    }

    /// `SHA256:…` as printed by `ssh-keygen -l`.
    public static func fingerprint(_ publicKey: String) -> String? {
        let fields = publicKey.split(separator: " ")
        guard fields.count >= 2, let blob = Data(base64Encoded: String(fields[1])) else { return nil }
        return "SHA256:" + Data(SHA256.hash(data: blob)).base64EncodedString().trimmingCharacters(in: ["="])
    }

    /// Writes what a session config points at: `<uuid>.pub` and, when set, `<uuid>-cert.pub` (removed when not).
    public static func writePublicFiles(for key: SSHKey, paths: RuntimePaths) throws {
        try writePublic(key.publicKey + "\n", to: paths.publicKeyFile(for: key.id))
        let cert = paths.certificateFile(for: key.id)
        if let certificate = key.certificate {
            try writePublic(certificate.trimmingCharacters(in: .whitespacesAndNewlines) + "\n", to: cert)
        } else {
            try? FileManager.default.removeItem(at: cert)
        }
    }

    private static func writePublic(_ text: String, to url: URL) throws {
        try Data(text.utf8).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    public static func isValidCertificate(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let fields = t.split(separator: " ")
        return !t.contains(where: \.isNewline) && fields.count >= 2
            && fields[0].hasSuffix("-cert-v01@openssh.com") && Data(base64Encoded: String(fields[1])) != nil
    }
}
