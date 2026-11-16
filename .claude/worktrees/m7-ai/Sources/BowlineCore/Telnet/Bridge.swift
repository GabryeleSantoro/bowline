import Foundation

/// Line settings for `Bowline --serial`.
public struct SerialConfig: Codable, Equatable, Sendable {
    public enum Parity: String, CaseIterable, Codable, Sendable { case none, even, odd }
    public enum Flow: String, CaseIterable, Codable, Sendable { case none, hardware, software }

    public var path: String
    public var baud = 115_200
    public var dataBits = 8
    public var parity = Parity.none
    public var stopBits = 1
    public var flow = Flow.none

    public init(path: String) {
        self.path = path
    }

    public var arguments: [String] {
        ["--serial", path, "\(baud)", "\(dataBits)", parity.rawValue, "\(stopBits)", flow.rawValue]
    }

    /// The inverse of `arguments`, without the leading `--serial`.
    public init?(arguments a: [String]) {
        guard a.count == 6, a[0].hasPrefix("/dev/"), let baud = Int(a[1]), baud > 0, let bits = Int(a[2]), (5...8).contains(bits),
              let parity = Parity(rawValue: a[3]), let stop = Int(a[4]), [1, 2].contains(stop), let flow = Flow(rawValue: a[5]) else { return nil }
        (path, self.baud, dataBits, self.parity, stopBits, self.flow) = (a[0], baud, bits, parity, stop, flow)
    }

    public func apply(to t: inout termios) {
        cfmakeraw(&t)
        t.c_cflag &= ~tcflag_t(CSIZE | PARENB | PARODD | CSTOPB | CRTSCTS)
        t.c_cflag |= tcflag_t(CREAD | CLOCAL) | tcflag_t([5: CS5, 6: CS6, 7: CS7][dataBits] ?? CS8)
        if parity != .none { t.c_cflag |= tcflag_t(PARENB) }
        if parity == .odd { t.c_cflag |= tcflag_t(PARODD) }
        if stopBits == 2 { t.c_cflag |= tcflag_t(CSTOPB) }
        if flow == .hardware { t.c_cflag |= tcflag_t(CRTSCTS) }
        t.c_iflag &= ~tcflag_t(IXON | IXOFF | IXANY)
        if flow == .software { t.c_iflag |= tcflag_t(IXON | IXOFF) }
        cfsetspeed(&t, speed_t(baud))
    }

    /// Callout devices (`/dev/cu.*`): opening them doesn't wait for carrier detect.
    public static func ports() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: "/dev")) ?? [])
            .filter { $0.hasPrefix("cu.") }.sorted().map { "/dev/" + $0 }
    }
}

/// Telnet and serial sessions run as `Bowline --telnet <host> <port>` / `Bowline --serial …` inside the session's PTY,
/// relaying it to a socket or a serial device. So every transport is a child process, like ssh, and the terminal,
/// splits, broadcast and find work unchanged.
public enum Bridge {
    public static func main(_ args: [String]) -> Int32 {
        if args.count == 3, args[0] == "--telnet" { return telnet(host: args[1], port: args[2]) }
        if args.first == "--serial", let config = SerialConfig(arguments: Array(args.dropFirst())) { return serial(config) }
        say("usage: Bowline --telnet <host> <port> | --serial <device> <baud> <bits> <parity> <stop> <flow>")
        return 2
    }

    static func telnet(host: String, port: String) -> Int32 {
        say("Trying \(host)…")
        guard let fd = connect(host: host, port: port) else { return 1 }
        say("Connected to \(host).")
        var client = TelnetClient()
        let original = currentMode()
        var cooked: Bool?
        // NVT default: the terminal echoes and edits lines until the server says WILL ECHO.
        func syncMode() {
            guard cooked != !client.serverEchoes else { return }
            cooked = !client.serverEchoes
            var t = original
            if cooked! { t.c_lflag &= ~tcflag_t(ISIG) } else { cfmakeraw(&t) } // ⌃C goes to the server either way
            tcsetattr(0, TCSANOW, &t)
        }
        syncMode()
        let code = relay(fd, inbound: { bytes in
            let r = client.receive(bytes)
            send(fd, r.reply)
            syncMode()
            return r.output
        }, outbound: TelnetClient.encode, tick: {
            var w = winsize()
            if ioctl(0, TIOCGWINSZ, &w) == 0 { send(fd, client.resize(cols: w.ws_col, rows: w.ws_row)) }
        })
        say("\r\nConnection closed by foreign host.")
        return code
    }

