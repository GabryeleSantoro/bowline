# Bastion

A native macOS SSH client with Termius-class features: a SwiftUI app that drives the system OpenSSH inside a SwiftTerm terminal.

- Feature study: [`docs/research/2026-11-06-termius-feature-study.md`](docs/research/2026-11-06-termius-feature-study.md)
- Design, parity matrix, roadmap: [`docs/superpowers/specs/2026-11-06-bastion-design.md`](docs/superpowers/specs/2026-11-06-bastion-design.md)
- M1 plan: [`docs/superpowers/plans/2026-11-06-bastion-m1-foundation.md`](docs/superpowers/plans/2026-11-06-bastion-m1-foundation.md)

## Requirements

macOS 15+, Xcode 16+ (Swift 6.2+). No other dependencies: SwiftTerm is fetched by SwiftPM.

## Build & run

```sh
swift run Bastion                 # dev run
scripts/bundle.sh release         # → build/Bastion.app (ad-hoc signed)
open build/Bastion.app
```

## Test

```sh
swift test                        # unit + offline integration (uses /usr/bin/ssh -G)
scripts/e2e-askpass.sh            # real ssh → Bastion askpass → broker, against a throwaway local sshd
```

## Where things live

| Path | What |
|---|---|
| `~/Library/Application Support/Bastion/vault.sealed` | Vault (ChaChaPoly-sealed JSON) + `.bak` of the previous save |
| Keychain item `app.bastion` / `vault-key` | Vault encryption key |
| `~/.bastion/run/` | Askpass socket, ControlMaster sockets, per-session ssh configs (all 0700/0600) |

Dev note: ad-hoc signed builds change signature on every rebuild, so macOS may ask once per build to let Bastion read its Keychain item. Choose "Always Allow".
