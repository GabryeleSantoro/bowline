# Termius — Feature Study

Date: 2026-11-06. Sources: Termius docs dump (`docs.termius.com/llms-full.txt`), desktop changelog (`docs.termius.com/changelog`, up to 10.4.0 / 2026-11-04), plans page (`termius.com/plans`). Items marked *(summary)* came from summarized sections, not verbatim text.

## 1. What Termius is

A cross-platform SSH client (desktop: Electron, currently Electron 43; iOS: native with a libghostty renderer since Oct 2026; Android). Its core idea: **a synced, end-to-end-encrypted vault of connection data** (hosts, groups, keys, identities, snippets, forwarding rules, known hosts). On top of it sits a modern terminal with autocomplete, AI, workspaces and team sharing. Transport uses libssh2 (patched; the changelog mentions a libssh2 CVE fix).

## 2. Plans (Nov 2026)

| Plan | Price (annual) | Adds |
|---|---|---|
| Starter | Free (commercial use OK) | Local vault, SSH/SFTP, AI autocomplete, port forwarding. Since 10.1.0 also proxy, agent forwarding, host chains, serial. Since 9.34.8: SSH certificates, env vars. FIDO2, broadcast, multi-host snippets are free too. |
| Pro | $10/mo | Personal cloud vault, sync across mobile+desktop, session logs, snippet automation, credential sync |
| Team | $20/seat/mo (min 2) | One team vault, real-time collaboration (multiplayer), shared session logs, consolidated billing, cloud integrations, 2FA enforcement |
| Business | $30/seat/mo | Multiple team vaults, granular vault access control, SAML SSO add-on |
| Enterprise | Custom | SAML SSO, SOC 2 Type II report, SLA, dedicated manager |

The comparison matrix has these rows: SSH/SFTP/Telnet/Mosh/Local terminal; port forwarding; agent forwarding; jump host/host chain; SOCKS & HTTP proxy; serial; SSH certificates; FIDO2; Touch ID/Face ID/biometric keys/PIN lock; group-level config; env vars; shell history; autocomplete; workspaces; snippets; snippet multi-execution; startup snippets; vaults (local/personal/team/multiple); sync; secure sharing; real-time collaboration; terminal multiplayer; session logs plus retention policy; log bookmarks; AWS/DigitalOcean/Azure; API bridge; Ansible; Vanta; 2FA; SAML SSO; SOC2; approved domains; support tiers.

## 3. Information architecture

Main window: horizontal tabs. Fixed tabs are **Vault** and **SFTP**, followed by one tab per connection or workspace. The Vault tab has a left nav:

- **Hosts** (groups + hosts, tag filter, search, vault filter)
- **Keychain** (keys, certificates, FIDO2, biometric keys, identities)
- **Port Forwarding**
- **Snippets** (+ packages)
- **Known Hosts**
- **Logs** (session logs)
- **Settings** (Account, Vaults, Logs, SSH ID, SFTP, Terminal, Shortcuts)

Other surfaces: **New Tab** (Cmd+T; search hosts, recent connections, create workspace), **Command palette** (Cmd+K; tabs and hosts), and the **terminal side panel** (Cmd+.: Snippets, History, Themes, autocomplete toggle).

## 4. Hosts

- Fields: Label, Address (IP/hostname), Port, Username, Password, Parent Group, Tags, Credentials (method picker "SSH ID, Key, Certificate, FIDO2"), "Credentials from" vault selector. An identity is picked through the Username field.
- "Show more" reveals Agent Forwarding, Host Chaining, Proxy, Mosh, "+ Add Telnet", Environment Variables (`KEY=VALUE`), and the Startup Command (snippet).
- OS icon via "Detect OS" (auto-detect over an exec channel). Icons include Rocky, Alma, Alpine, Amazon Linux…
- Desktop forms auto-save.
- Context menu: Connect, Connect via SFTP, Edit, Duplicate, Copy/share **SSH link**, Move to / Copy to vault, open in new workspace / add to open workspace (9.42.2), Remove.
- Multi-select. Drag hosts onto groups. Enter connects to the selected host or group.
- Per-host theme, font and font size (mobile Themes tab; on desktop through group/host inheritance).

## 5. Groups & tags

