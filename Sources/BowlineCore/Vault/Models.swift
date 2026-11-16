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
    public var transport: Transport?
    /// Hosts to hop through, first hop first. `[]` = connect directly even if a group sets a chain.
    public var jumpHostIDs: [UUID]?
    /// `socks5://host:port`, `socks4://host:port` or `http://host:port` (no credentials).
    public var proxy: String?
    public var forwardAgent: Bool?

    public init(port: Int? = nil, username: String? = nil, password: String? = nil,
                keyID: UUID? = nil, identityID: UUID? = nil, themeName: String? = nil,
                transport: Transport? = nil, jumpHostIDs: [UUID]? = nil, proxy: String? = nil, forwardAgent: Bool? = nil) {
        self.port = port
        self.username = username
        self.password = password
        self.keyID = keyID
        self.identityID = identityID
        self.themeName = themeName
        self.transport = transport
        self.jumpHostIDs = jumpHostIDs
        self.proxy = proxy
        self.forwardAgent = forwardAgent
    }
}

public enum Transport: String, Codable, CaseIterable, Sendable {
    case ssh, mosh, telnet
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
    /// Remote folders saved in the SFTP browser. Optional so vaults from before M5 keep decoding.
    public var bookmarks: [String]?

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

/// A port-forwarding rule: `ssh -L`, `-R` or `-D` through one vault host.
public struct PortForward: Codable, Hashable, Identifiable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case local, remote, dynamic
    }

    public var id: UUID
    public var label: String
    public var kind: Kind
    /// The SSH host the tunnel goes through.
    public var hostID: UUID?
    /// `nil` = loopback (ssh's default). For `.remote` this is the address on the server.
    public var bindAddress: String?
    public var bindPort: Int
    /// Where connections go: seen from the server for `.local`, from this Mac for `.remote`. Unused for `.dynamic`.
    public var destinationHost: String
    public var destinationPort: Int
    public var autoStart: Bool

    public init(id: UUID = UUID(), label: String = "", kind: Kind = .local, hostID: UUID? = nil, bindAddress: String? = nil,
                bindPort: Int, destinationHost: String = "", destinationPort: Int = 0, autoStart: Bool = false) {
        self.id = id
        self.label = label
        self.kind = kind
        self.hostID = hostID
        self.bindAddress = bindAddress
        self.bindPort = bindPort
        self.destinationHost = destinationHost
        self.destinationPort = destinationPort
        self.autoStart = autoStart
    }
}

/// A folder for snippets. One level only.
public struct SnippetPackage: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var label: String

    public init(id: UUID = UUID(), label: String) {
        self.id = id
        self.label = label
    }
}

/// A saved command, pasted or run into a terminal pane.
public struct Snippet: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var label: String
    public var text: String
    public var packageID: UUID?

    public init(id: UUID = UUID(), label: String, text: String, packageID: UUID? = nil) {
        self.id = id
        self.label = label
        self.text = text
        self.packageID = packageID
    }

    /// Blank text would type nothing.
    public var isSavable: Bool { !text.allSatisfy(\.isWhitespace) }

    /// What goes to the pty. The tty is typed into, so every line break is Return (`\r`). Run ends on one Return; Paste on none.
    public func typed(run: Bool) -> String {
        var t = text.replacingOccurrences(of: "\r\n", with: "\r").replacingOccurrences(of: "\n", with: "\r")
        if run { if !t.hasSuffix("\r") { t += "\r" } } else if t.hasSuffix("\r") { t.removeLast() }
        return t
    }
}

public struct VaultData: Codable, Equatable, Sendable {
    public var version: Int
    public var hosts: [Host]
    public var groups: [HostGroup]
    public var keys: [SSHKey]
    public var identities: [Identity]
    public var forwards: [PortForward]
    public var ai: AISettings?
    public var snippets: [Snippet]
    public var snippetPackages: [SnippetPackage]
    public var workspaces: [Workspace]
    /// The tabs open at last quit, reopened on launch.
    public var lastSession: [Workspace]?

    public init(version: Int = 1, hosts: [Host] = [], groups: [HostGroup] = [],
                keys: [SSHKey] = [], identities: [Identity] = [], forwards: [PortForward] = [], ai: AISettings? = nil,
                snippets: [Snippet] = [], snippetPackages: [SnippetPackage] = [],
                workspaces: [Workspace] = [], lastSession: [Workspace]? = nil) {
        self.workspaces = workspaces
        self.lastSession = lastSession
        self.ai = ai
        self.snippets = snippets
        self.snippetPackages = snippetPackages
        self.version = version
        self.hosts = hosts
        self.groups = groups
        self.keys = keys
        self.identities = identities
        self.forwards = forwards
    }

    /// Arrays added after M1 default to empty so older vault files keep opening.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        hosts = try c.decode([Host].self, forKey: .hosts)
        groups = try c.decode([HostGroup].self, forKey: .groups)
        keys = try c.decodeIfPresent([SSHKey].self, forKey: .keys) ?? []
        identities = try c.decodeIfPresent([Identity].self, forKey: .identities) ?? []
        forwards = try c.decodeIfPresent([PortForward].self, forKey: .forwards) ?? []
        ai = try c.decodeIfPresent(AISettings.self, forKey: .ai)
        snippets = try c.decodeIfPresent([Snippet].self, forKey: .snippets) ?? []
        snippetPackages = try c.decodeIfPresent([SnippetPackage].self, forKey: .snippetPackages) ?? []
        workspaces = try c.decodeIfPresent([Workspace].self, forKey: .workspaces) ?? []
        lastSession = try c.decodeIfPresent([Workspace].self, forKey: .lastSession)
    }

    /// Deleting a package keeps its snippets, unpackaged.
    public mutating func removePackage(_ id: UUID) {
        snippetPackages.removeAll { $0.id == id }
        for i in snippets.indices where snippets[i].packageID == id { snippets[i].packageID = nil }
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
    public var transport: Transport
    public var jumps: [JumpHop]
    public var proxy: String?
    public var forwardAgent: Bool

    public init(address: String, port: Int, username: String?, password: String?, key: SSHKey? = nil,
                themeName: String? = nil, transport: Transport = .ssh, jumps: [JumpHop] = [],
                proxy: String? = nil, forwardAgent: Bool = false) {
        self.address = address
        self.port = port
        self.username = username
        self.password = password
        self.key = key
        self.themeName = themeName
        self.transport = transport
        self.jumps = jumps
        self.proxy = proxy
        self.forwardAgent = forwardAgent
    }

    /// The jump hops, then the host itself: everything ssh signs in to.
    public var chain: [ResolvedConnection] { jumps.map(\.connection) + [self] }
}

/// One hop of a jump chain, resolved with its own settings (its own chain is ignored).
public struct JumpHop: Equatable, Sendable {
    public var hostID: UUID
    public var connection: ResolvedConnection

    public init(hostID: UUID, connection: ResolvedConnection) {
        self.hostID = hostID
        self.connection = connection
    }

    public var alias: String { SSHConfig.alias(for: hostID) }
}
