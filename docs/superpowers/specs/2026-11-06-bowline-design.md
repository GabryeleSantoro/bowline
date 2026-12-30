# Bowline — a native macOS Termius-class SSH client

Date: 2026-11-06 · Status: draft for review · Feature source: `docs/research/2026-11-06-termius-feature-study.md`

## 1. Intent

Build a native macOS SSH client with feature parity with Termius desktop (the full list is in the study). It should feel like a Mac app: fast, small, keyboard-driven, and with no Electron. The vault (hosts, groups, keys, identities, snippets, forwards, known hosts) is the product. The terminal, SFTP, workspaces and AI are surfaces on top of it.

"Bowline" (renamed from the working name "Bastion" on 2026-11-06, which collides with OVHcloud's open-source SSH gateway "The Bastion" and with Azure Bastion). The name, icon and copy are original. Nothing is copied from Termius branding.

## 2. Goals, non-goals, anti-goals

**Goals**
- Every user-facing Termius desktop feature in the study has an equivalent or a deliberate, documented replacement (§5 matrix).
- Everything is free and local-first. There are no plans or paywalls, and no account is needed to use the app.
- Secrets are encrypted at rest. Private keys never touch disk in plaintext.
- Every milestone ships a usable app.

**Non-goals (v1)**
- Accounts, billing, plans, trials, the Termius "SSH ID" hosted service (sshid.io), MultiKey (sunset by Termius 2026-10-15), SOC2/Vanta/Ansible/"API bridge" integrations, enterprise SAML SSO.
- iOS/Android/Windows/Linux. Mac App Store distribution (the sandbox forbids spawning `ssh`; Termius has the same limit for its local terminal).

**Anti-goals (failure even if it "works")**
- A plaintext secret on disk, in logs, in argv, or in a child-process environment.
- Silently accepting changed host keys.
- An Electron/web-view terminal, or a UI that ignores standard macOS shortcuts.
- Losing vault data on a crash, a failed decrypt, or a sync conflict.

## 3. Key decisions

| # | Decision | Why |
|---|---|---|
| D1 | **Swift 6 + SwiftUI (AppKit where needed), macOS 15+**, built as a SwiftPM package (`BowlineCore` library + `Bowline` executable), with an `.app` bundled by script | Native. `@Observable` needs macOS 14; SwiftUI search focus needs 15. SwiftPM avoids a hand-maintained `.xcodeproj` |
| D2 | **Terminal emulator: SwiftTerm, pinned `exact: "1.99.1"`** | Mature, MIT, actively maintained (xterm, 256/truecolor, mouse, OSC 52, sixel/kitty graphics, Option-as-Meta, search, minimum contrast). Upgrade path: libghostty, which Termius iOS adopted in Oct 2026 |
| D3 | **Transport: orchestrate the system OpenSSH (`/usr/bin/ssh`, 10.3p1) in a PTY instead of embedding an SSH library** | One binary already gives us every key type, certificates, sk keys, ProxyJump chains, agent/X11 forwarding, -L/-R/-D, known_hosts, keyboard-interactive/2FA, ControlMaster reuse, and mlkem768x25519 post-quantum KEX by default. Embedding libssh2 (Termius's choice) means re-implementing all of that |
| D4 | **A generated per-session `ssh_config` (`ssh -F <file>`)**. Every host and jump hop becomes a `Host bowline-<uuid>` block. The user's `~/.ssh/config` is not read (it can be imported instead) | Deterministic, testable with `ssh -G`. Jump hops carry their own users and ports |
| D5 | **The askpass broker handles all prompts.** `SSH_ASKPASS=<our binary>`, `SSH_ASKPASS_REQUIRE=force`. The binary in askpass mode relays the prompt over a 0700 unix socket to the app, carrying a per-session token. The app auto-answers (stored password or passphrase) or shows a native dialog (host-key confirm, 2FA code, unknown prompt) | Secrets never sit in argv or env. This gives a native host-key UX and supports 2FA |
| D6 | **Private agent.** At launch the app spawns `ssh-agent -D -a ~/.bowline/run/agent.sock`. Vault keys are loaded with `ssh-add -` over stdin (verified working, including passphrases via askpass). Sessions use `IdentityAgent <sock>` + `IdentityFile <key>.pub` + `IdentitiesOnly yes` | Private keys never touch disk. Agent forwarding forwards *our* agent (Termius parity). Avoids "too many auth failures" |
| D7 | **ControlMaster per session** (`ControlPath ~/.bowline/run/cm/%C`, `ControlPersist 60`) | SFTP, autocomplete probes, Detect OS and port forwards reuse the authenticated connection with no second login |
| D8 | **Vault = one Codable JSON document, sealed with ChaChaPoly**. The 256-bit key lives in the login Keychain. Secrets live *inside* the sealed document. Writes are atomic, and a `.bak` of the previous version is kept | One store, one crypto path, trivially syncable later. Ceiling: whole-file writes; split per record in M12 |
| D9 | **SFTP = our own SFTP v3 client speaking over `ssh -s … sftp` pipes**, reusing the ControlMaster | No libssh. Testable offline against the local `/usr/libexec/sftp-server`. Same approach as sshfs |
| D10 | **Sync = E2E-encrypted per-record files in a user-chosen folder** (iCloud Drive by default; Dropbox/Syncthing work too). The vault key is wrapped by a key derived from an encryption password (PBKDF2-HMAC-SHA256, 600k iterations, via CommonCrypto). Teams = CloudKit shared zones with vault keys wrapped to member X25519 keys | No backend to run. Mirrors Termius's E2E model. Ceiling: PBKDF2 rather than Argon2id (no Argon2 in CryptoKit) |
| D11 | **AI = Claude API with the user's own API key** (default model `claude-haiku-5-5` for command generation; `claude-sonnet-5-5` selectable). Only the natural-language request plus OS/shell/cwd is sent. Terminal contents are sent only on explicit opt-in | No server of our own. Privacy by default. The implementer loads the `claude-api` skill at M9 |
| D12 | **One external dependency (SwiftTerm).** Everything else uses Apple frameworks (CryptoKit, Security, LocalAuthentication, Network, CloudKit) or OpenSSH binaries. Optional external binaries are detected, never bundled: `mosh`, Homebrew `ssh` (FIDO2 middleware), `puttygen`, XQuartz | Small attack surface, no license entanglement (mosh is GPL) |

## 4. Architecture

```
Bowline.app (one process, SwiftUI)
 ├─ AppModel (@Observable): vault, tabs/sessions, selection, prompts
 ├─ BowlineCore (pure, unit-tested)
 │    Vault/      models, inheritance resolver, VaultStore (sealed JSON), Keychain
 │    SSH/        SSHConfigRenderer, LaunchSpec (argv+env), RuntimePaths
 │    Askpass/    UnixSocket, PromptClassifier, broker protocol
 │    SFTP/       SFTP v3 packet codec + client (M5)
 │    Import/     ssh_config, known_hosts, CSV, PuTTY, MobaXterm, SecureCRT (M10)
 │    Telnet/     IAC negotiation state machine (M4)
 ├─ children: ssh (PTY, per session) · ssh-agent (1) · ssh -N (per forward)
 │            ssh -s sftp (per SFTP pane) · mosh (optional) · Bowline --askpass
 └─ files: ~/Library/Application Support/Bowline/{vault.sealed, vault.sealed.bak,
           known_hosts, keys/*.pub, logs/}  ·  ~/.bowline/run/{agent.sock,
           askpass.sock, cm/, sessions/*.conf}   (all 0700/0600)
```

Runtime sockets live under `~/.bowline/run`. Unix socket paths are limited to 104 bytes, and `Application Support` paths plus the 40-char `%C` overflow that limit. `RuntimePaths` asserts the limit and falls back to `/tmp/bowline-<uid>` (mode 0700).

**Prompt flow:** ssh needs input → it execs `Bowline` (askpass mode, detected by `BOWLINE_ASKPASS_SOCK` in env) → askpass connects to the socket and sends `{"token","prompt"}` → the broker classifies the prompt (`password(user@host)`, `passphrase`, `hostKeyConfirm`, `other`) → it auto-answers once from the vault or shows a dialog → askpass prints the answer on stdout (exit 0), or exits 1 on cancel.

**Settings inheritance:** `Host` and `HostGroup` each carry an all-optional `ConnectionSettings`. Each field resolves to the nearest non-nil value walking host → group → parent group…, then falls back to a built-in default. If the effective identity is set, it fills username, password and key where they are still nil. In the editor, picking an identity clears that level's username, password and key (Termius behaviour).

## 5. Feature parity matrix

M = milestone (§7). ✚ = something we add beyond Termius. ⇄ = deliberate replacement.

### Vault & organisation
| Termius feature | Bowline approach | M |
|---|---|---|
| Hosts: label, address, port, username, password, tags, group | `Host` model + editor form (auto-save) | 1 |
| Nested groups with per-parameter inheritance | `HostGroup.parentID` + resolver | 1 |
| Group Quick Connect (tab per host) | Context-menu action | 1 |
| Tags with AND filter, tag delete | Tag filter chips; delete removes the tag from all hosts | 1 |
| Search hosts | Live filter on label/address/tags/username | 1 |
| Host context menu: connect, edit, duplicate, copy SSH link, remove | Same. "SSH link" ⇄ copy `ssh user@host -p N` command plus `ssh://` URL | 1 |
| Multi-select, drag hosts into groups | `List(selection:)` + `.draggable/.dropDestination` | 1 |
| Enter connects selected host/group | `.onKeyPress(.return)` | 1 |
| Detect OS icon | After connect, run `cat /etc/os-release; uname -s` over ControlMaster and map to an SF Symbol / bundled glyph | 4 |
| Identities (reusable username + credential) | `Identity` model, Keychain screen | 2 |
| Snippets + packages | `Snippet`, `SnippetPackage` | 7 |
| Known hosts screen, import, convert to host | Parse/edit our `known_hosts` file. "Import from ~/.ssh/known_hosts". "New host from entry" | 2 |
| Multiple vaults (local/personal/team), vault filter, move/copy between vaults | `Vault` container, `vaultID` on every entity. A local vault is never synced | 12 |

### Keychain & auth
| Termius feature | Bowline approach | M |
|---|---|---|
| Generate Ed25519/ECDSA/RSA (+passphrase, save passphrase) | `ssh-keygen -t … -N … -f <tmpdir 0700>`, read, store in vault, shred tmp | 2 |
| ML-DSA keys | ⇄ Not supported by Apple OpenSSH 10.3 (`ssh -Q key` has no mldsa). Offered when the detected `ssh` lists it | 2 |
| Import key: paste / file / drag-drop | Validate with `ssh-keygen -y -f /dev/stdin` (derives the pubkey; asks for the passphrase via askpass) | 2 |
| Import PuTTY .ppk v2/v3 | Unencrypted PPK v2/v3 converted natively. An encrypted one is refused with the `puttygen` command that converts it | 10 |
| Export key to host (`authorized_keys`, custom path/filename), then attach | Over ControlMaster: `mkdir -p ~/.ssh && chmod 700 … && cat >> <path>` with the pubkey on stdin, then set `keyID` on the host | 2 |
| OpenSSH certificates attached to a key | Store the cert. Load with `ssh-add` from a 0700 tmpdir containing `k` + `k-cert.pub`, shredded immediately | 2 |
| Password, key, keyboard-interactive, 2FA, empty password | Askpass broker (D5) | 1 |
| Choose auth method at connect if none set | ssh's default methods + broker dialog | 1 |
| FIDO2 (ed25519-sk/ecdsa-sk, user presence, PIN, resident import) | Needs `ssh` built with FIDO middleware: detect Homebrew `openssh` and use it for sk keys (`ssh-keygen -t ed25519-sk -O no-touch-required / -O verify-required`, `-K` resident import). Otherwise show an install hint | 11 |
| Biometric keys (Secure Enclave, Touch ID) | ✚ Our own agent in Swift (agent protocol msgs 11/12/13/14) serves `SecureEnclave.P256` keys with Touch ID and proxies other requests to the private ssh-agent. Never exported | 11 |
| SSH ID / MultiKey | ⇄ Non-goal. Public-key export + "copy all public keys" covers provisioning | — |
| Agent forwarding (built-in agent) | `ForwardAgent yes` + D6 private agent | 4 |

### Connections
| Termius feature | Bowline approach | M |
|---|---|---|
| SSH sessions in tabs | SwiftTerm `LocalProcessTerminalView` running `ssh -F` | 1 |
| Local terminal (Cmd+L), shell path setting | Login shell (`$SHELL`, execName `-zsh`); path in Settings | 1 |
| Host chains (multi-hop, group-level) | `ProxyJump bowline-<hop1>,bowline-<hop2>`; every hop's block rendered with its own resolved settings | 4 |
| Proxy SOCKS5 / HTTP (+credentials) | `ProxyCommand /usr/bin/nc -X 5\|connect -x host:port %h %p`. Ceiling: macOS `nc` has no proxy-password support → for authenticated proxies, a built-in ✚ Swift relay (`Bowline --proxy` subcommand doing SOCKS5/HTTP CONNECT auth over stdio) | 4 |
| Environment variables | `SetEnv KEY=VALUE` (server must `AcceptEnv`; documented) | 4 |
| Startup snippet | Typed into the PTY after the first output (i.e. after login). Uses the snippet's text | 7 |
| Mosh (custom server command, port range) | Detect `mosh` (`/opt/homebrew/bin`, `/usr/local/bin`). Run `mosh --ssh="ssh -F <conf>" --server="<cmd>" bowline-<id>` | 4 |
| Telnet | ✚ Native NWConnection + Core IAC state machine (ECHO, SGA, NAWS, TTYPE) — macOS has no telnet binary | 4 |
| Serial (port, baud, data/stop bits, parity, flow control; Cmd+Opt+S) | POSIX `termios` on `/dev/cu.*`. Introduces the `TerminalTransport` protocol (the second non-PTY transport after Telnet) | 4 |
| Auto-reconnect + reconnect prompt | On exit ≠ 0 or 255 with network loss: overlay "Disconnected — Reconnect (⏎)" and an optional auto-retry with backoff (1, 2, 4… 30 s) | 1 (manual) / 4 (auto) |
| Keep-alive | `ServerAliveInterval 30`, `ServerAliveCountMax 3` default; per-host override | 4 |
| Post-quantum KEX toggle | On by default (OpenSSH 10.3 default). Toggle off renders `KexAlgorithms -mlkem768x25519-sha256,sntrup761x25519-sha512` | 4 |
| Verbose connection log | "Connection log" panel. Re-runs with `-v` / `LogLevel DEBUG1` piped to a file | 4 |
| X11 forwarding | ✚ `ForwardX11 yes` when XQuartz (`/opt/X11`) is present | 4 |
| Charsets / emulation types (xterm, linux, vt100) | `TERM` per host (xterm-256color default). Charset ⇄ UTF-8 only, with a documented ceiling (SwiftTerm is UTF-8). Legacy codepages via `luit` if installed | 4 |

### Terminal
| Termius feature | Bowline approach | M |
|---|---|---|
| Themes (40+), follow OS | Bundled JSON palettes under permissive licences (Dracula, Nord, Gruvbox, Catppuccin ×4, Tokyo Night, Solarized, One Dark/Light, Rosé Pine ×3, Kanagawa ×3, Everforest, Flexoki, Ayu ×3, Monokai, Material…). Separate light/dark choice. ✚ Import `.itermcolors` | 3 |
| Per-host/group theme & font size | `ConnectionSettings.themeName/fontSize` (inherited) | 3 |
| Fonts (Nerd Fonts), size, zoom (Cmd +/−/0) | Picker of installed fixed-pitch fonts (default SF Mono). Nerd Fonts if installed | 3 |
| Tabs: reorder, rename, middle-click close, new window | Custom tab bar. Drag reorder, double-click rename, middle-click close, "Move to new window" | 3 |
| Split view ≤16, custom layout, resize, rearrange, pop out | `PaneLayout` tree (indirect enum), split H/V (Cmd+D / Cmd+Shift+D), drag dividers, drag panes | 3 |
| Broadcast input (Cmd+B), incl. hotkeys | Mirrors the focused pane's outgoing bytes to all panes in the tab | 3 |
| Find in terminal | SwiftTerm search, Cmd+F bar, next/prev | 3 |
| Keyword highlighting (Error/Warning/Info…) | ✚ Configurable rules (regex → colour). Applied as a render-time overlay on visible rows | 3 |
| Cmd+click links, OSC 52, Option-as-Meta, scrollback, emoji | SwiftTerm built-ins + settings (scrollback default 10 000) | 3 |
| Command palette (Cmd+K), tab jump (Cmd+J), Cmd+1…9 | SwiftUI overlay with fuzzy match over hosts/tabs/snippets/actions | 3 |
| Customisable shortcuts | Settings → Shortcuts. Commands read `KeyEquivalent`s from settings | 3 |
| Side panel (Cmd+.): snippets, history, themes | Inspector (`.inspector`) with three tabs | 7 |
| Undocumented Termius behaviours | Decided in §6 | 3 |

### Productivity
| Termius feature | Bowline approach | M |
|---|---|---|
| Snippet PASTE / RUN, double-click to run | Side panel + palette | 7 |
| Run on multiple hosts (new workspace), save targets | Target picker → workspace with one pane per host; `savedTargetIDs` on the snippet | 7 |
| Run in all tabs | Sends to every live session | 7 |
| AI snippet generation (magic wand) | Claude API (D11) | 9 |
| Snippet variables (Termius lacks) | ✚ `{{name}}` placeholders → prompt sheet before run | 7 |
| Save history command as snippet | History list context action | 9 |
| Workspaces: create from recents, focus/split mode, templates (Cmd+S), status dots, pane switching (Cmd+Opt+arrows) | `Workspace` template = name + `PaneLayout` of host refs + titles. Status dots driven by output/bell/exit. Cwd restore via OSC 7 when the remote shell emits it (ceiling noted) | 8 |
| Session logs: record SSH/local/serial/telnet, one recent per host, bookmarks+comments, search, open in tab | Tap PTY output → chunked ChaChaPoly-sealed append log. Viewer replays bytes into a read-only SwiftTerm view (keeps colours), with search. Mosh not logged (parity) | 8 |
| Autocomplete (history, paths, options, snippets, passwords) + low-latency input field | ✚ "Command bar" under the terminal (Helium-equivalent): our own text field with suggestions from per-host history, snippets, remote paths (`ls -1p` over ControlMaster) and a curated options table; password fill when the broker sees a `sudo` prompt. Auto-hides on the alternate screen (vim/htop) | 9 |
| AI text-to-command (Down Arrow), editable before run | In the command bar: ↓ on an empty line → describe → generated command placed in the bar (never auto-run) | 9 |
| Disable autocomplete for day/session | Toggle with expiry | 9 |
| Shell history import | Parse `~/.zsh_history`, `~/.bash_history` | 9 |

### SFTP
| Termius feature | Bowline approach | M |
|---|---|---|
| Dual-pane (local/remote, any host per pane) | SFTP tab with two `FileBrowser` panes; local uses FileManager | 5 |
| Path bar, refresh, show hidden | Editable path field; Cmd+R; Cmd+Shift+. | 5 |
| Transfers via drag between panes / from Finder / "Copy to target" | `.draggable`/`.dropDestination` + `NSFilePromiseProvider` for drag to Finder | 5 |
| Transfers view: progress, conflicts (replace/keep both), errors | `TransferQueue` (2 concurrent). Conflict sheet: Replace / Keep Both / Skip / Apply to all | 5 |
| Open / Open with external app, upload on save, per-extension app memory | Download to temp → `NSWorkspace.open` → `DispatchSource` file watcher → "Upload changes?" banner. Associations in Settings → SFTP | 5 |
| Rename, chmod, new folder, delete (undocumented in Termius) | Context menu: Rename, Permissions sheet (rwx grid + octal), New Folder, Delete (with confirm) | 5 |
| ✚ Bookmarked remote paths | Per-host bookmark list | 5 |

### Port forwarding
| Termius feature | Bowline approach | M |
|---|---|---|
| Local / Remote / Dynamic rules with wizard or form | `PortForward` model; single form with a type picker | 6 |
| Start/stop (double-click), shows `ssh -L/-R/-D` equivalent | `ssh -F <conf> -N -o ExitOnForwardFailure=yes -L …` child process per rule; live status | 6 |
| Duplicate, multi-select | Context menu | 6 |
| ✚ Auto-start on launch, ✚ port-in-use precheck | `autoStart` flag; `bind()` test before launch | 6 |

### Sync, teams, cloud
| Termius feature | Bowline approach | M |
|---|---|---|
| E2E-encrypted personal vault sync across devices | D10 folder sync, per-record sealed files, last-writer-wins by `updatedAt`, tombstones | 12 |
| Encryption password, lost-password = unrecoverable | PBKDF2 → wrap the vault key. Explicit warning in the UI | 12 |
| "Sync keys and identities" toggle | Per-entity `syncExcluded`. Biometric keys are never synced | 12 |
| History & known-hosts sync | Included as record types | 12 |
| Team vaults, Can edit / Can view, invite | CloudKit shared zone per team vault. Vault key wrapped per member (X25519 + ChaChaPoly). Permission enforced by the CKShare role | 13 |
| Multiplayer terminal sharing (single controller, participants) | Host streams PTY output and accepts input from the controller. Transport: LAN Bonjour + TLS-PSK from the invite code; optional self-hostable WebSocket relay for remote peers. E2E with the invite key | 13 |
| Shared session logs | Logs as records in the team vault | 13 |
| AWS (EC2/Lightsail), DigitalOcean, Azure auto-synced groups | Native REST (AWS SigV4 via CryptoKit HMAC; DO bearer token; Azure client-credentials + ARM). Group refreshes on launch, manually, and every 15 min. Credentials stored in the vault, `syncExcluded` (parity) | 14 |
| 2FA, SSO, device management, SOC2 | ⇄ Non-goal (no accounts) | — |

### Import / export / security / app
| Termius feature | Bowline approach | M |
|---|---|---|
| Import ~/.ssh (config incl. Include, ProxyJump→chain, keys, known_hosts) | Parser + resolve each alias with `ssh -G` for exact semantics. ProxyCommand reported as skipped (parity). ✚ `Local/Remote/DynamicForward` → rules | 10 |
| Import CSV (template), PuTTY (.reg), MobaXterm (.mobaconf), SecureCRT (.xml) | One parser each, producing `ImportPreview` (checkbox list) → commit | 10 |
| Export | ✚ Export to `ssh_config` and CSV (Termius has none) | 10 |
| Biometric / password app lock, auto-lock | LocalAuthentication gate on launch and after N idle minutes; the vault key is dropped from memory while locked | 11 |
| Leaked-password check | Opt-in HIBP range API (k-anonymity, SHA-1 prefix) | 11 |
| Settings (Terminal, SFTP, Shortcuts, Logs, Vaults) | SwiftUI `Settings` scene (Cmd+,) | 1→ |
| App icon, signing, notarization, DMG | Script: bundle → `codesign --options runtime` → `notarytool` → `hdiutil` | 15 |

## 6. Decisions on behaviours Termius leaves undocumented

Keep-alive: 30 s × 3. Backspace sends DEL (`^?`), with a per-host `^H` option. Copy-on-select: off (setting). Right-click: context menu (Copy, Paste, Select All, Clear, Find). Bell: visual flash, plus a Dock bounce when the app is inactive (setting). Scrollback: 10 000 lines. Cursor: block/bar/underline + blink (setting). Ligatures: follow SwiftTerm capability, off by default. Connection reuse: ControlMaster (D7). SCP: not supported (parity). Paste guard: confirm before pasting more than 5 lines (setting).

## 7. Roadmap

Each milestone is a shippable app. A detailed task plan is written when its milestone starts (M1's plan exists now: `docs/superpowers/plans/2026-11-06-bowline-m1-foundation.md`).

| M | Name | Ships | Acceptance (headline) |
|---|---|---|---|
| 1 | Foundation | Package, sealed vault, hosts/groups/tags, inheritance, SSH + local terminal tabs, askpass broker (password, host-key dialog, 2FA), reconnect, Settings scene, `.app` bundle | Add a host with a password → connect → shell works. Host key prompt appears once and is then remembered. Vault survives a restart. Tampered vault file → error, file untouched |
| 2 | Keychain | Keys (generate/import/export-to-host), identities, certificates, private agent, known-hosts screen + import | A key-only host connects with no prompt. Private key never on disk (verified by `fs_usage` grep in a test script) |
| 3 | Terminal power | Themes, fonts, tabs mgmt, split panes ≤16, broadcast, find, palette, highlighting, shortcuts, §6 behaviours | Four panes broadcast `uname` together. Cmd+K finds a host and connects |
| 4 | Connection extras | Chains, proxies, agent fwd, env, keep-alive, auto-reconnect, Mosh, Telnet, Serial, X11, PQ toggle, conn log, Detect OS | Two-hop chain to the local test sshd works. Telnet IAC tests pass |
| 5 | SFTP | SFTP v3 client, dual pane, transfers, conflicts, edit-and-upload, chmod/rename/mkdir/delete, bookmarks | Client test suite passes against local `sftp-server`. 1 GB transfer with progress and cancel |
| 6 | Port forwarding | L/R/D rules, start/stop, status, duplicate, auto-start | `-L` rule to the test sshd forwards an HTTP request |
| 7 | Snippets | CRUD, packages, paste/run, multi-host, all tabs, startup snippet, variables, side panel | Snippet runs on 3 hosts in a new workspace |
| 8 | Workspaces & logs | Templates, focus/split, status dots, session logs with bookmarks, search, viewer | Restart restores the workspace layout. Log replay shows colours |
| 9 | Autocomplete & AI | Command bar, history, paths, snippets, password fill, AI command + snippet generation | ↓ "find files over 1GB" → editable command |
| 10 | Import/export | ~/.ssh, CSV, PuTTY, MobaXterm, SecureCRT; export ssh_config/CSV | Fixture files for each format import losslessly |
| 11 | Security | App lock, Secure Enclave keys via own agent, FIDO2 via Homebrew ssh, HIBP check | Touch ID-gated SE key authenticates to the test sshd |
| 12 | Sync & vaults | Multiple vaults, folder E2E sync, encryption password | Two app instances on separate data dirs converge; conflict test |
| 13 | Teams & multiplayer | CloudKit team vaults, permissions, terminal sharing | Viewer can't edit. Controller handoff works |
| 14 | Cloud integrations | AWS, DigitalOcean, Azure groups | Recorded-response tests for each API |
| 15 | Onboarding | Welcome flow shown once, before the main window is first used: import `~/.ssh` (M10) or add a first host, pick a theme, optional AI provider setup; every step skippable, reopenable from the Help menu | On an empty data dir the flow appears and ends with a host ready to connect. It never appears again after finishing or skipping, nor for an existing vault |
| 16 | Distribution | Icon, signing, notarization, DMG | Notarized DMG launches on a clean Mac |

Order rationale: M1–M3 make a daily-drivable client. M4–M7 reach Termius Starter parity. M8–M11 reach Pro parity. M12–M14 reach Team parity. M13 and M14 need an Apple Developer account (CloudKit) and are the most likely to be cut. M15 comes before M16 so the first public build greets new users, and after M10 because it reuses the `~/.ssh` import.

## 8. Testing strategy

- **Core unit tests** (swift-testing, `swift test`): models, inheritance, vault seal/open/tamper, config rendering, prompt classifier, socket round-trip, parsers, SFTP codec, Telnet IAC.
- **Offline integration** using real OpenSSH binaries with no network: `ssh -G -F <rendered>` to assert resolved options, `ssh-keygen`, an `ssh-agent` subshell, and the SFTP client against a `/usr/libexec/sftp-server` child.
- **End-to-end:** `scripts/test-sshd.sh` runs an unprivileged `/usr/sbin/sshd -D -p 2222` with throwaway host keys and pubkey auth (from M2). Used for chains, forwards and SFTP-over-ssh.
- **UI:** manual checklist per milestone plus a launch smoke test (the app starts and the vault opens).

## 9. Left to the builder

Visual design details (spacing, iconography within SF Symbols), exact copy, the bundled theme list beyond those named, and internal file splits inside the layout given by each milestone plan.
