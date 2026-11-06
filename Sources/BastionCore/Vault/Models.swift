import Foundation

/// Settings a host or group may set. `nil` means "inherit from the parent group".
/// New fields must stay Optional so older vault files keep decoding.
public struct ConnectionSettings: Codable, Hashable, Sendable {
    public var port: Int?
    public var username: String?
    public var password: String?

    public init(port: Int? = nil, username: String? = nil, password: String? = nil) {
        self.port = port
        self.username = username
        self.password = password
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

    public init(version: Int = 1, hosts: [Host] = [], groups: [HostGroup] = []) {
        self.version = version
        self.hosts = hosts
        self.groups = groups
    }
}

/// A host's settings after inheritance and defaults.
public struct ResolvedConnection: Equatable, Sendable {
    public var address: String
    public var port: Int
    public var username: String?
    public var password: String?

    public init(address: String, port: Int, username: String?, password: String?) {
        self.address = address
        self.port = port
        self.username = username
        self.password = password
    }
}
