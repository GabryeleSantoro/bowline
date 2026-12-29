import Foundation
import Testing
@testable import BowlineCore

private let env = Launch.baseEnvironment(ProcessInfo.processInfo.environment)

/// Writes `files` (relative path → text) into a fresh directory.
private func folder(_ files: [String: String]) throws -> URL {
    let dir = try tempDir()
    for (path, text) in files {
        let file = dir.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }
    return dir
}

private func load(_ config: String) async throws -> ImportPreview {
    let dir = try folder(["config": config])
    return try await SSHConfigImport.load(config: dir.appending(path: "config"), sshDir: dir, environment: env)
}

private func parse(_ output: String, home: URL = URL(filePath: "/Users/me")) -> ImportedHost {
    SSHConfigImport.host(alias: "a", output: "hostname h\n" + output, baseline: "user me\nport 22\nidentityfile ~/.ssh/id_rsa\nforwardagent no\n",
                         home: home).host
}

@Test func aliasesSkipPatterns() throws {
    let dir = try folder(["config": "Host web prod-web\nHost *.x !y\n  host = \"db\"\r\nHost web\n# Host no\n"])
    #expect(SSHConfigImport.aliases(in: dir.appending(path: "config"), sshDir: dir) == ["web", "prod-web", "db"])
}

@Test func aliasesFollowIncludes() throws {
    let dir = try folder(["config": "Include inc/*.conf\nHost last\n", "inc/a.conf": "Host a\n", "inc/b.conf": "Host b\nInclude inc/b.conf\n"])
    #expect(SSHConfigImport.aliases(in: dir.appending(path: "config"), sshDir: dir) == ["a", "b", "last"])
}

@Test func defaultsAreNotSettings() {
    let h = parse("user me\nport 22\nidentityfile ~/.ssh/id_rsa\nforwardagent no\n")
    #expect(h.port == nil && h.username == nil && h.keyFile == nil && h.forwardAgent == nil)
    #expect(h.notes.isEmpty)
}

@Test func sshForwardsParse() {
    let h = parse("""
        localforward 8080 [localhost]:80
        localforward [::1]:8081 [fe80::1]:81
        localforward [*]:82 [h]:1
        dynamicforward 1080
        remoteforward 9000 [localhost]:3000
        remoteforward 9001 [socks]:0
        localforward /tmp/s.sock [localhost]:80
        """)
    func rule(_ i: Int) -> [String]? { try? h.forwards[i].argument() }
    #expect(h.forwards.count == 5)
    guard h.forwards.count == 5 else { return }
    #expect(rule(0) == ["-L", "8080:localhost:80"])
    #expect(rule(1) == ["-L", "[::1]:8081:[fe80::1]:81"])
    #expect(rule(2) == ["-L", "0.0.0.0:82:h:1"])
    #expect(rule(3) == ["-D", "1080"])
    #expect(rule(4) == ["-R", "9000:localhost:3000"])
    #expect(h.notes.count == 2)
}

@Test func keyPathExpands() throws {
    let home = try folder(["a b": "", ".ssh/k": ""])
    #expect(parse("identityfile ~/a b\n", home: home).keyFile == home.path + "/a b")
    #expect(parse("identityfile %d/.ssh/k\n", home: home).keyFile == home.path + "/.ssh/k")
    #expect(parse("identityfile ~/missing\nidentityfile ~/a b\n", home: home).keyFile == home.path + "/a b")
    let token = parse("identityfile ~/.ssh/k_%h\n", home: home)
    #expect(token.keyFile == nil)
    #expect(token.notes.count == 1)
}

@Test func proxyCommandIsNoted() {
    let h = parse("proxycommand nc -x a:1 %h %p\n")
    #expect(h.proxy == nil)
    #expect(h.notes.count == 1)
    #expect(h.notes.first?.contains("ProxyCommand") == true)
}

@Test func loadResolvesRealConfig() async throws {
    let p = try await load("Host web\n  HostName 10.0.0.5\n  Port 2222\nHost *\n  User star\n")
    let h = try #require(p.hosts.first)
    #expect(p.hosts.count == 1)
    #expect(h.label == "web" && h.address == "10.0.0.5" && h.port == 2222 && h.username == "star")
}

@Test func chainsFlatten() async throws {
    let p = try await load("""
        Host a
          ProxyJump b
        Host b
          ProxyJump c
        Host c
          User cc
        Host x
          ProxyJump admin@bast:2200,b2
        Host loop
          ProxyJump loop
        Host p
          ProxyJump q
        Host q
          ProxyJump p
        """)
    func labels(_ name: String) throws -> [String] {
        try #require(p.hosts.first { $0.label == name }).jumps.map { id in p.hosts.first { $0.id == id }?.label ?? "?" }
    }
    #expect(try labels("a") == ["c", "b"])
    #expect(try labels("x") == ["admin@bast:2200", "b2"])
    #expect(try labels("p") == ["q"])
    #expect(try labels("q") == ["p"])
    #expect(p.skipped == [SkippedImport(name: "loop", reason: "jumphost loop via loop")])
    let bast = try #require(p.hosts.first { $0.label == "admin@bast:2200" })
    #expect(bast.address == "bast" && bast.username == "admin" && bast.port == 2200)
}

@Test func brokenConfigThrows() async throws {
    let error = await #expect(throws: ToolError.self) { try await load("Host a\nPort abc\n") }
    #expect(error?.message.contains("Bad port") == true)
}
