import Foundation

/// A host read from another program's file, before the user has agreed to import it. `nil` = the source didn't say.
public struct ImportedHost: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var label: String
    public var address: String
    public var port: Int?
    public var username: String?
    public var password: String?
    public var transport: Transport?
    /// Group names, outermost first.
    public var groupPath: [String]
    public var tags: [String]
    public var proxy: String?
    public var forwardAgent: Bool?
    /// Other hosts of the same preview, first hop first.
    public var jumps: [UUID]
    /// Absolute path of the private key.
    public var keyFile: String?
    public var forwards: [PortForward]
    /// What didn't carry over, for the preview.
    public var notes: [String]

    public init(id: UUID = UUID(), label: String, address: String, port: Int? = nil, username: String? = nil,
                password: String? = nil, transport: Transport? = nil, groupPath: [String] = [], tags: [String] = [],
                proxy: String? = nil, forwardAgent: Bool? = nil, jumps: [UUID] = [], keyFile: String? = nil,
                forwards: [PortForward] = [], notes: [String] = []) {
        self.id = id
        self.label = label
        self.address = address
        self.port = port
        self.username = username
        self.password = password
        self.transport = transport
        self.groupPath = groupPath
        self.tags = tags
        self.proxy = proxy
        self.forwardAgent = forwardAgent
        self.jumps = jumps
        self.keyFile = keyFile
        self.forwards = forwards
        self.notes = notes
    }
}

public struct SkippedImport: Equatable, Sendable {
    public var name: String
    public var reason: String

    public init(name: String, reason: String) {
        self.name = name
        self.reason = reason
    }
}

/// What an import would add. Every parser's result passes through `init`, which drops values that could inject
/// ssh_config directives or options, so nothing unsafe reaches the vault.
public struct ImportPreview: Equatable, Sendable {
    public private(set) var hosts: [ImportedHost]
    public private(set) var skipped: [SkippedImport]

    public init(hosts: [ImportedHost], skipped: [SkippedImport] = []) {
        self.hosts = []
        self.skipped = skipped
        for var h in hosts {
            h.address = h.address.trimmingCharacters(in: .whitespacesAndNewlines)
            h.label = h.label.trimmingCharacters(in: .whitespacesAndNewlines)
            if h.label.isEmpty { h.label = h.address }
            guard SSHConfig.isValidAddress(h.address) else {
                self.skipped.append(.init(name: h.label, reason: h.address.isEmpty ? "No address" : "Invalid address “\(h.address)”"))
                continue
            }
            if let port = h.port, !(1...65535).contains(port) {
                self.skipped.append(.init(name: h.label, reason: "Invalid port \(port)"))
                continue
            }
            if let user = h.username?.trimmingCharacters(in: .whitespacesAndNewlines) {
                h.username = SSHConfig.isValidUsername(user) ? user : nil
                if h.username == nil, !user.isEmpty { h.notes.append("Username “\(user)” left out: unsupported characters") }
            }
            if let proxy = h.proxy, !SSHConfig.isValidProxy(proxy) {
                h.proxy = nil
                h.notes.append("Proxy “\(proxy)” left out: not supported")
            }
            h.forwards.removeAll { rule in
                guard (try? rule.argument()) == nil else { return false }
                h.notes.append("Port forward \(rule.bindPort) left out: not supported")
                return true
            }
            self.hosts.append(h)
        }
        let valid = Set(self.hosts.map(\.id))
        for i in self.hosts.indices where !valid.isSuperset(of: self.hosts[i].jumps) {
            self.hosts[i].jumps.removeAll { !valid.contains($0) }
            self.hosts[i].notes.append("A jump host was left out: it can't be imported")
        }
    }
}

extension VaultData {
    /// The vault host that already reaches the same place: same address, port, username and protocol. What the source
    /// left blank is filled in from the group the host would land in, as it would be after the import.
    public func existingHost(like host: ImportedHost) -> UUID? {
        var landing: UUID?
        for name in host.groupPath {
            guard let next = groups.first(where: { $0.parentID == landing && $0.label == name }) else { break }
            landing = next.id
        }
        let new = resolve(Host(label: "", address: host.address, groupID: landing,
                               settings: .init(port: host.port, username: host.username, transport: host.transport)), withJumps: false)
        return hosts.first { candidate in
            guard candidate.address.caseInsensitiveCompare(host.address) == .orderedSame else { return false }
            let old = resolve(candidate, withJumps: false)
            return old.port == new.port && old.username == new.username && old.transport == new.transport
        }?.id
    }

    /// The preview hosts an import would add: the selected ones, plus jump hosts they need that the vault lacks.
    public func additions(_ preview: ImportPreview, selected: Set<UUID>) -> Set<UUID> {
        plan(preview, selected: selected).adding
    }

    /// Also maps every host involved to its id in the vault, new or existing.
    private func plan(_ preview: ImportPreview, selected: Set<UUID>) -> (adding: Set<UUID>, vaultID: [UUID: UUID]) {
        let byID = Dictionary(uniqueKeysWithValues: preview.hosts.map { ($0.id, $0) })
        var vaultID: [UUID: UUID] = [:]
        var adding: Set<UUID> = []
        var queue = preview.hosts.map(\.id).filter(selected.contains)
        while let id = queue.popLast() {
            guard vaultID[id] == nil, let host = byID[id] else { continue }
            if !selected.contains(id), let existing = existingHost(like: host) {
                vaultID[id] = existing
                continue
            }
            vaultID[id] = UUID()
            adding.insert(id)
            queue += host.jumps
        }
        return (adding, vaultID)
    }

    /// Adds the selected hosts with their groups and port-forwarding rules; returns how many hosts were added.
    /// A jump host that wasn't selected is taken from the vault, or added too: without it the chain would be shorter
    /// than the user thinks. `keys` maps `keyFile` paths to vault keys.
    @discardableResult
    public mutating func apply(_ preview: ImportPreview, selected: Set<UUID>, keys: [String: UUID] = [:]) -> Int {
        let (adding, vaultID) = plan(preview, selected: selected)
        for h in preview.hosts where adding.contains(h.id) {
            let id = vaultID[h.id]!
            let jumps = h.jumps.compactMap { vaultID[$0] }
            hosts.append(Host(id: id, label: h.label, address: h.address, groupID: group(at: h.groupPath), tags: h.tags,
                              settings: ConnectionSettings(port: h.port, username: h.username, password: h.password,
                                                           keyID: h.keyFile.flatMap { keys[$0] }, transport: h.transport,
                                                           jumpHostIDs: jumps.isEmpty ? nil : jumps, proxy: h.proxy,
                                                           forwardAgent: h.forwardAgent)))
            for var rule in h.forwards {
                rule.id = UUID()
                rule.hostID = id
                rule.autoStart = false
                forwards.append(rule)
            }
        }
        return adding.count
    }

    /// The group at a path of names, creating what's missing.
    private mutating func group(at path: [String]) -> UUID? {
        var parent: UUID?
        for name in path {
            if let found = groups.first(where: { $0.parentID == parent && $0.label == name }) {
                parent = found.id
            } else {
                let new = HostGroup(label: name, parentID: parent)
                groups.append(new)
                parent = new.id
            }
        }
        return parent
    }
}