- Groups are labeled collections with a Parent Group (nestable). The Hosts view shows the current group plus its subgroups.
- **Per-parameter inheritance**: an unset host value resolves by walking up the parent groups. Host values override group values. Inheritable settings: protocols (SSH/Telnet/Mosh settings), credentials, startup snippet, host chain, proxy, env vars, terminal theme.
- **Quick Connect** on a group opens a tab per host.
- Tags: free-form with suggestions. The filter requires a host to carry ALL selected tags. Tags can be deleted from the Tags menu.

## 6. Keychain

- **Keys**: generate Ed25519, ECDSA, RSA, ML-DSA (post-quantum). Passphrase is optional, with a "Save passphrase" toggle. Import by paste, file, or drag-drop. PuTTY PPK (v3) is supported.
- **Export to host**: appends the public key to `authorized_keys` (custom location and filename allowed), then attaches the key to the host.
- **Certificates**: OpenSSH certificate + private key stored as one entry.
- **FIDO2**: ed25519-sk / ecdsa-sk. Options: "Require User Presence", "Require PIN code", passphrase. Keys are non-resident; resident keys can be imported. Requires OpenSSH 8.4+ on the server.
- **Biometric keys**: macOS Secure Enclave (Touch ID), Windows Hello (TPM), Android Keystore. Never synced or exported.
- **Identities**: Label + Username + (password | key | certificate | FIDO2). Reusable across hosts and groups. Must be in the same vault as the host.
- **SSH ID**: Termius-hosted handle (`sshid.io/<handle>`). It publishes per-device public keys (ECDSA-SK, ECDSA, ED25519, RSA) plus FIDO2 keys, provisioned with `curl https://sshid.io/<handle> >> authorized_keys`. It replaces **MultiKey**, which was sunset on 2026-10-15.

## 7. Known hosts

A vault entity storing remote host public keys (MITM protection). Synced. Importable from `~/.ssh/known_hosts`. A known host can be converted into a host. Fingerprints are SHA256 (MD5 was dropped in 9.32.2).

## 8. Connections

- **Auth**: password, key, certificate, FIDO2, biometric key, SSH ID, keyboard-interactive / 2FA (instructions can be copied), empty password. If no method is set, the app asks at connect time.
- **Host chaining** (jump hosts, multiple hops, settable on a group). `ProxyJump` from ssh_config is imported as a chain. `ProxyCommand` is not supported.
- **Proxy**: SOCKS5 or HTTP, with host, port, and credentials.
- **Agent forwarding** uses Termius's *built-in* agent (not the OS agent). The key used to authenticate gets added to it.
- **Mosh** (server needs 1.3.0+). The server command is customizable (default `mosh-server new -s -l LANG=en_US.UTF-8`, optional `-p from:to`). Mosh sessions are not logged.
- **Telnet** (plaintext warning), **Serial** (Cmd+Opt+S; baud, data bits, stop bits, parity, flow control), **Local terminal** (Cmd+L; shell path in Settings).
- **Auto-reconnect** (8.1.0), reconnect pop-up, reconnect in the tab menu.
- **Post-quantum KEX**: mlkem768x25519-sha256 (plus standalone mlkem512/768/1024), with the "Post-Quantum Key Exchange" toggle. ML-DSA user/host keys. Also legacy DH group16/18 and rsa-sha2 cert types.
- Verbose connection log. Charsets (including codepage 850). Terminal emulation types (xterm, Linux, VT100).

## 9. Port forwarding

Types **Local** (bind port → intermediate host → destination), **Remote** (server port → destination), **Dynamic** (local SOCKS port → host). Created with a wizard or a single form. Start/stop by double-click. Each rule shows the equivalent `ssh -L/-R/-D` command. Rules can be duplicated. Multi-select.

## 10. SFTP

- Desktop dual-pane tab. Local filesystem by default. Either pane can be any host.
- Path bar (type a path), click to refresh, "Show Hidden Files".
- Transfers: drag between panes or from Finder, plus "Copy to target directory". The Transfers view shows progress, conflicts (replace / keep both) and errors.
- Edit: double-click / "Open" / "Open with" downloads to temp. When the file is saved, the app asks to upload. Per-extension app associations live in Settings → SFTP.
- Rename/chmod/new folder/delete are not in the docs but exist in the app. SCP is not supported.

## 11. Snippets

- Name + script. Packages work like folders. AI magic wand generates a script from the description.
- Side panel: PASTE or RUN. Autocomplete suggests snippets.
- **Multi-host run**: pick targets → new workspace with a new connection per target. "Save targets" remembers the selection. "Run in all tabs" runs in existing sessions.
- **Startup snippet** per host or group.
- No variables (docs: "does not support variables yet").

