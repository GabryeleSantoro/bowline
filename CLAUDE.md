# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project

Bowline: native macOS (15+) SSH client, Termius-style. Swift 6.2, SwiftPM, one external dep (SwiftTerm, pinned exact). SwiftUI UI over the system `/usr/bin/ssh` run in a PTY. Roadmap and per-milestone notes live in `README.md` and `docs/superpowers/{specs,plans}/`.

## Commands

```sh
swift run Bowline                              # run from source
swift test                                     # all tests (spawns throwaway local sshd, ssh-agent, sftp-server)
swift test --filter ChainTests                 # one test class
swift test --filter twoHopChainReachesHost     # one test, by function name
scripts/e2e-askpass.sh                         # real ssh → askpass → broker e2e
scripts/bundle.sh release                      # → build/Bowline.app (ad-hoc signed; stamps version from latest tag)
```

No linter configured.

## Architecture

Two code targets plus tests:

- `BowlineCore` (library, no UI): all logic, unit-testable. Subdirs: `Vault`, `SSH`, `Askpass`, `Terminal` (split-pane tree), `SFTP`, `Telnet`, `AI`.
- `Bowline` (executable): SwiftUI app. `AppModel` (+ extensions `+AI`, `+Forwards`, `+Keychain`) is the central state; `TerminalSession` wraps a SwiftTerm view + PTY; `Views/` are screens.
- `BowlineCoreTests` depends on SwiftTerm so `CommandWrap` can be tested against a real emulator.

Key design points (need several files to see):

- **ssh is driven, not reimplemented.** Each session gets a generated `ssh_config` (renderer in `BowlineCore/SSH`) and runs under a PTY. Jump chains, proxies, forwarding, ControlMaster all delegate to OpenSSH.
- **Askpass broker.** ssh runs with `SSH_ASKPASS_REQUIRE=force`; the same Bowline binary re-executes in askpass mode, relays the prompt + session token over a 0700 unix socket to the running app, which answers from the vault or a native dialog. Passwords never go in argv/env/files.
- **Same binary, other modes.** `Bowline --telnet` / `--serial` run as relays inside a session PTY; askpass mode likewise. Check `Entry.swift` before changing startup.
- **Vault** is ChaChaPoly-sealed JSON (`vault.sealed` + `.bak`), key in Keychain. Holds hosts, groups, keys, identities, passwords, forward rules, AI API key. Settings inherit down the group tree via the resolver.
- **Private ssh-agent** per app run; ssh sees only public keys.
- **AI agent (M7).** `BowlineCore/AI`: `AIChat` (one chat's state and rules; each `TerminalSession` owns one), `AgentLoop`, `Chat`, `AISettings`, `ShellPolicy` (Ask/Safe/Full), `CommandWrap` (wraps commands with markers so output/exit code can be read back from the terminal). UI: `AIChatCard` floats over the pane, `AIBar` is the command bar's AI mode. `Bowline/AI`: `TerminalExecutor` types into a real pane; `URLSessionChatClient` talks OpenAI-compatible APIs. Supports bash/zsh/sh only, not fish. Full access has no deny list by design.
- Runtime state under `~/.bowline/run/` (sockets, per-session configs); persisted state under `~/Library/Application Support/Bowline/`. These paths and the Keychain item are fixed, so `swift run Bowline` opens the user's real vault.

## Invariants (security-relevant)

- **Secrets never go in argv, the environment or a plaintext file.** Tools get them through stdin (`Tool.run(stdin:)`) or the askpass socket. `BOWLINE_ASKPASS_TOKEN` only identifies a session.
- **Validate everything interpolated into ssh_config** (`SSHConfig.validAddress`, `isValidUsername`, `proxyCommand`): a newline or `%` could inject directives. New fields need the same check plus a rejection test.
- **Child environments are allow-listed** (`Launch.baseEnvironment`). Never pass the app's environment through.
- **Old vaults must keep loading.** New `ConnectionSettings` fields are Optional (`nil` = inherit; `jumpHostIDs == []` = connect directly). New `VaultData` arrays decode with `decodeIfPresent … ?? []`.
- **Never overwrite a vault that failed to load.** `AppModel` sets `store` only after a successful load; keep that order.
- **Unix socket paths are capped at 103 bytes.** `RuntimePaths.make` falls back to `/tmp/bowline-<uid>`; tests should use short `/tmp` dirs.

## Conventions

- Only `BowlineCore` has tests, so put testable logic there.
- `// ponytail: <ceiling>, <upgrade path>` marks a deliberate simplification with a known limit.

## Workflow

- **Every task ends with a commit and a version bump, not a push.** One commit per task, no batching. Never `git push` (commits or tags) unless the user asks.
- **Version bump = annotated tag on the task's last commit**, one step up from the latest `v*` tag, sized by importance:
  - **Patch** (`v0.7.0` → `v0.7.1`): any task short of a milestone: fix, docs, chore, refactor, small feature.
  - **Minor** (`v0.N.0`): a whole milestone is done, manual checks included. N is the milestone number; tag the merge commit with message `"MN · <name>"`.
  - **Major**: only when the user asks.

  `git tag -a v0.7.1 -m "<what the task did>"`. `scripts/bundle.sh` takes the version from the latest `v*` tag, so no tag = stale "About Bowline".
- Milestones are developed on `worktree-mN-*` branches, merged `--no-ff` into `main`; after merge delete merged local branches and worktrees (remote branches only when the user asks to push).
- Update README milestone status and add `docs/superpowers/plans/<date>-bowline-mN-*.md` notes when a milestone ships.
