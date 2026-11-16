# M7 Snippets (core slice) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Saved snippets (with one-level packages) that can be pasted or run into the focused terminal pane from a Cmd+. side panel or the Cmd+K palette.

**Architecture:** `Snippet`/`SnippetPackage` are new arrays in `VaultData` (optional-decoded, like `forwards`). `AppModel+Snippets.swift` holds CRUD and the send-to-focused-pane action. `SnippetsPanel` is a SwiftUI `.inspector` on `RootView`.

**Tech Stack:** Swift 6.2, SwiftUI (macOS 15), swift-testing (`@Test`, `#expect`), SwiftTerm (`view.send(txt:)`).

**Spec:** `docs/superpowers/specs/2026-11-16-bowline-m7-snippets-design.md`

## Global Constraints

- Work on branch/worktree `worktree-m7-snippets`; one commit per task, then `git push` (CLAUDE.md).
- Logic in `BowlineCore` with tests; UI in `Bowline`. No new dependency.
- Old vault files must still open (`decodeIfPresent`, default empty).
- Paste = text with no trailing `\r`. Run = text + `\r`. Never run anything without a user click, double-click or Enter.
- Send bytes with `session.view.send(txt:)`, the path `TerminalExecutor` already uses. No second typing path.
- No tag and no README milestone change in this plan: M7 ships after the follow-up (multi-host, variables, startup snippet).

## Review Focus

- Vault saved before this change (no `snippets` key) decodes with empty arrays. Pinned in Task 1.
- Deleting a package must not delete its snippets: they become unpackaged. Pinned in Task 1.
- Paste/Run with no focused terminal tab is disabled, not a crash or a silent send to the wrong place. Pinned in Task 2.
- Empty or whitespace-only snippet text can't be saved. Pinned in Task 1.
- Multi-line text with a trailing newline doesn't double-run: Run appends `\r` only if the text doesn't already end with `\n`. Pinned in Task 1.

---

### Task 1: Core models and send-text rule

**Files:**
- Modify: `Sources/BowlineCore/Vault/Models.swift` (add types; extend `VaultData` at ~line 152)
- Test: `Tests/BowlineCoreTests/SnippetTests.swift` (create)

**Interfaces:**
- Produces:
  - `public struct SnippetPackage: Codable, Hashable, Identifiable, Sendable { id: UUID; label: String; init(id: UUID = UUID(), label: String) }`
  - `public struct Snippet: Codable, Hashable, Identifiable, Sendable { id: UUID; label: String; text: String; packageID: UUID?; init(id: UUID = UUID(), label: String, text: String, packageID: UUID? = nil); var isSavable: Bool; func typed(run: Bool) -> String }`
  - `VaultData.snippets: [Snippet]`, `VaultData.snippetPackages: [SnippetPackage]` (both in `init` with `= []` defaults, appended after `ai`)
  - `VaultData.removePackage(_ id: UUID)`: removes the package and sets `packageID = nil` on its snippets.

- [ ] **Step 1: Write failing tests** in `SnippetTests.swift`:
  - `decodesVaultWithoutSnippets`: JSON from `decodesM1VaultWithoutKeys` decodes with `snippets.isEmpty && snippetPackages.isEmpty`.
  - `snippetsRoundTrip`: encode/decode a `VaultData` holding one package and one packaged snippet equals the original.
  - `removePackageKeepsSnippets`: after `removePackage(p.id)`, `snippets.count == 1`, `snippets[0].packageID == nil`, `snippetPackages.isEmpty`.
  - `isSavableRejectsBlank`: `Snippet(label: "a", text: "  \n")` → `false`; `text: "ls"` → `true`.
  - `typedPaste`: `Snippet(label:"a", text:"ls -la").typed(run: false) == "ls -la"`.
  - `typedRun`: `.typed(run: true) == "ls -la\r"`.
  - `typedRunNoDoubleEnter`: text `"ls\n"` with `run: true` → `"ls\r"` (trailing `\n` replaced by `\r`, not followed by another).
  - `typedMultiline`: text `"a\nb"` with `run: true` → `"a\rb\r"` (every `\n` becomes `\r`, since the tty is typed into).
- [ ] **Step 2: Run** `swift test --filter SnippetTests`. Expected: compile failure (types undefined).
- [ ] **Step 3: Implement** the types in `Models.swift` per Interfaces. `isSavable` = text has a non-whitespace character. `typed(run:)`: normalise `\r\n` and `\n` to `\r`; if `run` and result doesn't end with `\r`, append one; if `!run`, strip one trailing `\r`. Add the two arrays to `VaultData` with `decodeIfPresent` like `forwards`.
- [ ] **Step 4: Run** `swift test --filter SnippetTests`. Expected: all pass. Then `swift test --filter VaultStoreTests`: still passes.
- [ ] **Step 5: Commit and push**: `git add -A && git commit -m "feat(core): snippet and package models in the vault" && git push`

