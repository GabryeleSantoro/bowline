<div align="center">

<img src="assets/logo.svg" width="128" alt="Bowline icon: a rope tied in a fixed loop around a terminal cursor">

# Bowline

**A native macOS SSH client with Termius-class features.**<br>
SwiftUI on top, the system OpenSSH underneath, SwiftTerm in between. No Electron.

![macOS 15+](https://img.shields.io/badge/macOS-15%2B-000000?logo=apple&logoColor=white)
![Swift 6.2](https://img.shields.io/badge/Swift-6.2-F05138?logo=swift&logoColor=white)
![Status: M9 Autocomplete & AI](https://img.shields.io/badge/status-M9%20Autocomplete%20%26%20AI-F2A93B)

[Quick start](#quick-start) · [How it works](#how-it-works) · [Roadmap](#roadmap) · [Design docs](#design-docs)

</div>

---

## Why Bowline

- **Native, not a web view.** A SwiftUI app with a SwiftTerm terminal that respects standard macOS shortcuts.
- **Real OpenSSH.** Bowline drives `/usr/bin/ssh` in a PTY, so key types, certificates, ProxyJump, ControlMaster and post-quantum key exchange all come from OpenSSH itself.
- **Secrets stay secret.** The vault is sealed with ChaChaPoly and its key lives in the Keychain. Passwords reach ssh through an askpass broker, never through argv, the environment or a plaintext file.
- **Free and local-first.** No account, no plans, no paywall. One external dependency: SwiftTerm.

## What works today

Milestone 1 (Foundation) is done:

- A sealed vault of hosts and groups, with tags, search, and settings inherited from parent groups
- SSH and local terminal tabs, reconnecting a dropped session, and connecting to every host in a group at once
- Native prompts: stored passwords are answered automatically, unknown host keys get a confirm dialog, and anything else (2FA codes, for example) gets an input dialog
- A Settings window and an ad-hoc signed `.app` bundle

Milestone 2 (Keychain) is done:

- SSH keys in the vault: generate Ed25519, ECDSA or RSA keys, import any key by paste, file or drag-and-drop, attach OpenSSH certificates, and export a public key to a host's `authorized_keys`
- A private `ssh-agent` per app run, so a host with a key connects with no prompt. ssh only ever sees the public key, and the agent exits with the app
- Identities (a reusable username with a password or key) that hosts and groups can pick
- A Known Hosts screen: review fingerprints, delete entries, import `~/.ssh/known_hosts`, and create a host from an entry

Milestone 3 (Terminal power) is done:

- Split panes, up to 16 per tab (⌘D, ⇧⌘D, ⌘] / ⌘[), and "Connect in Split View" for several hosts at once
- Broadcast input to every pane in a tab (⌘B), Ctrl keys and pastes included
- A command palette (⌘K) for hosts, tabs and actions, plus a tab jump (⌘J)
- Find in the terminal (⌘F, ⌘G)
- An appearance for the whole app (match macOS, always light or always dark), and 27 themes with separate light and dark picks and a command bar that matches the terminal, your own themes (Settings → Themes → New Theme…), a theme per host or group, any installed monospaced font, zoom (⌘+ / ⌘− / ⌘0)
- Tabs you can drag to reorder and rename, a right-click menu, cursor style, Option as Meta, and a confirm before pasting more than 5 lines
- Any menu shortcut can be rebound in System Settings → Keyboard → Keyboard Shortcuts → App Shortcuts

Milestone 4 (Connection extras) is done:

- Jump chains through any number of hosts, set per host or per group, each hop signing in with its own credentials
- SOCKS5, SOCKS4 and HTTP proxies, and agent forwarding of Bowline's private agent
- Automatic reconnect with backoff when a connection drops, plus a "Connect with Debug Log" (`ssh -v`) host action
- Mosh (when Homebrew's `mosh` is installed), Telnet, and serial ports (⌥⌘S)

Milestone 5 (SFTP) is done:

- An SFTP tab with two panes, each showing this Mac or any SSH host, reusing an open terminal's connection when there is one
- Transfers of files and whole folders by drag and drop (from Finder, to Finder, or between panes) or "Copy to", with progress, cancel, and Replace / Keep Both / Skip on name conflicts
- Open a remote file in any app and upload it again when you save. Open With… can remember an app per file extension (Settings → General)
- Rename, permissions, new folder, delete, hidden files (⇧⌘.), refresh (⌘R), and bookmarked folders per host

Milestone 6 (Port forwarding) is done:

- Local, Remote and Dynamic (SOCKS) rules under Vault → Port Forwarding, each running its own `ssh -N` through any SSH host (chains and proxies apply)
- Start and stop by double-click, a live status dot, ssh's reason when a rule fails, and the `ssh -L/-R/-D` command it amounts to
- A port-in-use check before starting, automatic retry when a connection drops, and rules that start when Bowline opens

Milestone 7 (AI agent) is done:

- An AI chat in each terminal (⇧⌘I, or the command bar's AI mode): it floats over its own pane, with its own conversation and mode, so several terminals can work at once. Uses any OpenAI-compatible model (OpenRouter, Ollama, LM Studio or a custom URL), with optional reasoning effort, temperature and max tokens, plus OpenRouter provider routing (preferred providers, ranking, no prompt storage). The API key lives only in the sealed vault
- The agent types commands into a real terminal pane (bash, zsh or sh; not fish) and reads the output back. Ask (approve each command), Safe (commands that only list or show system facts run alone; reading file contents, like any change, asks first, because the output of every command that runs goes to the model provider) and Full access modes; Stop sends Ctrl-C
- Read the [M7 notes](docs/superpowers/plans/2026-11-15-bowline-m7-ai-agent.md) before using Full access: it has no deny list by design

Milestone 8 (Workspaces & logs) is built; its manual check is still to run:

- Save a tab's split layout and hosts as a workspace (⌘S) and open it from the palette. Tabs open at quit come back on launch
- Dots for panes with new output, and zoom for one pane (⇧⌘↩)
- Session logs, off by default and encrypted with the vault key: replay, search and bookmarks (⇧⌘L)

Milestone 9 (Autocomplete & AI) is done:

- An optional command bar under the terminal (⌘;) that suggests from each host's history, your snippets, the usual options of 88 commands (after `sudo` too) and file paths, local or remote. It only knows what you type in the bar; the shell itself is left alone
- History is encrypted with the vault key and stays on this Mac. Import `~/.zsh_history` or `~/.bash_history`, or save a line as a snippet, from the History tab (⌘.)
- Press ↓ in the empty bar and describe what you want: the AI writes the command, and nothing runs until you press Return. The snippet editor can write a snippet the same way
- One click fills the host's saved password at a `sudo` prompt, for a `sudo` sent from the bar
- Read the [M9 notes](docs/superpowers/plans/2026-11-16-bowline-m9-command-bar.md) for the limits: bash, zsh and sh only, and remote paths need a live connection

Milestone 10 (Import/export) is built, with its manual check pending:

- Import hosts from `~/.ssh/config` (includes, jump chains, port forwards, the keys they use, known hosts), CSV, PuTTY (`.reg`), MobaXterm (`.mobaconf`, `.mxtsessions`) and SecureCRT (`.xml`): File → Import Hosts, then pick from a preview that shows what won't carry over
- Hosts you already have start unticked, so importing again doesn't double them
- Export every host as an SSH config or a CSV file, never with passwords or private keys
- Import PuTTY `.ppk` keys without a passphrase in Keychain → Import Key

## Quick start

> **Requirements:** macOS 15+ and Xcode 16+ (Swift 6.2+). SwiftPM fetches SwiftTerm; there is nothing else to install.

```sh
swift run Bowline                 # run from source

scripts/bundle.sh release         # → build/Bowline.app (ad-hoc signed)
open build/Bowline.app
```

> [!NOTE]
> Ad-hoc signed builds change signature on every rebuild, so macOS may ask once per build to let Bowline read its Keychain item. Choose **Always Allow**.

To re-render `assets/AppIcon.icns` from `assets/logo.svg`, run `scripts/icon.sh` (needs `brew install librsvg`).

**Versions** are annotated git tags. A finished milestone bumps the minor version (`v0.1.0` is M1, `v0.2.0` is M2, and so on); every smaller task bumps the patch (`v0.7.1`). `scripts/bundle.sh` stamps the latest tag and the commit count into the bundle, and **Bowline → About Bowline** shows them as `Version 0.3.0 (N)`. To cut a release: `git tag -a v0.4.0 -m "M4 · Connection extras"`, then rebuild.

## Testing

```sh
swift test                        # unit + offline integration (ssh -G, ssh-keygen/ssh-add/ssh-agent, key logins and -L/-R/-D forwards against a throwaway local sshd, SFTP against /usr/libexec/sftp-server)
scripts/e2e-askpass.sh            # real ssh → Bowline askpass → broker, against a throwaway local sshd
```

## How it works

Every session gets its own generated `ssh_config`, and ssh runs inside a PTY. When ssh needs an answer (a password, a host key confirmation, a 2FA code), it calls Bowline in askpass mode, which relays the prompt back to the running app.

```mermaid
sequenceDiagram
    participant App as Bowline.app
    participant SSH as /usr/bin/ssh (PTY)
    participant AP as Bowline (askpass mode)
    App->>SSH: ssh -F (per-session config)<br/>SSH_ASKPASS_REQUIRE=force
    SSH->>AP: prompt text
    AP->>App: prompt + session token over a 0700 unix socket
    App-->>AP: stored secret, or the answer from a native dialog
    AP-->>SSH: answer
```

| Module | Contents |
|---|---|
| `Sources/BowlineCore/Vault` | Models, inheritance resolver, sealed `VaultStore`, Keychain access, key generation and import |
| `Sources/BowlineCore/SSH` | `ssh_config` renderer, launch specs (argv + env), runtime paths, private agent, known_hosts editor, key export, port-forward rules and their `ssh -N` process |
| `Sources/BowlineCore/Askpass` | Unix socket, prompt classifier, auto-answer policy |
| `Sources/BowlineCore/Terminal` | `PaneLayout`, the split-pane tree |
| `Sources/BowlineCore/SFTP` | SFTP v3 client over `ssh -s sftp`, local and remote file volumes, the transfer engine |
| `Sources/BowlineCore/Telnet` | Telnet option negotiation, and the telnet/serial relay Bowline runs in a session's PTY (`Bowline --telnet`, `--serial`) |
| `Sources/Bowline` | The SwiftUI app: `AppModel`, terminal sessions, themes, views |

### Where things live

| Path | What |
|---|---|
| `~/Library/Application Support/Bowline/vault.sealed` | Vault (ChaChaPoly-sealed JSON), plus a `.bak` of the previous save. Holds hosts, groups, private keys, identities, passwords and port-forward rules |
| `~/Library/Application Support/Bowline/keys/` | Public halves only (`<uuid>.pub`, `<uuid>-cert.pub`), which session configs point at |
| `~/Library/Application Support/Bowline/known_hosts` | Host keys you trusted (Keychain → Known Hosts) |
| Keychain item `app.bowline` / `vault-key` | Vault encryption key |
| `$TMPDIR/Bowline-edit/` | Copies of remote files opened from the SFTP tab (macOS purges the temp folder) |
| `~/.bowline/run/` | Askpass socket, private `ssh-agent` socket (exits with the app), ControlMaster sockets, per-session ssh configs (all 0700/0600) |

## Roadmap

Each milestone ships a usable app. Acceptance criteria for each are in the [design spec](docs/superpowers/specs/2026-11-06-bowline-design.md#7-roadmap).

| | Milestone | Ships |
|:-:|---|---|
| ✅ | **M1 · Foundation** | Sealed vault, hosts and groups, SSH and local tabs, askpass broker |
| ✅ | **M2 · Keychain** | Keys, identities, certificates, private agent, known hosts |
| ✅ | **M3 · Terminal power** | Themes, split panes, broadcast input, find, command palette |
| ✅ | **M4 · Connection extras** | Jump chains, proxies, agent forwarding, Mosh, Telnet, Serial |
| ✅ | **M5 · SFTP** | Dual-pane SFTP client with transfers and edit-and-upload |
| ✅ | **M6 · Port forwarding** | Local, remote and dynamic rules with auto-start |
| ✅ | **M7 · AI agent & snippets** | An AI chat in each terminal, whose agent runs commands there (done). Snippet packages, multi-host runs and variables are still to come |
| ✅ | **M8 · Workspaces & logs** | Workspace templates and restore, activity dots, zoom pane, opt-in encrypted session logs with replay, search and bookmarks (GUI check pending) |
| ✅ | **M9 · Autocomplete & AI** | Command bar (⌘;) with history, snippet, option and path suggestions, AI text-to-command, snippet wand, sudo password fill |
| 🚧 | **M10 · Import/export** | Import from `~/.ssh`, CSV, PuTTY, MobaXterm and SecureCRT, `.ppk` keys, export to `ssh_config` and CSV (GUI check pending) |
| | M11 · Security | App lock, Secure Enclave keys, FIDO2 |
| | M12 · Sync & vaults | Multiple vaults, end-to-end encrypted folder sync |
| | M13 · Teams | CloudKit team vaults, terminal sharing |
| | M14 · Cloud integrations | AWS, DigitalOcean, Azure |
| | M15 · Onboarding | A short, skippable first-run welcome: import `~/.ssh` or add a first host, pick a theme, optional AI setup |
| | M16 · Distribution | Signing, notarization, DMG |

## Design docs

- [Termius feature study](docs/research/2026-11-06-termius-feature-study.md): what Termius does, feature by feature
- [Design spec](docs/superpowers/specs/2026-11-06-bowline-design.md): decisions, feature parity matrix, roadmap
- [M1 plan](docs/superpowers/plans/2026-11-06-bowline-m1-foundation.md): the task-by-task plan for Foundation
- [M2 plan](docs/superpowers/plans/2026-11-06-bowline-m2-keychain.md): the task-by-task plan for Keychain, including where it departs from the spec and why
- [M3 notes](docs/superpowers/plans/2026-11-07-bowline-m3-terminal.md): what Terminal power shipped, what it skipped, and a manual checklist
- [M4 notes](docs/superpowers/plans/2026-11-07-bowline-m4-connection.md): what Connection extras shipped, what it skipped, and a manual checklist
- [M5 notes](docs/superpowers/plans/2026-11-10-bowline-m5-sftp.md): what SFTP shipped, what it skipped, and a manual checklist
- [M6 notes](docs/superpowers/plans/2026-11-12-bowline-m6-forwarding.md): what Port forwarding shipped, where it departs from the spec, and a manual checklist
- [M8 notes](docs/superpowers/plans/2026-11-16-bowline-m8-workspaces-logs.md): what workspaces and logs shipped, ceilings, and the manual check
- [M10 plan](docs/superpowers/plans/2026-12-30-bowline-m10-import-export.md): decisions, tasks, ceilings and the manual check for Import/export
- [M9 notes](docs/superpowers/plans/2026-11-16-bowline-m9-command-bar.md): what the command bar shipped, ceilings, deferred minors, and the manual check
- [M7 notes](docs/superpowers/plans/2026-11-15-bowline-m7-ai-agent.md): what the AI agent shipped, where it departs from the plan, known limitations, and a merge-blocking manual check
- [AI in each terminal](docs/superpowers/plans/2026-12-27-ai-in-terminal.md): the plan that replaced M7's AI tab with a chat per terminal, and its manual check

<sub>Bowline is an independent project and is not affiliated with or endorsed by Termius.</sub>
