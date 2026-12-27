# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project

Bowline: native macOS (15+) SSH client, Termius-style. Swift 6.2, SwiftPM, one external dep (SwiftTerm, pinned exact). SwiftUI UI over the system `/usr/bin/ssh` run in a PTY. Roadmap and per-milestone notes live in `README.md` and `docs/superpowers/{specs,plans}/`.

## Commands

```sh
swift run Bowline                              # run from source
swift test                                     # all tests (spawns throwaway local sshd, ssh-agent, sftp-server)
swift test --filter ChainTests                 # one test class
swift test --filter ChainTests/testName        # one test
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
- Runtime state under `~/.bowline/run/` (sockets, per-session configs); persisted state under `~/Library/Application Support/Bowline/`.

## Workflow

- **Every task ends with a commit, pushed.** Commit when each task is done, then `git push`. No batching tasks into one commit.
- **Version bump = tag, when a whole big task (milestone) is done.** Create annotated tag `v0.N.0` with message `"MN · <name>"` on the merge commit, then `git push --tags`. `scripts/bundle.sh` takes version from the latest `v*` tag, so no tag = stale "About Bowline". Milestones are developed on `worktree-mN-*` branches, merged `--no-ff` into `main`; after merge delete merged local+remote branches and worktrees.
- Update README milestone status and add `docs/superpowers/plans/<date>-bowline-mN-*.md` notes when a milestone ships.
