import Foundation

public struct AskpassRequest: Codable, Sendable {
    public var token: String
    public var prompt: String

    public init(token: String, prompt: String) {
        self.token = token
        self.prompt = prompt
    }
}

public struct AskpassResponse: Codable, Sendable {
    /// `nil` = cancelled; askpass exits 1 and ssh aborts that prompt.
    public var answer: String?

    public init(answer: String?) {
        self.answer = answer
    }
}

public enum PromptKind: Equatable, Sendable {
    case password(user: String, host: String)
    case passphrase
    case hostKeyConfirm
    case other

    public static func classify(_ prompt: String) -> PromptKind {
        if prompt.contains("Are you sure you want to continue connecting") { return .hostKeyConfirm }
        let last = prompt.split(whereSeparator: \.isNewline).last.map(String.init) ?? prompt
        // ssh-add's retry ("Bad passphrase, try again…") deliberately falls through to `.other`.
        if last.hasPrefix("Enter passphrase") || last.hasPrefix("Enter same passphrase again") { return .passphrase }
        if let m = last.wholeMatch(of: /(.+)@(.+)'s password: */) {
            return .password(user: String(m.1), host: String(m.2))
        }
        if let m = last.wholeMatch(of: /\((.+)@(.+)\) [Pp]assword: */) {
            return .password(user: String(m.1), host: String(m.2))
        }
        return .other
    }
}

/// Decides which prompts the vault answers without asking. A stored password is sent once per hop of the chain;
/// if the server asks again it was wrong, so the retry goes to the user.
/// A key passphrase is sent to every `.passphrase` prompt: ssh-keygen asks twice when generating,
/// and ssh-add's retry after a wrong one has different text, classified `.other`.
public struct AutoAnswerPolicy: Sendable {
    let connection: ResolvedConnection?
    let passphrase: String?
    var usedPasswords: Set<Int> = []

    /// For ssh sessions: answers the password prompts of the host and its jump hops.
    public init(connection: ResolvedConnection) {
        self.connection = connection
        self.passphrase = nil
    }

    /// For ssh-keygen / ssh-add: answers key passphrase prompts only.
    public init(passphrase: String?) {
        self.connection = nil
        self.passphrase = passphrase
    }

    public mutating func autoAnswer(_ kind: PromptKind) -> String? {
        if kind == .passphrase { return passphrase }
        guard case let .password(user, host) = kind, let chain = connection?.chain,
              let i = Self.link(in: chain, user: user, host: host, skipping: usedPasswords),
              let password = chain[i].password else { return nil }
        usedPasswords.insert(i)
        return password
    }

    /// The first link of the chain (hops, then the host) that a `user@host` prompt can be for.
    public static func link(in chain: [ResolvedConnection], user: String, host: String, skipping: Set<Int> = []) -> Int? {
        chain.indices.first { i in
            let c = chain[i]
            let address = (try? SSHConfig.validAddress(c.address)) ?? c.address
            return !skipping.contains(i) && host.caseInsensitiveCompare(address) == .orderedSame
                && (c.username == nil || c.username == user)
        }
    }
}

/// Listens on a 0600 unix socket; each connection carries one request line and gets one response line.
public final class AskpassServer: @unchecked Sendable {
    private let path: String
    private let source: DispatchSourceRead

    public init(path: String, handler: @escaping @Sendable (AskpassRequest) async -> AskpassResponse) throws {
        self.path = path
        let fd = try UnixSocket.listen(path: path)
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .global())
        source.setEventHandler {
            let client = accept(fd, nil, nil)
            guard client >= 0 else { return }
            var timeout = timeval(tv_sec: 5, tv_usec: 0)
            setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            Task.detached {
                defer { close(client) }
                guard let line = try? UnixSocket.readLine(client),
                      let request = try? JSONDecoder().decode(AskpassRequest.self, from: line) else { return }
                let response = await handler(request)
                if let data = try? JSONEncoder().encode(response) {
                    try? UnixSocket.writeAll(client, data + Data("\n".utf8))
                }
            }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
    }

    public func stop() {
        source.cancel()
        unlink(path)
    }
}

public enum AskpassClient {
    public static func request(_ request: AskpassRequest, socketPath: String) throws -> AskpassResponse {
        let fd = try UnixSocket.connect(path: socketPath)
        defer { close(fd) }
        try UnixSocket.writeAll(fd, JSONEncoder().encode(request) + Data("\n".utf8))
        return try JSONDecoder().decode(AskpassResponse.self, from: UnixSocket.readLine(fd))
    }

    /// Entry point when ssh runs our binary as `SSH_ASKPASS`. Prints the answer and returns 0, or returns 1.
    public static func main(arguments: [String], environment: [String: String],
                            output: (String) -> Void = { print($0) }) -> Int32 {
        guard let socket = environment["BOWLINE_ASKPASS_SOCK"] else { return 1 }
        let prompt = arguments.dropFirst().joined(separator: " ")
        let token = environment["BOWLINE_ASKPASS_TOKEN"] ?? ""
        guard let answer = try? request(.init(token: token, prompt: prompt), socketPath: socket).answer else {
            return 1
        }
        output(answer)
        return 0
    }
}
