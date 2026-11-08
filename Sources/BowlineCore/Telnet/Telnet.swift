import Foundation

/// The client side of telnet option negotiation (RFC 854/855): ECHO and SGA from the server, TTYPE and NAWS from us.
/// Everything else is refused. Replies are sent only when an option's state changes, so negotiation can't loop.
public struct TelnetClient: Sendable {
    public static let iac: UInt8 = 255
    static let dont: UInt8 = 254, `do`: UInt8 = 253, wont: UInt8 = 252, will: UInt8 = 251
    static let sb: UInt8 = 250, se: UInt8 = 240
    public static let echo: UInt8 = 1, sga: UInt8 = 3, ttype: UInt8 = 24, naws: UInt8 = 31

    public var terminalType = "XTERM-256COLOR"
    /// Options the server does (it said WILL, we said DO).
    public private(set) var remote: Set<UInt8> = []
    /// Options we do (it said DO, we said WILL).
    public private(set) var local: Set<UInt8> = []
    private var size: (cols: UInt16, rows: UInt16)?

    private enum State { case data, iac, option(UInt8), sub, subIAC }
    private var state = State.data
    private var sub: [UInt8] = []
    private var afterCR = false

    public init() {}

    /// While the server doesn't echo, the terminal should echo and edit lines itself (NVT default).
    public var serverEchoes: Bool { remote.contains(Self.echo) }

    /// Bytes from the server → text for the terminal, plus any reply for the server.
    public mutating func receive(_ bytes: some Sequence<UInt8>) -> (output: [UInt8], reply: [UInt8]) {
        var output: [UInt8] = [], reply: [UInt8] = []
        for b in bytes {
            switch state {
            case .data:
                if b == Self.iac { state = .iac; continue }
                if afterCR && b == 0 { afterCR = false; continue } // CR NUL is a bare CR
                afterCR = b == 13
                output.append(b)
            case .iac:
                switch b {
                case Self.iac: output.append(b); state = .data
                case Self.will, Self.wont, Self.do, Self.dont: state = .option(b)
                case Self.sb: sub = []; state = .sub
                default: state = .data // NOP, GA, and the rest carry nothing for us
                }
            case let .option(verb):
                reply += negotiate(verb, b)
                state = .data
            case .sub:
                if b == Self.iac { state = .subIAC } else if sub.count < 256 { sub.append(b) }
            case .subIAC:
                if b == Self.se {
                    reply += subnegotiation(sub)
                    state = .data
                } else {
                    if b == Self.iac, sub.count < 256 { sub.append(b) }
                    state = .sub
                }
            }
        }
        return (output, reply)
    }

    /// Keyboard bytes → wire bytes: IAC doubled, Return as CR NUL, a cooked-mode newline as CR LF.
    public static func encode(_ bytes: some Sequence<UInt8>) -> [UInt8] {
        var out: [UInt8] = []
        for b in bytes {
            switch b {
            case iac: out += [iac, iac]
            case 13: out += [13, 0]
            case 10: out += [13, 10]
            default: out.append(b)
            }
        }
        return out
    }

    /// The terminal's size; returns the NAWS update to send once the server asked for it.
    public mutating func resize(cols: UInt16, rows: UInt16) -> [UInt8] {
        if let size, size == (cols, rows) { return [] }
        size = (cols, rows)
        return local.contains(Self.naws) ? naws() : []
    }

    private mutating func negotiate(_ verb: UInt8, _ option: UInt8) -> [UInt8] {
        switch verb {
        case Self.do where [Self.ttype, Self.naws].contains(option):
            guard local.insert(option).inserted else { return [] }
            return [Self.iac, Self.will, option] + (option == Self.naws && size != nil ? naws() : [])
        case Self.do:
            return [Self.iac, Self.wont, option]
        case Self.dont:
            return local.remove(option) != nil ? [Self.iac, Self.wont, option] : []
        case Self.will where [Self.echo, Self.sga].contains(option):
            return remote.insert(option).inserted ? [Self.iac, Self.do, option] : []
        case Self.will:
            return [Self.iac, Self.dont, option]
        default: // WONT
            return remote.remove(option) != nil ? [Self.iac, Self.dont, option] : []
        }
    }

    /// TTYPE SEND → TTYPE IS <type>. Other subnegotiations are ignored.
    private func subnegotiation(_ data: [UInt8]) -> [UInt8] {
        guard data == [Self.ttype, 1], local.contains(Self.ttype) else { return [] }
        return [Self.iac, Self.sb, Self.ttype, 0] + Array(terminalType.utf8) + [Self.iac, Self.se]
    }

    private func naws() -> [UInt8] {
        guard let size else { return [] }
        let body = [UInt8(size.cols >> 8), UInt8(size.cols & 0xFF), UInt8(size.rows >> 8), UInt8(size.rows & 0xFF)]
        return [Self.iac, Self.sb, Self.naws] + body.flatMap { $0 == Self.iac ? [$0, $0] : [$0] } + [Self.iac, Self.se]
    }
}
