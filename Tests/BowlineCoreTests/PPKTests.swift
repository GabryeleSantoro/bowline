import Foundation
import Testing
@testable import BowlineCore

// Throwaway keys, made for these tests with `puttygen --new-passphrase /dev/null` (0.85) as PPK v3 and v2.
private let fixtures: [(name: String, publicKey: String, ppk: String)] = [
    ("ed255193",
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIuXYeHVGLxMY3pob8r7Ijpi7ian/5YhjxG2AamQDHTB",
    """
    PuTTY-User-Key-File-3: ssh-ed25519
    Encryption: none
    Comment: test ed25519
    Public-Lines: 2
    AAAAC3NzaC1lZDI1NTE5AAAAIIuXYeHVGLxMY3pob8r7Ijpi7ian/5YhjxG2AamQ
    DHTB
    Private-Lines: 1
    AAAAICkercfJK2Ll0jCxelDXfEOzplSm69aT1yfOfsUNnL4k
    Private-MAC: 9eb99a1010d564fef21fd859c0e0c46f9b0797443a643805859c46a7d4d7f057
    """),
    ("ed255192",
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAuX2p8TH83lA1RrnB1aGSD/1VPKvY+bXElAV7wh0PVj",
    """
    PuTTY-User-Key-File-2: ssh-ed25519
    Encryption: none
    Comment: test ed25519
    Public-Lines: 2
    AAAAC3NzaC1lZDI1NTE5AAAAIAuX2p8TH83lA1RrnB1aGSD/1VPKvY+bXElAV7wh
    0PVj
    Private-Lines: 1
    AAAAIOL9pN0r0oVMgob53GNlIqaTOL+AGRXSvOioU6/dHs1k
    Private-MAC: 6122d6dd85701b4cffeeb578773c0395a43b3d8b
    """),
    ("rsa3",
    "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQCivzkTHHUAqFVDQqwMrLUJnyuLQqNXneqSqgroQ+TAHI5QgGCtvzHw2JFrNnq8DBQpsJ1B+U40CGF0c/i4mPVuKSLj438go8QdLdzwcENiAmNwEx298Enqu7ZKW1ihzKVPaFibpM0yGewJvWa4kQp6IqCtjtd2Ty+oUBW8M+5HCrOH3Z+mmWu8i5s2bxhhTWbaVmVU9sVQgJLhNV1yyh2OUIB0OhELB33JZ1ghH+56+hx4l+CYWtbVHfQZ+VcsXzEDOqQ1EopbxbqgTJVFnZ89lkAlA4RSmMKpuU0JMi+qvURKarX7P4PG3cIH0i9mJ50uV3sJhxeVBYU1n4OYmd0l",
    """
    PuTTY-User-Key-File-3: ssh-rsa
    Encryption: none
    Comment: test rsa
    Public-Lines: 6
    AAAAB3NzaC1yc2EAAAADAQABAAABAQCivzkTHHUAqFVDQqwMrLUJnyuLQqNXneqS
    qgroQ+TAHI5QgGCtvzHw2JFrNnq8DBQpsJ1B+U40CGF0c/i4mPVuKSLj438go8Qd
    LdzwcENiAmNwEx298Enqu7ZKW1ihzKVPaFibpM0yGewJvWa4kQp6IqCtjtd2Ty+o
    UBW8M+5HCrOH3Z+mmWu8i5s2bxhhTWbaVmVU9sVQgJLhNV1yyh2OUIB0OhELB33J
    Z1ghH+56+hx4l+CYWtbVHfQZ+VcsXzEDOqQ1EopbxbqgTJVFnZ89lkAlA4RSmMKp
    uU0JMi+qvURKarX7P4PG3cIH0i9mJ50uV3sJhxeVBYU1n4OYmd0l
    Private-Lines: 14
    AAABAD4k6KVci2zp2kzpq4rXc/WtmtH9ayPswAKq/ak9K58UCF/C9afCx04hVD3t
    OqaNsjFNKG9lxC/oN1ZhZksO1UDwYktEtml/P0apGaGSLJjDMrc8BXJey8rfTLdN
    9CUsYL9Wp+ce4d/MuC3r7cpyT97dVB+R2MJrcFZD5ljMN6NWXQasS6nwxXBJLmOD
    krzM2dx/nm7i3ArMlAZKLmbNVFA0+greE0Cy0ggPpdbQNrGUG+WP/pGItDck4Nw+
    IxGBo9TXxy8XZM+aNXaL8uGe1L+o83qwRhTs5RIa20GbznFyY6HkQAWnMTBlaeAk
    7V0wEeMZlpOT+W1DIga+U/GlRg0AAACBAOKElheN4k0cwS4eRYpEAeap10kZ/e5R
    jqR0h3R6W2/ja4YGtBTfEwuv2e8wQrHIWHwJsIkn+O9pN0jVuOyMhx+aZF9ykcz8
    geRzfBcIIXQtEiDlkOehgrcvMiag0eoU/FMVCgpQ2Zc1NrMLl0q0huDDwFOwEtJU
    +Ijt+mZ5WOzvAAAAgQC37dWj4NC9x0LVeMsKKsLybpN6e3e9qQTT2VPe6iy/EBrV
    3kO0g7SAjkHDBP7wYsUBsOWkXycYeYvuT7BEABvwZ0Ffv0uJI5L2leFTsu+bfrGc
    x/IwnLgIhbB5f9eu8vLXnFoIRtb+0BbDzQ1oFXdLYCvy82q0o8ZoRt0n19j/KwAA
    AIEAlo72EDUzrUmVPmIgw9bGfFMRyjps35bbtnabKzbLHeRY6HwJ7WbKu2cM5IbF
    EHeutQTdBPHtP+2GhadW+h/LQRgE+Q2Wm+U3zdPGb8Xap74dYQewXXbaH65khlqp
    6ODtXWG+zRmET6qlOpXZKDZ+6QZkrpdMWq8IdkwWWCH2C94=
    Private-MAC: 06c83ccc69d05372c8c68c698ae60b2a0c44df325f0beb25188b8fc369b78b2b
    """),
    ("rsa2",
    "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQCdWbIu5Mf9idcm7aDOS71+xFnpVNHPrReGWSChhKgWb12kGriCG2E1cjjltBWtnoQw84DlWgSv8sqPKbGwphH7eW75SqL2Z9/Mv1YZFINFLy/SumpvlXVHf4A3cjK9OEMdFxTSy+h4sOzVciKojo9QxhifZy1FDdKwXi+JdbP6sVXhwcAIz6jWYpt5uQ3hwWLe37GGgkvM04+Udb1Vzp1Ht5X1k7yZSm3r275WtUUOG2SIMXkBZzPPI20UGS3bk0Yleqzw0Im5K1QpjNjCFjQAqyMaA3RUEPRw2kZyjph21ASwgApW6hVkLWoomEO8g3SbrkknYsKzNz6A8qfNBPYJ",
    """
    PuTTY-User-Key-File-2: ssh-rsa
    Encryption: none
    Comment: test rsa
    Public-Lines: 6
    AAAAB3NzaC1yc2EAAAADAQABAAABAQCdWbIu5Mf9idcm7aDOS71+xFnpVNHPrReG
    WSChhKgWb12kGriCG2E1cjjltBWtnoQw84DlWgSv8sqPKbGwphH7eW75SqL2Z9/M
    v1YZFINFLy/SumpvlXVHf4A3cjK9OEMdFxTSy+h4sOzVciKojo9QxhifZy1FDdKw
    Xi+JdbP6sVXhwcAIz6jWYpt5uQ3hwWLe37GGgkvM04+Udb1Vzp1Ht5X1k7yZSm3r
    275WtUUOG2SIMXkBZzPPI20UGS3bk0Yleqzw0Im5K1QpjNjCFjQAqyMaA3RUEPRw
    2kZyjph21ASwgApW6hVkLWoomEO8g3SbrkknYsKzNz6A8qfNBPYJ
    Private-Lines: 14
    AAABAHAVQ3pp1xeAB3UgUaqBgyL4hL9Tfvy65IX7mOXU09LfU0mhCwsKq8zhZywg
    gkyhHLKt0YQOAka+4JDn9z3IngiOsID9LGXvChkTtiW5WeR/P0aRKV4AjYD3joJw
    YzosCIqBNYEOZLML/DfyzENbATVdVo69dR66QPkGrj/xStnoOCObxN0Yh9IwOQMA
    uOwTOYG7cLuooWnr/ideqqWDISQxXZg7sTdoIAduzPFe0wWv8ZZ6IOkjV7N3hTqo
    w8EX31yBQMKSPfgQHwXdxtiA4b4bhFNgZUzu3JFcaIp2HhYBOaRMV2PEL6Qq7SvA
    KWhhNfIrceo2V6MGo61FVARb5G0AAACBAM5+i5BU74KBqOp9jc+rforYZDQjU1/L
    g56C9WQE1qBAzLqdyHSdmNKloo+5prGkWSzA6uT7+oiKLYjXb7AEHCHEa4MLsR3B
    v7niFMa6yPN1DONjjExqfhssOlc+3EkZgwDdBuCiM8J3FdS+ASOHQQot1FdVr97w
    kUzO7k8KLvczAAAAgQDDEvko+vGDCqIxM03wfFqq8XrQD4Jx9zmwIfyUJTyWSrX2
    FvDuMktGyxuNE5AiQffrT2EqwLd1ON4Wi1f2M2XVL4KAu1uviUAZZ5J/l9yQdI6w
    YL6KTQQQe7Fx1m4VR4yxCMrVtF0Sq6rWkMyyNguzvs/cBHdix4syH/6U6Lft0wAA
    AIB0aPFvsrlg9jaKgZb8pHNUUlkHhj68MHN98ruHI6pRjeuY3v7CIa4kQguU6Dxj
    MmvhqTCqN7LHyt6loX1r+3BaNLs8bAd8oSc8EJIXjQmxhfe9Z+xSSCoUE8eu/k9n
    kz1NlKsVAf+NoFX1vT18u5J+v0jf9KA68B2cWA5laRtgpQ==
    Private-MAC: fd891a531de906d0d47c1717a4f2e05133c456c7
    """),
    ("ecdsa3",
    "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBD1Ptwx62i+0mM156q85NkVYWq9LncEiu6kDgda1zwtYkVuei6kM9EjxBY+AWQKwVGxJJ+8MKIrGZjZt0+amdkg=",
    """
    PuTTY-User-Key-File-3: ecdsa-sha2-nistp256
    Encryption: none
    Comment: test ecdsa
    Public-Lines: 3
    AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBD1Ptwx62i+0
    mM156q85NkVYWq9LncEiu6kDgda1zwtYkVuei6kM9EjxBY+AWQKwVGxJJ+8MKIrG
    ZjZt0+amdkg=
    Private-Lines: 1
    AAAAIQCB9DHSP1BTGHwxR1rahCYNV3Zyrb9UzV/7uULj6jD8Xg==
    Private-MAC: c46f2297d980c55777d19506863449d5af9f8ce392a57511f913b1d08d41ddc4
    """),
    ("ecdsa2",
    "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBGqmHsedUkT4tLbWdkh2iqch7oF298DFthQtGDh+tWQZpx6WHeURwFqgaVF0tA2fGVtPioG94LKX1ozI7JtTzyA=",
    """
    PuTTY-User-Key-File-2: ecdsa-sha2-nistp256
    Encryption: none
    Comment: test ecdsa
    Public-Lines: 3
    AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBGqmHsedUkT4
    tLbWdkh2iqch7oF298DFthQtGDh+tWQZpx6WHeURwFqgaVF0tA2fGVtPioG94LKX
    1ozI7JtTzyA=
    Private-Lines: 1
    AAAAIGZwUUV0rLv6vtklfWT/8E+Vi9GzSOHN5g16ZeM2Nr3c
    Private-MAC: 5b2bd4c7385c2435bf912a16d21975a098a1edba
    """),
]

