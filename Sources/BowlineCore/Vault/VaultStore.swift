import CryptoKit
import Foundation

public enum VaultError: Error, Equatable {
    case corrupt
}

/// The whole vault as one ChaChaPoly-sealed JSON document. Secrets live inside it.
// ponytail: whole-file rewrite per save; split into per-record files when sync lands (design D10).
public struct VaultStore: Sendable {
    public let fileURL: URL
    public let backupURL: URL
    let key: SymmetricKey

    public init(fileURL: URL, backupURL: URL, key: SymmetricKey) {
        self.fileURL = fileURL
        self.backupURL = backupURL
        self.key = key
    }

    public func load() throws -> VaultData {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return VaultData() }
        let sealed = try Data(contentsOf: fileURL)
        do {
            let plain = try ChaChaPoly.open(ChaChaPoly.SealedBox(combined: sealed), using: key)
            return try JSONDecoder().decode(VaultData.self, from: plain)
        } catch {
            throw VaultError.corrupt
        }
    }

    public func save(_ vault: VaultData) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let sealed = try ChaChaPoly.seal(encoder.encode(vault), using: key).combined
        let fm = FileManager.default
        if fm.fileExists(atPath: fileURL.path) {
            try? fm.removeItem(at: backupURL)
            try fm.copyItem(at: fileURL, to: backupURL)
        }
        try sealed.write(to: fileURL, options: [.atomic])
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }
}
