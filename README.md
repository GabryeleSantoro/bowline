<img src="assets/logo.svg" width="96" alt="Bowline icon: a rope tied in a fixed loop around a terminal cursor">

# Bowline

A native macOS SSH client with Termius-class features: a SwiftUI app that drives the system OpenSSH inside a SwiftTerm terminal.

- Feature study: [`docs/research/2026-11-06-termius-feature-study.md`](docs/research/2026-11-06-termius-feature-study.md)
- Design, parity matrix, roadmap: [`docs/superpowers/specs/2026-11-06-bowline-design.md`](docs/superpowers/specs/2026-11-06-bowline-design.md)
- M1 plan: [`docs/superpowers/plans/2026-11-06-bowline-m1-foundation.md`](docs/superpowers/plans/2026-11-06-bowline-m1-foundation.md)
- M2 plan (keychain): [`docs/superpowers/plans/2026-11-06-bowline-m2-keychain.md`](docs/superpowers/plans/2026-11-06-bowline-m2-keychain.md)

## Requirements

macOS 15+, Xcode 16+ (Swift 6.2+). No other dependencies: SwiftTerm is fetched by SwiftPM.

## Build & run

```sh
swift run Bowline                 # dev run
scripts/bundle.sh release         # → build/Bowline.app (ad-hoc signed)
scripts/icon.sh                   # re-render assets/AppIcon.icns from assets/logo.svg (needs librsvg)
open build/Bowline.app
```

## Test

```sh
swift test                        # unit + offline integration (ssh -G, ssh-keygen/ssh-add/ssh-agent, key logins against a throwaway local sshd)
scripts/e2e-askpass.sh            # real ssh → Bowline askpass → broker, against a throwaway local sshd
```

## Where things live

| Path | What |
|---|---|
| `~/Library/Application Support/Bowline/vault.sealed` | Vault (ChaChaPoly-sealed JSON) + `.bak` of the previous save. Hosts, groups, private keys, identities, passwords |
| `~/Library/Application Support/Bowline/keys/` | Public halves only (`<uuid>.pub`, `<uuid>-cert.pub`), which session configs point at |
| `~/Library/Application Support/Bowline/known_hosts` | Host keys you trusted (Keychain → Known Hosts) |
| Keychain item `app.bowline` / `vault-key` | Vault encryption key |
| `~/.bowline/run/` | Askpass socket, private `ssh-agent` socket (exits with the app), ControlMaster sockets, per-session ssh configs (all 0700/0600) |

Dev note: ad-hoc signed builds change signature on every rebuild, so macOS may ask once per build to let Bowline read its Keychain item. Choose "Always Allow".