private let encrypted = """
    PuTTY-User-Key-File-3: ssh-ed25519
    Encryption: aes256-cbc
    Comment: enc
    Public-Lines: 2
    AAAAC3NzaC1lZDI1NTE5AAAAINDJrI4i3QLX2bRyljNwfi7mFvLUTlPwO+S3SCTx
    TzC+
    Key-Derivation: Argon2id
    Argon2-Memory: 8192
    Argon2-Passes: 34
    Argon2-Parallelism: 1
    Argon2-Salt: c44336944eb3d49047dc8d302f864fcd
    Private-Lines: 1
    O8Ak6MfY5lBGo0Bup7J/DDlm9cIH8uRRcF2Cgd3yEaM18IL6xnBzKk2WHc94+kM9
    Private-MAC: c8c4c617a90dea4a5dd3a03e850b8cf63ec273100d1eb15f2dd0082369a665c2
    """

@Test(arguments: 0..<6)
func convertsKeys(_ i: Int) async throws {
    let f = fixtures[i]
    #expect(PPK.isPPK(f.ppk))
    let key = try PPK.openSSH(f.ppk)
    // ssh-add is the judge: it rejects a key whose halves don't match.
    #expect(try await KeyTool.publicKey(of: key, scratchSocket: shortSocket(), environment: askpass(nil)) == f.publicKey)
}

