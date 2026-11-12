# Bowline M6 — Port forwarding

**Goal:** Local, Remote and Dynamic port-forwarding rules in the vault. Each rule can be started and stopped, shows its live status, and can be duplicated or set to start automatically.

**Spec:** `docs/superpowers/specs/2026-11-06-bowline-design.md` (M6 row of §7; §5 "Port forwarding" rows; D3, D7)

## What shipped

| Feature | Where |
|---|---|
| `PortForward` rules (local / remote / dynamic, bind address and port, destination, auto-start) in the sealed vault. Older vaults decode with no rules | `PortForward` · `VaultData.forwards` |
| The rule rendered as `-L` / `-R` / `-D`. Addresses go through the `HostName` allow-list, IPv6 gets brackets, and ports must be in 1–65535 | `PortForward.argument()` |
| One `ssh -F <conf> -N -o ExitOnForwardFailure=yes -o ControlPath=none -o LogLevel=VERBOSE <flag> <alias>` per started rule. It uses the same rendered config as terminals, so jump chains, proxies and the private agent apply | `Launch.forward` · `writeSessionConfig` |
| Live status from ssh's stderr: `Authenticated to …` means up; the last meaningful line is the failure reason | `ForwardProcess` · `ForwardRun.State` |
| Port-in-use precheck for Local and Dynamic rules: a bind with SO_REUSEADDR, the way ssh binds. A taken port fails at once and no ssh is spawned | `PortCheck.isFree` |
| Drops (exit 255 after being up more than 10 s, counted from sign-in, not launch) retry with the terminals' backoff (1, 2, 4 … 30 s, 8 tries), behind Settings → "Reconnect automatically". Failures before sign-in (wrong password, port taken) stay failed, and so does any attempt whose prompt you cancelled | `Reconnect.delay` (now shared with `TerminalSession`) · `forwardEnded` |
| Password, 2FA and passphrase prompts go to the broker, owned by the rule. The dialog title is "Forward · <rule>" | `handleAskpass` (forward owners) |
| Auto-start on launch. All rules stop on quit, and the quit alert counts them | `startAutoForwards` · `stopAllForwards` · `applicationShouldTerminate` |
| Vault sidebar → **Port Forwarding**, with a badge counting the rules that are on | `HostsView` · `ForwardsView` |
| Rows show the type, the `ssh -N -L … user@host` equivalent, a status dot, the failure reason or retry countdown, and Start/Stop | `ForwardRow` |
| Double-click toggles. The context menu has Start / Stop (works on a multi-selection), Edit…, Duplicate, Copy Command and Delete… | `ForwardsView.menu` / `toggle` |
| Editor with a type picker, host picker (any non-Telnet host), bind and destination fields with validation, auto-start, and a live command preview. Editing a running rule restarts it | `ForwardEditor` · `AppModel.upsert(_:)` |

## Deviations from the spec

1. **Each rule has its own connection (`ControlPath=none`) instead of reusing the terminals' ControlMaster (D7).** A forward added to a terminal's master can't be stopped alone without `ssh -O cancel` bookkeeping, and it dies when that terminal's connection ends. With its own connection, Stop kills only that ssh. The cost: a host with an unsaved password or 2FA asks again when the rule starts. Key hosts and saved passwords connect silently. Decided with the user on 2026-11-12.
2. **Auto-retry on drop**, which the spec doesn't mention. It reuses the terminals' rule and Settings toggle. Decided with the user on 2026-11-12.
3. **The precheck covers Local and Dynamic only.** A Remote rule's port lives on the server. There `ExitOnForwardFailure` ends ssh, and the row shows "remote port forwarding failed for listen port N".
4. **Deleting a host keeps its rules.** They show "The host was deleted" and start again once edited to point at another host. Rules are configuration you might not want to lose with a host.
5. **The status means signed in, not listening.** "Running" is set on `Authenticated to …`. ssh opens local listeners and asks for remote ones a moment later. A failure there ends ssh, and the row turns red.
6. **The command preview leaves out jump hops and the proxy**, like Copy SSH Command.
7. **Not built (add when asked):** palette entries and a host-menu "Forwards" submenu, Unix-socket forwards, a remote port of 0 (the server picks), a GatewayPorts UI, and importing `LocalForward`/`RemoteForward`/`DynamicForward` from `~/.ssh/config` (M10).

## Verification

- `swift test`: 112 tests. New tests in `ForwardTests`:
  - argument rendering (L/R/D, with and without a bind address, IPv6), and rejection of bad ports, empty, spaced or `-`-leading hosts, and bad brackets;
  - an old vault without `forwards` decodes; rules round-trip;
  - the launch spec's argv;
  - the port check sees a held port, with and without SO_REUSEADDR, and frees it on close;
  - the backoff sequence, and skipping a fast first failure.
- End-to-end against the throwaway sshd (`TestServer`, now shared, with `GatewayPorts clientspecified`):
  - **acceptance:** a `-L` rule carries an HTTP request (`curl` → in-test responder), and stopping it frees the port;
  - `-D` works as a SOCKS proxy (`curl --socks5-hostname`);
  - `-R` reaches this Mac;
  - a taken remote port ends ssh with 255 and "remote port forwarding failed".
- `swift build`: clean, no warnings. `scripts/bundle.sh debug` builds and signs the app.
- The app UI was not launched; it would open the real vault and Keychain.

### Manual checklist

1. Vault → Port Forwarding → New Rule → Local, a key-only host, port 8080 → `localhost:80` → Add Rule. Double-click → yellow then green. `curl localhost:8080` reaches the server's port 80.
2. Dynamic rule on port 1080 → `curl --socks5-hostname localhost:1080 https://example.com` works.
3. Remote rule 9000 → `localhost:3000` (run `python3 -m http.server 3000` on the Mac) → on the server, `curl localhost:9000` reaches the Mac.
4. With something already on port 8080 (`python3 -m http.server 8080`), start the Local rule → red "Port 8080 is already in use on this Mac." and no ssh in Activity Monitor.
5. A password host with no saved password → the dialog title reads "Forward · <rule>". Wait 15 s, then Cancel → red with ssh's reason, and no second dialog.
6. While a rule is green, kill its server-side process (`pkill -f "sshd.*<user>@notty"` or restart sshd) → "Connection lost. Retrying in …", then green again. With Settings → Reconnect off, it turns red instead.
7. Tick "Start when Bowline opens", then quit and relaunch → the rule goes green by itself (the bolt icon marks it).
8. Quit with a rule on → the alert says "1 port forward will stop."
9. Duplicate → "<name> copy". Select several → right-click → Stop 2 Rules / Delete… → confirmation. Copy Command → paste matches the row.
10. Edit a running rule's port → it restarts on the new port.
11. Delete the rule's host → the row says the host was deleted. Edit → pick another host → it starts.
