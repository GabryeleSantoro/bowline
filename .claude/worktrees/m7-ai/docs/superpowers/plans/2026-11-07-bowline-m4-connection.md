# Bowline M4 — Connection Extras

**Goal:** jump chains, proxies, agent forwarding, auto-reconnect, Mosh, Telnet and Serial.

**Spec:** `docs/superpowers/specs/2026-11-06-bowline-design.md` (M4 row of §7; §5 "Connections" rows marked 4)

## What shipped

| Feature | Where |
|---|---|
| Jump chains (any number of hops, set on a host or a group, inherited) | `ConnectionSettings.jumpHostIDs` · `VaultData.resolve` · `SSHConfig.render` writes one `Host` block per hop plus `ProxyJump` |
| Hops sign in with their own user, port, password or key | `AutoAnswerPolicy` answers each hop's stored password once · `ensureKeysLoaded(for:)` loads every hop's key into the agent |
| SOCKS5 / SOCKS4 / HTTP proxy (`socks5://host:1080`) | `SSHConfig.proxyCommand` → `ProxyCommand /usr/bin/nc -X …`. With a chain it applies to the first hop |
| Agent forwarding | `ForwardAgent <Bowline's agent socket>`: forwards the private agent, never the user's own |
| Auto-reconnect with backoff (1, 2, 4 … 30 s, 8 tries), countdown in the overlay, Settings toggle | `TerminalSession.scheduleReconnect` |
| Mosh (Homebrew `mosh`, detected) | `Launch.mosh`: `mosh --ssh="/usr/bin/ssh -F <conf>"`, so it signs in through the askpass broker and agent |
| Telnet (ECHO, SGA, TTYPE, NAWS; line mode until the server echoes) | `TelnetClient` (core, tested) · `Bridge.telnet` |
| Serial (port, baud, data bits, parity, stop bits, RTS/CTS or XON/XOFF; ⌥⌘S) | `SerialConfig` · `Bridge.serial` · `SerialSheet` |
| Connection debug log | Host menu → Connect with Debug Log (`ssh -v`; the log prints in the terminal) |

## Deviations from the spec

1. **No `TerminalTransport` protocol.** Telnet and serial run as `Bowline --telnet <host> <port>` / `Bowline --serial …` inside the session's PTY (the same trick as askpass mode), relaying the PTY to a socket or a device. Every session is still a child process, so splits, broadcast, find, paste guard and reconnect work unchanged. Ceiling: one extra process per telnet/serial tab.
2. **Telnet line mode** uses the PTY's own line discipline (echo and line editing by the kernel) until the server says WILL ECHO, then switches to raw. Return is sent as CR NUL. BINARY, LINEMODE and the rest are refused.
3. **Proxies take no credentials.** macOS `nc` can't send a proxy password, so `user:pass@` is refused in the editor. The `Bowline --proxy` relay is the upgrade path.
4. **Mosh ignores chains and proxies** (mosh replaces the ProxyCommand), and has no custom server command or port range yet.
5. **Auto-reconnect** only retries an ssh session that exits 255 after running more than 10 s. A connection that fails straight away (bad address, wrong password) is left to the manual Reconnect button.
6. **Serial settings aren't saved** in the vault; the sheet remembers the last ones while the app runs. Baud rates come from a fixed list.
7. **Not built (add when asked):** environment variables (`SetEnv`, which servers drop unless they `AcceptEnv`), per-host keep-alive (the 30 s × 3 default stays), X11 forwarding, the post-quantum KEX toggle (ssh already falls back on servers without ML-KEM), Detect OS, `TERM`/charset per host.

## Verification

- `swift test` (92 tests): `TelnetTests` (negotiation, TTYPE, NAWS with 255 doubled, split reads, encoding, serial termios flags), `ChainTests` (inheritance, `[]` = direct, `ssh -G` on rendered chains and proxies, proxy rejection, per-hop password answers, mosh and `-v` launch specs).
- **Acceptance:** `twoHopChainReachesHost` signs in to a throwaway local sshd through two hops (three "Accepted publickey" lines in its log), with the key served by the private agent.
- Telnet bridge driven once against a fake telnetd: it answered DO ECHO/SGA, WILL TTYPE/NAWS, sent `XTERM-256COLOR` and the 132×40 window size, and sent Return as CR NUL.
- Serial bridge driven once against a PTY pair: the device was set to 7E2 at 9600 baud and bytes flowed both ways.
- Not run: Mosh (not installed here) and the app UI (no throwaway data dir in this run). Both compile; the Mosh launch spec is unit-tested.

### Manual checklist

1. Edit a host → Jump hosts → add a bastion → connect: one tab, the bastion's password prompt (if any) names the bastion, and "Save password" saves it to the bastion.
2. Set a group's jump host; a host in the group shows it as inherited; "Connect Directly" overrides it.
3. Proxy `socks5://127.0.0.1:1080` (e.g. `ssh -D 1080 somewhere`) → the host connects through it. `socks5://u:p@h` shows a red hint.
4. Agent forwarding on → `ssh-add -l` on the server lists the vault key.
5. Connect, then turn Wi-Fi off for ~2 minutes and back on → the overlay counts down and the session comes back.
6. Protocol Telnet → port defaults to 23 → a telnet server's login prompt appears; window resizes reach it.
7. ⌥⌘S → pick a USB serial adapter at 115200 → the device's console appears.
8. Host menu → Connect with Debug Log → `debug1:` lines in the terminal.
