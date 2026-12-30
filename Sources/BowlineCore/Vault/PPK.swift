import CryptoKit
import Foundation

/// PuTTY private key files, versions 2 and 3, without a passphrase. Layout: PuTTY manual, Appendix C.
// ponytail: encrypted files are refused with the puttygen command to run; v3 needs Argon2, which macOS doesn't ship.
public enum PPK {
    public static func isPPK(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("PuTTY-User-Key-File-")
    }

    /// The same key as an unencrypted OpenSSH private key.
    public static func openSSH(_ text: String) throws -> String {
        let damaged = ToolError(message: "This PuTTY key is damaged or incomplete.")
        var version = "", type = "", fields: [String: String] = [:], blobs: [String: Data] = [:]
        var lines = text.trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: \.isNewline)[...]
        while let line = lines.popFirst() {
            guard let colon = line.range(of: ": ") ?? line.range(of: ":") else { throw damaged }
            let name = String(line[..<colon.lowerBound]), value = String(line[colon.upperBound...])
            if name.hasPrefix("PuTTY-User-Key-File-") {
                version = String(name.dropFirst("PuTTY-User-Key-File-".count))
                type = value
            } else if name == "Public-Lines" || name == "Private-Lines" {
                guard let count = Int(value), (0...lines.count).contains(count),
                      let blob = Data(base64Encoded: lines.prefix(count).joined()) else { throw damaged }
                blobs[name] = blob
                lines = lines.dropFirst(count)
            } else {
                fields[name] = value
            }
        }
        guard version == "2" || version == "3" else { throw ToolError(message: "PuTTY key files of version “\(version)” are not supported.") }
        guard ["ssh-ed25519", "ssh-rsa", "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp521"].contains(type) else {
            throw ToolError(message: "PuTTY keys of type “\(type)” are not supported.")
        }
        guard let encryption = fields["Encryption"] else { throw damaged }
        guard encryption == "none" else {
            throw ToolError(message: "This PuTTY key has a passphrase. Convert it first (brew install putty), then import the result:\n"
                + "puttygen key.ppk -O private-openssh -o key")
        }
        guard let publicBlob = blobs["Public-Lines"], let privateBlob = blobs["Private-Lines"], let mac = fields["Private-MAC"] else { throw damaged }

        let comment = fields["Comment"] ?? ""
        var signed = Data()
        for part in [Data(type.utf8), Data(encryption.utf8), Data(comment.utf8), publicBlob, privateBlob] { signed.append(wire: part) }
        let expected: Data
        if version == "3" {
            expected = Data(HMAC<SHA256>.authenticationCode(for: signed, using: SymmetricKey(data: Data())))
        } else {
            let key = SymmetricKey(data: Data(Insecure.SHA1.hash(data: Data("putty-private-key-file-mac-key".utf8))))
            expected = Data(HMAC<Insecure.SHA1>.authenticationCode(for: signed, using: key))
        }
        guard mac.lowercased() == expected.map({ String(format: "%02x", $0) }).joined() else { throw damaged }

        var pub = WireReader(publicBlob), priv = WireReader(privateBlob)
        guard let name = pub.string(), name == Data(type.utf8) else { throw damaged }
        var parts: [Data?]
        if type == "ssh-rsa" {
            let e = pub.string(), n = pub.string()
            let d = priv.string(), p = priv.string(), q = priv.string(), iqmp = priv.string()
            parts = [n, e, d, iqmp, p, q]
        } else if type == "ssh-ed25519" {
            guard let point = pub.string(), var seed = priv.string(), seed.count <= 32 else { throw damaged }
            seed.append(Data(count: 32 - seed.count)) // little-endian number, so leading zeros may be missing at the end
            guard try Curve25519.Signing.PrivateKey(rawRepresentation: seed).publicKey.rawRepresentation == point else { throw damaged }
            parts = [point, seed + point]
        } else {
            parts = [pub.string(), pub.string(), priv.string()]
        }

        var secret = Data(count: 8) // the two check numbers, equal
        secret.append(wire: name)
        for part in parts {
            guard let part else { throw damaged }
            secret.append(wire: part)
        }
        secret.append(wire: Data(comment.utf8))
        for pad in 1...8 where secret.count % 8 != 0 { secret.append(UInt8(pad)) }

        var file = Data("openssh-key-v1\0".utf8)
        for part in ["none", "none", ""] { file.append(wire: Data(part.utf8)) }
        file.append(contentsOf: [0, 0, 0, 1])
        file.append(wire: publicBlob)
        file.append(wire: secret)
        return "-----BEGIN OPENSSH PRIVATE KEY-----\n" + file.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
            + "\n-----END OPENSSH PRIVATE KEY-----\n"
    }
}

extension Data {
    /// An SSH `string`: 32-bit big-endian length, then the bytes.
    mutating func append(wire part: Data) {
        Swift.withUnsafeBytes(of: UInt32(part.count).bigEndian) { append(contentsOf: $0) }
        append(part)
    }
}

/// Reads SSH `string`s one after another; `nil` past the end.
struct WireReader {
    private var rest: Data

    init(_ data: Data) { rest = data }

    mutating func skip(_ count: Int) { rest = rest.dropFirst(count) }

    mutating func string() -> Data? {
        guard rest.count >= 4 else { return nil }
        let length = rest.prefix(4).reduce(0) { $0 << 8 | Int($1) }
        guard rest.count - 4 >= length else { return nil }
        defer { rest = rest.dropFirst(4 + length) }
        return Data(rest.dropFirst(4).prefix(length))
    }
}