@Test func crlfPPKConverts() throws {
    let text = fixtures[0].ppk.replacingOccurrences(of: "\n", with: "\r\n") + "\r\n"
    #expect(PPK.isPPK(text))
    #expect(try PPK.openSSH(text).hasPrefix("-----BEGIN OPENSSH PRIVATE KEY-----"))
}

@Test func tamperedPPKCommentFailsMAC() {
    #expect(throws: ToolError.self) { try PPK.openSSH(fixtures[0].ppk.replacingOccurrences(of: "Comment: test", with: "Comment: tEst")) }
}

@Test func encryptedPPKExplainsPuttygen() {
    let error = #expect(throws: ToolError.self) { try PPK.openSSH(encrypted) }
    #expect(error?.message.contains("puttygen key.ppk -O private-openssh -o key") == true)
}

@Test(arguments: ["ssh-dss", "ssh-ed448"])
func unsupportedPPKTypeThrows(_ type: String) {
    let error = #expect(throws: ToolError.self) { try PPK.openSSH(fixtures[0].ppk.replacingOccurrences(of: "ssh-ed25519", with: type)) }
    #expect(error?.message.contains(type) == true)
}

@Test func truncatedPPKThrows() {
    for f in [fixtures[0], fixtures[5]] {
        for n in 0..<f.ppk.count {
            #expect(throws: ToolError.self) { try PPK.openSSH(String(f.ppk.prefix(n))) }
        }
    }
}

@Test func notAPPK() {
    #expect(!PPK.isPPK("-----BEGIN OPENSSH PRIVATE KEY-----"))
}
