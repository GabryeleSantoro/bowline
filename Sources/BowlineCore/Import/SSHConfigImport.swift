import Foundation

/// Reads the hosts of an OpenSSH client config. Names come from the file; what each one means comes from `ssh -G`,
/// so `Host *`, `Match` and `Include` apply exactly as they do on the command line.
/// Only for the user's own config: `ssh -G` runs `Match exec` commands.
public enum SSHConfigImport {
    /// Literal names on `Host` lines, in file order, each once, following `Include`.
    public static func aliases(in config: URL, sshDir: URL) -> [String] {
        var names: [String] = []
        var seenFiles: Set<String> = []
        func read(_ file: String) {
            guard seenFiles.insert(file).inserted, let data = FileManager.default.contents(atPath: file) else { return }
            for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) {
                let words = words(line)
                switch words.first?.lowercased() {
                case "host":
                    for name in words.dropFirst() where !name.contains(where: { "*?!".contains($0) }) && !names.contains(name) {
                        names.append(name)
                    }
                case "include":
                    for pattern in words.dropFirst() { expand(pattern, sshDir: sshDir).forEach(read) }
                default: break
                }
            }
        }
        read(config.path)
        return names
    }

    /// One alias from `ssh -G` output. `ssh -G` prints defaults too, so a value equal to `baseline` (the output for an
    /// empty config) counts as not set. `proxyJump` is the raw value.
    static func host(alias: String, output: String, baseline: String, home: URL) -> (host: ImportedHost, proxyJump: String?) {
        let defaults = options(baseline)
        let set = options(output).filter { defaults[$0.key] != $0.value }
        var h = ImportedHost(label: alias, address: set["hostname"]?.first ?? alias, port: set["port"]?.first.flatMap(Int.init),
                             username: set["user"]?.first)
        if let agent = set["forwardagent"]?.first, agent != "no" { h.forwardAgent = true }
        if set["proxycommand"] != nil { h.notes.append("ProxyCommand left out: connects directly") }

        let keys = (set["identityfile"] ?? []).filter { $0 != "none" }.map { path in
            path.hasPrefix("~/") ? home.path + path.dropFirst() : path.replacingOccurrences(of: "%d", with: home.path)
        }
        h.keyFile = keys.first { !$0.contains("%") && FileManager.default.fileExists(atPath: $0) }
        if h.keyFile == nil, let key = keys.first {
            h.notes.append("Key \(key) left out: " + (key.contains("%") ? "its path has a % token" : "file not found"))
        }

        for (option, kind) in [("localforward", PortForward.Kind.local), ("dynamicforward", .dynamic), ("remoteforward", .remote)] {
            for value in set[option] ?? [] {
                if let rule = forward(kind, value) { h.forwards.append(rule) } else {
                    h.notes.append("\(option) \(value) left out: not supported")
                }
            }
        }
        return (h, set["proxyjump"]?.first)
    }

    // ponytail: one `ssh -G` at a time, a few ms each; run them in parallel if a config with thousands of hosts is slow.
    public static func load(config: URL, sshDir: URL, environment: [String: String]) async throws -> ImportPreview {
        let home = FileManager.default.homeDirectoryForCurrentUser
        func dump(_ file: String, _ name: String) async throws -> String {
            try await Tool.run("/usr/bin/ssh", ["-G", "-F", file, "--", name], environment: environment).checked().stdout
        }
        let baseline = try await dump("/dev/null", "bowline-probe")
        _ = try await dump(config.path, "bowline-probe") // a broken config fails once, with ssh's own message

        var hosts: [ImportedHost] = []
        var skipped: [SkippedImport] = []
        var index: [String: Int] = [:] // alias or raw hop → position in `hosts`
        var hops: [[String]] = []
        func add(_ name: String, _ found: (host: ImportedHost, proxyJump: String?)) {
            index[name] = hosts.count
            hosts.append(found.host)
            hops.append(found.proxyJump?.split(separator: ",").map(String.init) ?? [])
        }
        for alias in aliases(in: config, sshDir: sshDir) {
            do {
                add(alias, host(alias: alias, output: try await dump(config.path, alias), baseline: baseline, home: home))
            } catch {
                skipped.append(.init(name: alias, reason: "\(error)"))
            }
        }
        // Hops written as `user@host:port` become hosts of their own. The list grows while it is walked.
        var next = 0
        while next < hosts.count {
            for hop in hops[next] where index[hop] == nil {
                let target = splitHop(hop)
                guard let output = try? await dump(config.path, target.host) else { continue }
                var found = host(alias: target.host, output: output, baseline: baseline, home: home)
                found.host.label = hop
                found.host.username = target.user ?? found.host.username
                found.host.port = target.port ?? found.host.port
                add(hop, found)
            }
            next += 1
        }
        /// ssh reaches the first hop through that hop's own ProxyJump; Bowline ignores a hop's chain, so it is spelled out.
        func chain(_ i: Int, _ visited: Set<Int>) -> [Int] {
            let direct = hops[i].compactMap { index[$0] }.filter { !visited.contains($0) }
            guard let first = direct.first else { return [] }
            return chain(first, visited.union(direct)) + direct
        }
        for i in hosts.indices {
            hosts[i].jumps = chain(i, [i]).map { hosts[$0].id }
            if hops[i].contains(where: { index[$0] == nil }) { hosts[i].notes.append("A jump host was left out: ssh can't resolve it") }
        }
        return ImportPreview(hosts: hosts, skipped: skipped)
    }

    /// A config line's keyword and arguments: `key value`, `key=value`, "quoted values", `# comments`.
    private static func words(_ line: Substring) -> [String] {
        var words: [String] = []
        var word = "", quoted = false, open = false
        func close() {
            if open { words.append(word) }
            word = ""
            open = false
        }
        for c in line {
            if c == "\"" { quoted.toggle(); open = true }
            else if quoted { word.append(c) }
            else if c.isWhitespace || (c == "=" && words.count + (open ? 1 : 0) == 1) { close() }
            else if c == "#", !open { break }
            else { word.append(c); open = true }
        }
        close()
        return words
    }

    /// The files an `Include` argument matches. ssh takes relative ones from `~/.ssh`.
    private static func expand(_ pattern: String, sshDir: URL) -> [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let path = pattern.hasPrefix("~/") ? home + pattern.dropFirst() : pattern.hasPrefix("/") ? pattern : sshDir.path + "/" + pattern
        var g = glob_t()
        defer { globfree(&g) }
        guard glob(path, 0, nil, &g) == 0 else { return [] }
        return (0..<Int(g.gl_pathc)).compactMap { g.gl_pathv[$0].map { String(cString: $0) } }
    }

    private static func options(_ output: String) -> [String: [String]] {
        var result: [String: [String]] = [:]
        for line in output.split(whereSeparator: \.isNewline) {
            guard let space = line.firstIndex(of: " ") else { continue }
            result[line[..<space].lowercased(), default: []].append(String(line[line.index(after: space)...]))
        }
        return result
    }

    /// `8080 [localhost]:80`, `[::1]:8081 [h]:81`, or just the listening side for dynamic. `nil` for unix sockets
    /// and remote SOCKS (`[socks]:0`).
    private static func forward(_ kind: PortForward.Kind, _ value: String) -> PortForward? {
        let sides = value.split(separator: " ").map { splitHop(String($0)) }
        guard let listen = sides.first, let bindPort = listen.port ?? Int(listen.host) else { return nil }
        let bind = listen.port == nil ? nil : listen.host == "*" ? "0.0.0.0" : listen.host
        if kind == .dynamic { return PortForward(kind: kind, bindAddress: bind, bindPort: bindPort) }
        guard sides.count == 2, let port = sides[1].port, port > 0 else { return nil }
        return PortForward(kind: kind, bindAddress: bind, bindPort: bindPort, destinationHost: sides[1].host, destinationPort: port)
    }

    /// `[user@]host[:port]`, with IPv6 in brackets.
    static func splitHop(_ hop: String) -> (user: String?, host: String, port: Int?) {
        let at = hop.lastIndex(of: "@")
        var host = at.map { String(hop[hop.index(after: $0)...]) } ?? hop
        var port: Int?
        if let colon = host.lastIndex(of: ":"), host.hasPrefix("[") ? host[..<colon].hasSuffix("]") : host.firstIndex(of: ":") == colon {
            port = Int(host[host.index(after: colon)...])
            host = String(host[..<colon])
        }
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        return (at.map { String(hop[..<$0]) }, host, port)
    }
}
