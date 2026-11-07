import Foundation

extension VaultData {
    public static let defaultPort = 22
    public static let telnetPort = 23

    /// Per-field inheritance: host first, then each ancestor group nearest-first, then defaults.
    /// An identity counts at the level that picks it, filling that level's empty fields.
    /// Jump hops resolve with their own settings but not their own chains, so a chain can't loop.
    public func resolve(_ host: Host, withJumps: Bool = true) -> ResolvedConnection {
        let chain = ([host.settings] + ancestors(of: host.groupID).map(\.settings)).map(expandIdentity)
        let keyID = chain.lazy.compactMap(\.keyID).first
        let transport = chain.lazy.compactMap(\.transport).first ?? .ssh
        let jumpIDs = withJumps ? chain.lazy.compactMap(\.jumpHostIDs).first ?? [] : []
        return ResolvedConnection(
            address: host.address,
            port: chain.lazy.compactMap(\.port).first ?? (transport == .telnet ? Self.telnetPort : Self.defaultPort),
            username: chain.lazy.compactMap(\.username).first,
            password: chain.lazy.compactMap(\.password).first,
            key: keyID.flatMap { id in keys.first { $0.id == id } },
            themeName: chain.lazy.compactMap(\.themeName).first,
            transport: transport,
            jumps: jumpIDs.filter { $0 != host.id }.compactMap { id in
                hosts.first { $0.id == id }.map { JumpHop(hostID: id, connection: resolve($0, withJumps: false)) }
            },
            proxy: chain.lazy.compactMap(\.proxy).first,
            forwardAgent: chain.lazy.compactMap(\.forwardAgent).first ?? false
        )
    }

    func expandIdentity(_ s: ConnectionSettings) -> ConnectionSettings {
        guard let id = s.identityID, let identity = identities.first(where: { $0.id == id }) else { return s }
        var e = s
        e.username = s.username ?? identity.username
        e.password = s.password ?? identity.password
        e.keyID = s.keyID ?? identity.keyID
        return e
    }

    /// Deletes a key and every reference to it.
    public mutating func removeKey(_ id: UUID) {
        keys.removeAll { $0.id == id }
        for i in hosts.indices where hosts[i].settings.keyID == id { hosts[i].settings.keyID = nil }
        for i in groups.indices where groups[i].settings.keyID == id { groups[i].settings.keyID = nil }
        for i in identities.indices where identities[i].keyID == id { identities[i].keyID = nil }
    }

    /// Deletes an identity and every reference to it.
    public mutating func removeIdentity(_ id: UUID) {
        identities.removeAll { $0.id == id }
        for i in hosts.indices where hosts[i].settings.identityID == id { hosts[i].settings.identityID = nil }
        for i in groups.indices where groups[i].settings.identityID == id { groups[i].settings.identityID = nil }
    }

    /// The group and its parents, nearest first. Stops at a cycle or a dangling parent.
    public func ancestors(of groupID: UUID?) -> [HostGroup] {
        var result: [HostGroup] = []
        var seen: Set<UUID> = []
        var next = groupID
        while let id = next, seen.insert(id).inserted, let group = groups.first(where: { $0.id == id }) {
            result.append(group)
            next = group.parentID
        }
        return result
    }

    /// The group itself plus every group nested under it, at any depth.
    public func descendantIDs(of groupID: UUID) -> Set<UUID> {
        var result: Set<UUID> = [groupID]
        var frontier = [groupID]
        while let id = frontier.popLast() {
            for child in groups where child.parentID == id && result.insert(child.id).inserted {
                frontier.append(child.id)
            }
        }
        return result
    }

    /// Hosts in a group (including subgroups; `nil` = all), matching the search text and carrying every tag.
    public func hosts(inGroup groupID: UUID?, query: String, tags: Set<String>) -> [Host] {
        let scope = groupID.map(descendantIDs(of:))
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return hosts.filter { host in
            if let scope {
                guard let gid = host.groupID, scope.contains(gid) else { return false }
            }
            if !tags.isSubset(of: host.tags) { return false }
            if q.isEmpty { return true }
            let haystack = [host.label, host.address, host.settings.username ?? ""] + host.tags
            return haystack.contains { $0.lowercased().contains(q) }
        }
    }

    public var allTags: [String] {
        Array(Set(hosts.flatMap(\.tags))).sorted()
    }
}

public struct GroupNode: Identifiable, Hashable, Sendable {
    public var group: HostGroup
    /// `nil` for leaves, so SwiftUI's `OutlineGroup` shows no disclosure arrow.
    public var children: [GroupNode]?
    public var id: UUID { group.id }
}

extension VaultData {
    /// Groups as a tree sorted by label. Groups unreachable from a root (cycles) become roots, so each shows exactly once.
    public func groupTree() -> [GroupNode] {
        let sorted = groups.sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
        let ids = Set(groups.map(\.id))
        var visited: Set<UUID> = []
        func node(_ g: HostGroup) -> GroupNode {
            visited.insert(g.id)
            let kids = sorted.filter { $0.parentID == g.id && !visited.contains($0.id) }.map(node)
            return GroupNode(group: g, children: kids.isEmpty ? nil : kids)
        }
        var roots = sorted.filter { $0.parentID.map { !ids.contains($0) } ?? true }.map(node)
        for g in sorted where !visited.contains(g.id) {
            roots.append(node(g))
        }
        return roots
    }
}