## 12. Terminal

- 40+ bundled themes (Dracula, Nord, Monokai, Gruvbox, Catppuccin, Tokyo Night, Rosé Pine, Kanagawa, Everforest, Flexoki, Ayu, Material, Atom One, Solarized-like…). The theme can follow the OS.
- Nerd Font v3 fonts (JetBrains Mono, Fira Code, Meslo, Cascadia Code, Source Code Pro…). Font size, zoom.
- Tabs: reorder, rename, middle-click close, open in new window, drag files into the terminal.
- **Split view** up to 16 panes: custom horizontal/vertical layout, resize, rearrange, pop a pane out.
- **Broadcast input** (Cmd+B), including hotkeys and escape sequences.
- **Keyword highlighting** (Error/Warning/Info…), on by default.
- Cmd+click opens links. OSC 52 clipboard. Use Option as Meta. Search in terminal. Larger scrollback. Emoji.
- **Autocomplete ("Helium")**: suggestions from shell history, paths, command options, snippets, and stored passwords at prompts. A separate low-latency input field. Tab/Esc navigation. Can be disabled for the day or session. Needs shell integration (exec channels; server `MaxSessions` ≥ 2).
- **AI**: Down Arrow → describe the task → get a command (editable before running). AI snippet generation. Free with an account.
- **Command palette** Cmd+K, Cmd+J tab jump. Shortcuts are customizable (Settings → Shortcuts).

## 13. Workspaces

Two or more sessions grouped in one tab. **Focus mode** vs **Split view** (Cmd+Shift+M). Templates are saved with Cmd+S and capture connections, tab names, layout, order, working directory and running app. Status dots: green = unread output, yellow = input needed, red = error. Pane switching with Cmd+Opt+arrows. Workspaces can be created from recent connections or by dragging tabs onto each other.

## 14. Session logs

Local, serial, Telnet and SSH sessions are recorded automatically (Mosh is not). One "recent" log per host per member. **Bookmarks** keep a log indefinitely and can carry a comment. Logs support search, sorting, a vault filter, opening in a tab, and adding to a workspace. Logging can be enabled per vault (disabling deletes the logs). Hidden password input is not captured. There is no export.

## 15. Vaults, sync & encryption

- Vault types: Local (device only), Personal (synced), Team, custom team vaults. Each vault has its own key.
- Crypto: SRP6a login, Argon2id, libsodium (X25519, XSalsa20-Poly1305). The encryption password never leaves the device, and if it is lost the data is unrecoverable. Vault keys are encrypted to each member's public key.
- "Sync keys and identities" toggle. History sync. Move/Copy entities between vaults (credentials are either shared or "Personal vault" per member).
- Leaked-password check (HIBP k-anonymity).

## 16. Teams

Invite by email. Vault permissions "Can edit" / "Can view". Require 2FA. Ownership transfer. Activity reports. **Multiplayer**: live terminal sharing with one input controller at a time, a participant list, and split view. Enterprise SSO (SAML via WorkOS) is offered, and audit logging is claimed.

## 17. Import / export

Import: `~/.ssh` (config, known_hosts, keys), CSV (template; includes usernames/passwords since 9.36.1), PuTTY (registry / `.reg`), MobaXterm (`.mobaconf`), SecureCRT (`.xml`). No general export, only SSH links, public-key export, and SSH ID copy.

## 18. Cloud integrations (Team+)

AWS (EC2/Lightsail, read-only IAM key, region, public/private IP, tags), DigitalOcean (read-only token), Azure (tenant/client/secret, Reader role, public-IP VMs). Each integration creates a group that auto-updates as infrastructure changes.

## 19. Security & app settings

Biometric/PIN app lock, 2FA (TOTP), device list and remote sign-out, account deletion (30-day restore). Settings → Terminal: Autocomplete, Local Terminal Path, Post-Quantum KEX, Import shell history, Detect OS, Option as Meta, keyword highlighting, theme. Settings → SFTP: app associations. Settings → Shortcuts.

## 20. Documented gaps (Termius itself doesn't document)

Keep-alive, backspace mode, per-host charset UI, copy-on-select, bell, scrollback size, cursor shape, ligatures, X11, connection reuse, SFTP chmod/rename UI, a full macOS shortcut list. A clone should still decide each of these (see design doc §6).
