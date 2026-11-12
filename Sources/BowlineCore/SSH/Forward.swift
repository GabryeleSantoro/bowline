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
