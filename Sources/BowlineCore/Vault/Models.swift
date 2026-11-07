import Foundation

/// Settings a host or group may set. `nil` means "inherit from the parent group".
/// New fields must stay Optional so older vault files keep decoding.
public struct ConnectionSettings: Codable, Hashable, Sendable {
    public var port: Int?
    public var username: String?
    public var password: String?
    public var keyID: UUID?
    /// An identity fills this level's empty username, password and key.
    public var identityID: UUID?
    /// Terminal theme; `nil` at every level = the app's light/dark theme.
    public var themeName: String?

    public init(port: Int? = nil, username: String? = nil, password: String? = nil,
                keyID: UUID? = nil, identityID: UUID? = nil, themeName: String? = nil) {
        self.port = port
        self.username = username
        self.password = password
        self.keyID = keyID
        self.identityID = identityID
        self.themeName = themeName
    }
}

/// A private key kept inside the sealed vault. It reaches ssh only through the private agent.
public struct SSHKey: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var label: String
    /// OpenSSH or PEM text, possibly encrypted with `passphrase`.
    public var privateKey: String
    /// `type base64`, no comment.
    public var publicKey: String
    /// Saved passphrase; `nil` means ask when the key is loaded.
    public var passphrase: String?
    /// OpenSSH certificate for this key (`…-cert-v01@openssh.com base64 [comment]`).
    public var certificate: String?

    public init(id: UUID = UUID(), label: String, privateKey: String, publicKey: String,
                passphrase: String? = nil, certificate: String? = nil) {
        self.id = id
        self.label = label
        self.privateKey = privateKey
        self.publicKey = publicKey
        self.passphrase = passphrase
        self.certificate = certificate
    }

    public var keyType: String { publicKey.split(separator: " ").first.map(String.init) ?? "" }
}

/// A reusable username + credential, attachable to hosts and groups.
public struct Identity: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var label: String
    public var username: String?
    public var password: String?
    public var keyID: UUID?

    public init(id: UUID = UUID(), label: String, username: String? = nil, password: String? = nil, keyID: UUID? = nil) {
        self.id = id
        self.label = label
        self.username = username
        self.password = password
        self.keyID = keyID
    }
}

public struct Host: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var label: String
    public var address: String
    public var groupID: UUID?
    public var tags: [String]
    public var settings: ConnectionSettings

    public init(id: UUID = UUID(), label: String, address: String, groupID: UUID? = nil,
                tags: [String] = [], settings: ConnectionSettings = .init()) {
        self.id = id
        self.label = label
        self.address = address
        self.groupID = groupID
        self.tags = tags
        self.settings = settings
    }
}

public struct HostGroup: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var label: String
    public var parentID: UUID?
    public var settings: ConnectionSettings

    public init(id: UUID = UUID(), label: String, parentID: UUID? = nil, settings: ConnectionSettings = .init()) {
        self.id = id
        self.label = label
        self.parentID = parentID
        self.settings = settings
    }
}

public struct VaultData: Codable, Equatable, Sendable {
    public var version: Int
    public var hosts: [Host]
    public var groups: [HostGroup]
    public var keys: [SSHKey]
    public var identities: [Identity]

    public init(version: Int = 1, hosts: [Host] = [], groups: [HostGroup] = [],
                keys: [SSHKey] = [], identities: [Identity] = []) {
        self.version = version
        self.hosts = hosts
        self.groups = groups
        self.keys = keys
        self.identities = identities
    }

    /// Arrays added after M1 default to empty so older vault files keep opening.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        hosts = try c.decode([Host].self, forKey: .hosts)
        groups = try c.decode([HostGroup].self, forKey: .groups)
        keys = try c.decodeIfPresent([SSHKey].self, forKey: .keys) ?? []
        identities = try c.decodeIfPresent([Identity].self, forKey: .identities) ?? []
    }
}

/// A host's settings after inheritance and defaults.
public struct ResolvedConnection: Equatable, Sendable {
    public var address: String
    public var port: Int
    public var username: String?
    public var password: String?
    public var key: SSHKey?
    public var themeName: String?

    public init(address: String, port: Int, username: String?, password: String?, key: SSHKey? = nil,
                themeName: String? = nil) {
        self.address = address
        self.port = port
        self.username = username
        self.password = password
        self.key = key
        self.themeName = themeName
    }
}
