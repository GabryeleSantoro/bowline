import Foundation

public enum SocketError: Error {
    case pathTooLong
    case sys(String, Int32)
    case lineTooLong
}

/// Minimal blocking unix-domain socket helpers (one JSON line per direction).
enum UnixSocket {
    static func address(_ path: String) throws -> sockaddr_un {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: addr.sun_path)
        guard bytes.count < capacity else { throw SocketError.pathTooLong }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        return addr
    }

    static func withSockaddr<T>(_ addr: inout sockaddr_un, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T {
        withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }

    static func listen(path: String) throws -> Int32 {
        var addr = try address(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SocketError.sys("socket", errno) }
        unlink(path)
        guard withSockaddr(&addr, { bind(fd, $0, $1) }) == 0 else {
            let e = errno; close(fd); throw SocketError.sys("bind", e)
        }
        chmod(path, 0o600)
        guard Darwin.listen(fd, 16) == 0 else {
            let e = errno; close(fd); throw SocketError.sys("listen", e)
        }
        return fd
    }

    static func connect(path: String) throws -> Int32 {
        var addr = try address(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SocketError.sys("socket", errno) }
        guard withSockaddr(&addr, { Darwin.connect(fd, $0, $1) }) == 0 else {
            let e = errno; close(fd); throw SocketError.sys("connect", e)
        }
        return fd
    }

    /// Reads up to (not including) the first newline.
    static func readLine(_ fd: Int32, limit: Int = 64 * 1024) throws -> Data {
        var data = Data()
        var byte: UInt8 = 0
        while true {
            let n = read(fd, &byte, 1)
            if n == 0 { return data }
            if n < 0 {
                if errno == EINTR { continue }
                throw SocketError.sys("read", errno)
            }
            if byte == UInt8(ascii: "\n") { return data }
            data.append(byte)
            if data.count > limit { throw SocketError.lineTooLong }
        }
    }

    static func writeAll(_ fd: Int32, _ data: Data) throws {
        try data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let n = write(fd, raw.baseAddress! + offset, raw.count - offset)
                if n < 0 {
                    if errno == EINTR { continue }
                    throw SocketError.sys("write", errno)
                }
                offset += n
            }
        }
    }
}