    static func serial(_ config: SerialConfig) -> Int32 {
        let fd = open(config.path, O_RDWR | O_NOCTTY | O_NONBLOCK)
        guard fd >= 0 else {
            say("Cannot open \(config.path): \(String(cString: strerror(errno)))")
            return 1
        }
        _ = fcntl(fd, F_SETFL, 0)
        var t = termios()
        tcgetattr(fd, &t)
        config.apply(to: &t)
        guard tcsetattr(fd, TCSANOW, &t) == 0 else {
            say("Cannot configure \(config.path): \(String(cString: strerror(errno)))")
            return 1
        }
        say("Connected to \(config.path) at \(config.baud) baud. Close the tab to disconnect.")
        var raw = currentMode()
        cfmakeraw(&raw)
        tcsetattr(0, TCSANOW, &raw)
        let code = relay(fd, inbound: { $0 }, outbound: { $0 }, tick: {})
        say("\r\n\(config.path) closed.")
        return code
    }

    /// Copies stdin → `fd` and `fd` → stdout until `fd` closes (0) or fails (1). `tick` runs at least every 250 ms.
    static func relay(_ fd: Int32, inbound: ([UInt8]) -> [UInt8], outbound: ([UInt8]) -> [UInt8], tick: () -> Void) -> Int32 {
        var buffer = [UInt8](repeating: 0, count: 16_384)
        var fds = [pollfd(fd: 0, events: Int16(POLLIN), revents: 0), pollfd(fd: fd, events: Int16(POLLIN), revents: 0)]
        while true {
            tick()
            if poll(&fds, 2, 250) < 0 {
                if errno == EINTR { continue }
                return 1
            }
            if fds[1].revents != 0 {
                let n = read(fd, &buffer, buffer.count)
                if n <= 0 { return n == 0 ? 0 : 1 }
                send(1, inbound(Array(buffer[..<n])))
            }
            if fds[0].revents != 0 {
                let n = read(0, &buffer, buffer.count)
                if n < 0, errno != EINTR { return 1 }
                if n == 0, fds[0].revents & Int16(POLLHUP) != 0 { return 1 }
                if n > 0 { send(fd, outbound(Array(buffer[..<n]))) } // n == 0 alone: ⌃D on a cooked line
            }
        }
    }

    static func connect(host: String, port: String) -> Int32? {
        var hints = addrinfo(ai_flags: 0, ai_family: AF_UNSPEC, ai_socktype: SOCK_STREAM, ai_protocol: 0,
                             ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var list: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(host, port, &hints, &list)
        guard status == 0 else {
            say("Cannot resolve \(host): \(String(cString: gai_strerror(status)))")
            return nil
        }
        defer { freeaddrinfo(list) }
        var error = ECONNREFUSED
        for info in sequence(first: list!, next: { $0.pointee.ai_next }) {
            let fd = socket(info.pointee.ai_family, info.pointee.ai_socktype, info.pointee.ai_protocol)
            guard fd >= 0 else { continue }
            if Darwin.connect(fd, info.pointee.ai_addr, info.pointee.ai_addrlen) == 0 {
                var on: Int32 = 1
                setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                return fd
            }
            error = errno
            close(fd)
        }
        say("Cannot connect to \(host) port \(port): \(String(cString: strerror(error)))")
        return nil
    }

    private static func currentMode() -> termios {
        var t = termios()
        tcgetattr(0, &t)
        return t
    }

    private static func send(_ fd: Int32, _ bytes: [UInt8]) {
        if !bytes.isEmpty { try? UnixSocket.writeAll(fd, Data(bytes)) }
    }

    private static func say(_ text: String) {
        send(1, Array((text + "\r\n").utf8))
    }
}
