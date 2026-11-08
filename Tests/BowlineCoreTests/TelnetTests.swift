import Foundation
import Testing
@testable import BowlineCore

private let IAC: UInt8 = 255, DONT: UInt8 = 254, DO: UInt8 = 253, WONT: UInt8 = 252, WILL: UInt8 = 251, SB: UInt8 = 250, SE: UInt8 = 240

@Test func telnetPassesTextAndUnescapesIAC() {
    var t = TelnetClient()
    let r = t.receive(Array("hi".utf8) + [IAC, IAC, 13, 0, 13, 10])
    #expect(r.output == Array("hi".utf8) + [255, 13, 13, 10])
    #expect(r.reply.isEmpty)
}

@Test func telnetAcceptsEchoAndSGAOnceAndRefusesTheRest() {
    var t = TelnetClient()
    #expect(!t.serverEchoes)
    #expect(t.receive([IAC, WILL, 1, IAC, WILL, 3]).reply == [IAC, DO, 1, IAC, DO, 3])
    #expect(t.serverEchoes)
    #expect(t.receive([IAC, WILL, 1]).reply.isEmpty) // already on: no reply, so no loop
    #expect(t.receive([IAC, WILL, 42, IAC, DO, 42]).reply == [IAC, DONT, 42, IAC, WONT, 42])
    #expect(t.receive([IAC, WONT, 1]).reply == [IAC, DONT, 1])
    #expect(!t.serverEchoes)
    #expect(t.receive([IAC, WONT, 1]).reply.isEmpty)
}

@Test func telnetAnswersTerminalType() {
    var t = TelnetClient()
    #expect(t.receive([IAC, SB, 24, 1, IAC, SE]).reply.isEmpty) // not negotiated yet
    #expect(t.receive([IAC, DO, 24]).reply == [IAC, WILL, 24])
    #expect(t.receive([IAC, SB, 24, 1, IAC, SE]).reply == [IAC, SB, 24, 0] + Array("XTERM-256COLOR".utf8) + [IAC, SE])
    #expect(t.receive([IAC, DONT, 24]).reply == [IAC, WONT, 24])
}

@Test func telnetSendsWindowSizeOnceNegotiated() {
    var t = TelnetClient()
    #expect(t.resize(cols: 80, rows: 24).isEmpty)
    #expect(t.receive([IAC, DO, 31]).reply == [IAC, WILL, 31, IAC, SB, 31, 0, 80, 0, 24, IAC, SE])
    #expect(t.resize(cols: 80, rows: 24).isEmpty) // unchanged
    #expect(t.resize(cols: 255, rows: 300) == [IAC, SB, 31, 0, 255, 255, 1, 44, IAC, SE]) // 255 doubled
}

@Test func telnetHandlesCommandsSplitAcrossReads() {
    var t = TelnetClient()
    var output: [UInt8] = [], reply: [UInt8] = []
    for chunk in [[UInt8(65), IAC], [DO], [24, IAC, SB, 24], [1, IAC], [SE, 66, 13], [0, 67]] {
        let r = t.receive(chunk)
        output += r.output
        reply += r.reply
    }
    #expect(output == [65, 66, 13, 67])
    #expect(reply == [IAC, WILL, 24, IAC, SB, 24, 0] + Array("XTERM-256COLOR".utf8) + [IAC, SE])
}

@Test func telnetIgnoresOtherCommandsAndLongSubnegotiations() {
    var t = TelnetClient()
    let junk = [IAC, SB, 99] + [UInt8](repeating: 7, count: 1000) + [IAC, SE]
    let r = t.receive([IAC, 241, 65, IAC, 249] + junk + [66]) // NOP, GA
    #expect(r.output == [65, 66])
    #expect(r.reply.isEmpty)
}

@Test func telnetEncodesKeyboardInput() {
    #expect(TelnetClient.encode([97, 255, 13, 10]) == [97, 255, 255, 13, 0, 13, 10])
}

@Test func serialArgumentsRoundTripAndConfigureTheLine() throws {
    var c = SerialConfig(path: "/dev/cu.usbserial")
    (c.baud, c.dataBits, c.parity, c.stopBits, c.flow) = (9600, 7, .odd, 2, .hardware)
    #expect(c.arguments.first == "--serial")
    #expect(SerialConfig(arguments: Array(c.arguments.dropFirst())) == c)
    #expect(SerialConfig(arguments: ["/etc/passwd", "9600", "8", "none", "1", "none"]) == nil)
    #expect(SerialConfig(arguments: ["/dev/cu.x", "9600", "9", "none", "1", "none"]) == nil)

    var t = termios()
    c.apply(to: &t)
    #expect(t.c_cflag & tcflag_t(CSIZE) == tcflag_t(CS7))
    #expect(t.c_cflag & tcflag_t(PARENB | PARODD | CSTOPB | CLOCAL) == tcflag_t(PARENB | PARODD | CSTOPB | CLOCAL))
    #expect(t.c_cflag & tcflag_t(CRTSCTS) == tcflag_t(CRTSCTS))
    #expect(t.c_iflag & tcflag_t(IXON) == 0)
    #expect(cfgetospeed(&t) == 9600)
    c.flow = .software
    c.parity = .none
    c.apply(to: &t)
    #expect(t.c_cflag & tcflag_t(PARENB | CRTSCTS) == 0)
    #expect(t.c_iflag & tcflag_t(IXON | IXOFF) == tcflag_t(IXON | IXOFF))
}
