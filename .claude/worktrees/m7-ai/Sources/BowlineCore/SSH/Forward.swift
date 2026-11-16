import Foundation

extension PortForward {
    /// The ssh flag and its value, e.g. `["-L", "8080:localhost:80"]`. Addresses go through the same allow-list as
    /// `HostName`, so nothing in a rule can start with `-` or smuggle in another option.
    public func argument() throws -> [String] {
        func port(_ p: Int, _ field: String) throws -> String {
            guard (1...65535).contains(p) else { throw ConfigError.invalid(field: field) }
            return String(p)
        }
        func address(_ a: String, _ field: String) throws -> String {
            guard let host = try? SSHConfig.validAddress(a) else { throw ConfigError.invalid(field: field) }
            return host.contains(":") ? "[\(host)]" : host
        }
        let listen = try (bindAddress.map { try address($0, "bindAddress") + ":" } ?? "") + port(bindPort, "bindPort")
        switch kind {
        case .dynamic:
            return ["-D", listen]
        case .local, .remote:
            let target = try address(destinationHost, "destinationHost") + ":" + port(destinationPort, "destinationPort")
            return [kind == .local ? "-L" : "-R", listen + ":" + target]
        }
    }
}

public enum PortCheck {
    /// Whether ssh could listen on `address:port` now: a bind with SO_REUSEADDR, the way ssh binds its forwards.
    /// Only "address in use" counts as taken; any other failure is left for ssh to report.
    public static func isFree(address: String, port: Int) -> Bool {
        var hints = addrinfo()
        hints.ai_flags = AI_NUMERICSERV | AI_PASSIVE
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(address, String(port), &hints, &list) == 0, let list else { return true }
        defer { freeaddrinfo(list) }
        for ai in sequence(first: list, next: { $0.pointee.ai_next }) {
            let fd = socket(ai.pointee.ai_family, ai.pointee.ai_socktype, ai.pointee.ai_protocol)
            guard fd >= 0 else { continue }
            defer { close(fd) }
            var on: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))
            if bind(fd, ai.pointee.ai_addr, ai.pointee.ai_addrlen) != 0, errno == EADDRINUSE { return false }
        }
        return true
    }
}

/// When to retry a connection that ended with ssh's 255. One that was up for more than 10 s dropped, so the count
/// starts over; one that fails straight away (bad address, wrong password, port taken) is only retried while a retry
/// series is already running. Backoff 1, 2, 4 … 30 s, 8 tries.
public enum Reconnect {
    public static func delay(ranFor: TimeInterval, retries: inout Int) -> Int? {
        if ranFor > 10 { retries = 0 } else if retries == 0 || retries >= 8 { return nil }
        defer { retries += 1 }
        return min(1 << retries, 30)
    }
}
