# M7 · Snippets: design (core slice)

## Intent
Termius parity: save commands once, reuse them on any terminal. Part of M7 (spec §Productivity). The AI agent half of M7 already shipped.

## Goals
- `Snippet` (label, text, optional package) and `SnippetPackage` (label) live in the sealed vault.
- CRUD for both, packages as one-level folders.
- Paste (type, no Enter) or Run (type + Enter) into the focused pane. Double-click runs.
- Cmd+. side panel (`.inspector`) on terminal tabs listing snippets, searchable, grouped by package.
- Snippets appear in the Cmd+K palette (Enter runs).
- Old vault files keep opening (`decodeIfPresent`, same as `forwards`).

## Non-goals (follow-up task, same milestone)
Multi-host run in a new workspace, run in all tabs, `{{var}}` prompt sheet, startup snippet, History/Themes inspector tabs. The model leaves room: add `savedTargetIDs: [UUID]?` later as optional.

## Anti-goals
Auto-running anything without the user's click or Enter. No new dependency. No second typing path: reuse whatever `TerminalSession`/broadcast already use to send bytes to a pane.

## Constraints
Swift 6.2, SwiftUI, macOS 15. Logic in `BowlineCore` (unit tested), UI in `Bowline`. Snippet text is stored in the vault like other secrets-adjacent data (it can hold commands with tokens).

## Approaches
1. **Vault arrays + inspector panel (picked).** Mirrors `forwards`: `VaultData.snippets/snippetPackages`, `AppModel+Snippets.swift`, `SnippetsPanel`. Smallest, follows existing patterns.
2. Separate snippets file. Rejected: second persistence path, loses sealing/backup for free.
3. Snippets as a top-level tab like Forwards. Rejected: Termius uses a side panel because snippets are used while a terminal is focused.

## Parts
- Core: `Snippet`, `SnippetPackage` in `Models.swift`; tests for codec and old-vault decode.
- App: `AppModel+Snippets.swift` (upsert/delete/send to focused session), `Views/SnippetsPanel.swift` (list, editor sheet), palette items, Cmd+. toggle.

## Left to the builder
Exact panel layout, editor fields beyond label/text, shortcut wiring, behaviour when no terminal tab is focused (disable Paste/Run).

## My calls (check these)
Core slice first; one-level packages; Paste = no trailing newline, Run = text + `\r`; multi-line text is sent as typed (no bracketed-paste tricks) in this slice.