### Task 2: AppModel API and side panel

**Files:**
- Create: `Sources/Bowline/AppModel+Snippets.swift`, `Sources/Bowline/Views/SnippetsPanel.swift`
- Modify: `Sources/Bowline/AppModel.swift` (add `var showSnippets = false`, `var snippetDraft: SnippetDraft?` near `hostDraft`, line ~72), `Sources/Bowline/Views/RootView.swift` (inspector + sheet), `Sources/Bowline/BowlineApp.swift` (menu item)

**Interfaces:**
- Consumes: Task 1 types; `AppModel.currentTabIndex`, `tabs[t].focus`, `session(_:)`, `TerminalSession.view`.
- Produces:
  - `struct SnippetDraft: Identifiable { let id = UUID(); var snippet: Snippet; var isNew: Bool }`
  - `AppModel.upsert(_ snippet: Snippet)`, `deleteSnippets(_ ids: Set<UUID>)`, `upsert(_ package: SnippetPackage)`, `deletePackage(_ id: UUID)` (calls `vault.removePackage`)
  - `AppModel.focusedPane: TerminalSession?` (nil unless `selection` is a `.tab` and its focus session exists)
  - `AppModel.send(_ snippet: Snippet, run: Bool)`: no-op with `NSSound.beep()` when `focusedPane == nil`; else `focusedPane.view.send(txt: snippet.typed(run: run))`.

- [ ] **Step 1: Implement `AppModel+Snippets.swift`** per Interfaces; `upsert` ignores unsavable snippets (`isSavable == false`) and replaces by id else appends, same shape as `upsert(_ rule: PortForward)` in `AppModel+Forwards.swift`.
- [ ] **Step 2: Implement `SnippetsPanel`**: search field; list grouped by package (unpackaged first); row single-click selects, double-click calls `model.send(_, run: true)`; context menu Paste, Run, Edit, Delete; header buttons "+ Snippet", "+ Package"; Paste/Run buttons `.disabled(model.focusedPane == nil)`. Editor sheet (`SnippetEditor`, driven by `model.snippetDraft`) has label, multi-line text (monospaced), package picker; Save disabled unless `snippet.isSavable`. Follow `ForwardsView.swift` and the rule editor in `Editors.swift` for style.
- [ ] **Step 3: Wire into `RootView`**: `.inspector(isPresented: $model.showSnippets) { SnippetsPanel() }` and `.sheet(item: $model.snippetDraft) { SnippetEditor(draft: $0) }`. In `BowlineApp.swift` add `Button("Snippets") { model.showSnippets.toggle() }.keyboardShortcut(".")` beside the AI menu item. Cmd+Shift+. (hidden files) is separate and unchanged.
- [ ] **Step 4: Build and verify by hand**: `swift build`; then `swift run Bowline`, open a local terminal, Cmd+., create a snippet `echo hi`, double-click → `hi` printed; Paste leaves text unexecuted at the prompt; with the Vault tab selected both buttons are disabled; quit and relaunch: snippet persists. Expected: all true.
- [ ] **Step 5: Run** `swift test` (whole suite). Expected: pass.
- [ ] **Step 6: Commit and push**: `git commit -am "feat(app): snippets side panel with paste and run" && git push` (add new files first).

### Task 3: Palette items

**Files:**
- Modify: `Sources/Bowline/Views/CommandPalette.swift` (items list, ~line 30-50)

**Interfaces:**
- Consumes: `AppModel.send(_:run:)`, `focusedPane`, `vault.snippets`.

- [ ] **Step 1: Add snippet items** in the `.all` scope: one `Item` per snippet, id `"snippet-\(id)"`, title `snippet.label` (fall back to first line of text if empty), subtitle = first line of text, icon `"text.append"`, run = `model.send(snippet, run: true)`. Include them only when `model.focusedPane != nil` (a palette `.tabs` scope is unchanged). They go through the existing `matches` filter and are listed after hosts, before tabs.
- [ ] **Step 2: Verify by hand**: `swift run Bowline`; in a terminal tab Cmd+K, type the snippet name, Enter → it runs in the focused pane. On the Vault tab, snippets don't appear.
- [ ] **Step 3: Run** `swift test`. Expected: pass.
- [ ] **Step 4: Commit and push**: `git commit -am "feat(app): snippets in the command palette" && git push`
