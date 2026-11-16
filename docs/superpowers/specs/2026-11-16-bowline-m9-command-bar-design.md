# M9 Autocomplete & AI: design

Spec rows: `2026-11-06-bowline-design.md` (Productivity, M9). Branch `worktree-m9-command-bar`.

## Intent and why
Termius-style autocomplete and AI help, without owning the shell. Command bar = optional helper beside the terminal (user's call: not a replacement for typing at the prompt). Shell keeps working untouched; bar adds history, snippet, path and AI suggestions and sends the finished line to the focused pane.

## Goals
- Bar under the terminal, toggled by a shortcut (proposed ⌘;), off by default (my call).
- Suggestions: per-host history, snippets, curated options table, remote paths.
- ↓ on an empty bar → describe in words → AI puts an editable command in the bar. Never auto-run.
- AI snippet generation ("magic wand") in the snippet editor.
- Save a history command as a snippet. Import `~/.zsh_history` / `~/.bash_history`.
- Disable autocomplete for a day / the session (toggle with expiry).
- Password fill on a `sudo` prompt (slice 3, droppable).

## Non-goals / anti-goals
- No interception of keystrokes typed straight into the terminal; no shell hooks injected on the remote (rejected approach B). A bar that breaks tab-complete or in-shell history is a failure.
- No auto-run of AI output. No auto-typing of passwords without an explicit user action.
- No history sync (M12). No fish support (matches M7's limit).
- No OSC 133 prompt-idle detection (rejected approach C; same remote-cooperation ceiling as M8 OSC 7).

## Constraints
- Swift 6.2, no new dependencies. Logic in `BowlineCore` (unit-testable), SwiftUI in `Bowline`.
- Reuse: `TerminalExecutor`'s alt-screen guard (`inputState.isAlternateBuffer`), `URLSessionChatClient` + `AISettings` for AI, `AppModel+Snippets` / `SnippetsPanel`, ControlMaster (`ControlPath ~/.bowline/run/cm/%C`) for path probes, askpass broker for secrets.
- Secrets never in argv/env/files. History may contain secrets typed on a command line, so it is stored sealed (ChaChaPoly, vault key), never plain.

## Approaches considered
- **A. Dumb SwiftUI bar (picked).** Bar text → typed into focused pane on Enter. History only from bar-sent commands + import. Small, testable. Con: blind to commands typed in the shell.
- B. A + injected shell hooks (`PROMPT_COMMAND`/zsh) so shell-typed commands feed history. Rejected: touches the remote shell, fragile.
- C. A + OSC 133 markers for exact prompt state/cwd. Deferred: needs remote cooperation.

## Design (decided parts)
**Slice 1, core + bar.**
- `BowlineCore/Autocomplete`: `HistoryStore` (per-host, deduped, capped, sealed in its own file under Application Support with the vault key, `decodeIfPresent`-safe), `HistoryImport` (zsh extended format `: ts:0;cmd`, bash plain, multi-line joined), `SuggestionEngine` (ranked: prefix match on history by recency/frequency, then snippets, then options table), `OptionsTable` (curated common commands/flags), `AutocompleteGate` (disabled-until date or session flag).
- `Bowline/Views/CommandBar`: field + popup list, ↑/↓/Tab/Enter/Esc. Enter types line + return into focused pane via the session (not `AgentLoop`, no marker wrapping, no output read-back). Hidden or disabled while the pane is on the alt screen. History list view + "Save as snippet" context action (Inspector History tab from the M7 side panel).
**Slice 2, paths + AI.**
- Remote paths: `ls -1p <dir>` run through the host's ControlMaster (`ssh -S`, no new login); only when the bar's last token looks like a path; short timeout; cache per dir; failure = no suggestions, never an error dialog. Local sessions use FileManager.
- Text-to-command: ↓ on empty bar → prompt mode → one chat call (no tools) with host OS/shell context if known → result placed in the bar, selected, editable. Requires AI key; otherwise ↓ does nothing.
- Snippet wand: description → name + body (+ `{{vars}}`), filled into the editor, user saves.
**Slice 3, password fill (droppable).**
- The askpass broker only sees ssh's own prompts, not `sudo` run inside a remote shell. So detection is a screen read of the cursor line for `[sudo] password for` / `Password:` after a bar-sent `sudo`. Offer a fill chip; fill only on explicit click/key, from the host's stored password via the vault. If this can't be done cleanly, drop it and note it in the README.

## Left to the builder
Exact shortcut, popup styling, caps (suggest 5 000 entries/host), ranking weights, options table contents, history file naming, AI prompt wording, Settings placement for the toggle/expiry. Task list goes in `docs/superpowers/plans/2026-11-16-bowline-m9-*.md`; one commit + push per task; tag `v0.9.0` only after merge and manual check.

## Manual check (merge-blocking)
- Bar sends a command into a local and an ssh pane; it appears in history; relaunch keeps it.
- Import zsh history; suggestions show it. Alt screen (`vim`) hides the bar.
- ↓ "find files over 1GB" → editable command, not run.
- Disable for a day: no suggestions; re-enable.
