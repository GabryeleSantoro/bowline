# M9 Command bar, autocomplete & AI Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** An optional command bar beside the terminal with history/snippet/option/path suggestions, AI text-to-command, AI snippet generation and (droppable) sudo password fill.

**Architecture:** Logic in `BowlineCore/Autocomplete` (pure, tested with `swift test`); SwiftUI bar and wiring in `Bowline`. The bar types a finished line into the focused pane with `pane.view.send(txt:)` (same path as `AppModel.send(_ snippet:)`); it never reads output back and never intercepts terminal keystrokes.

**Tech Stack:** Swift 6.2, SwiftPM, SwiftTerm (pinned), CryptoKit ChaChaPoly. No new dependencies.

**Spec:** `docs/superpowers/specs/2026-11-16-bowline-m9-command-bar-design.md`

## Global Constraints

- No new dependencies; Swift 6.2; macOS 15+.
- Core logic under `Sources/BowlineCore/Autocomplete/`, tests under `Tests/BowlineCoreTests/`.
- History is sealed (ChaChaPoly, vault key), file mode 0600, never plain text, never synced.
- Secrets never in argv/env/files; AI output is never auto-run; passwords are never auto-typed.
- Bar is off by default; hidden/disabled when `inputState.isAlternateBuffer` (see `TerminalExecutor.run`).
- bash/zsh/sh only (no fish).
- Every task ends with a commit, then `git push`. Branch `worktree-m9-command-bar` (create with `superpowers:using-git-worktrees`).
- Commit messages end with the attribution lines from the session system-reminder.

## Review Focus

- Command typed with a leading space is not recorded (HISTCONTROL convention; may hold a secret). Test in Task 1.
- Corrupt / wrong-key history file loads as empty, does not crash, does not touch the vault. Task 1.
- zsh history with `: ts:0;cmd`, backslash-continued multi-line, and non-UTF-8 bytes imports without dropping neighbours. Task 2.
- Path completion for dirs with spaces, quotes or `$(...)` must not execute anything on the remote: arguments are single-quote escaped. Task 6.
- AI reply wrapped in code fences / prose / several lines yields one clean editable command, never auto-run. Task 7.
- Password fill only on a `sudo` prompt line at the cursor, never recorded to history. Task 9.

---

## File Structure

| File | Responsibility |
|---|---|
| `BowlineCore/Autocomplete/History.swift` | `HistoryEntry`, `HistoryStore` (record, query, cap) + sealed load/save |
| `BowlineCore/Autocomplete/HistoryImport.swift` | zsh/bash history parsers |
| `BowlineCore/Autocomplete/Suggestions.swift` | `Suggestion`, `OptionsTable`, `SuggestionEngine`, `AutocompleteGate` |
| `BowlineCore/Autocomplete/PathComplete.swift` | last-token extraction, `ls` argument quoting, `ls -1p` parsing |
| `BowlineCore/Autocomplete/CommandPrompt.swift` | AI prompts + reply cleaning |
| `BowlineCore/Autocomplete/SudoPrompt.swift` | sudo prompt detection |
| `Bowline/AppModel+Autocomplete.swift` | history/gate state, bar send, import, path probe, AI calls |
| `Bowline/Views/CommandBar.swift` | bar + popup UI |
| `Bowline/Views/HistoryPanel.swift` | Inspector History tab |

---

### Task 1: HistoryStore (core)

**Files:** Create `Sources/BowlineCore/Autocomplete/History.swift`; Test `Tests/BowlineCoreTests/HistoryTests.swift`

**Produces:**
```swift
public struct HistoryEntry: Codable, Equatable, Sendable { public var command: String; public var lastUsed: Date; public var count: Int }
public struct HistoryStore: Codable, Equatable, Sendable {
    public static let cap = 5000
    public init()
    public mutating func record(_ command: String, scope: String, now: Date = .now)   // scope = host UUID string or "local"
    public func entries(scope: String) -> [HistoryEntry]                              // newest first
    public mutating func remove(_ command: String, scope: String)
    public func seal(key: SymmetricKey) throws -> Data
    public static func open(_ data: Data, key: SymmetricKey) throws -> HistoryStore
}
```

- [ ] **Step 1: Failing tests** in `HistoryTests`: `testRecordDedupesAndBumpsCount` (same command twice → 1 entry, count 2, lastUsed = second `now`); `testLeadingSpaceNotRecorded` (`" secret"` → empty); `testBlankNotRecorded`; `testCapDropsOldest` (cap+1 distinct → count == cap, oldest gone); `testScopesIndependent`; `testSealRoundTrip`; `testWrongKeyThrows`; `testGarbageThrows`.
- [ ] **Step 2:** `swift test --filter HistoryTests` → FAIL (type missing).
- [ ] **Step 3:** Implement in `History.swift`. Store `[String: [HistoryEntry]]`. `record` trims trailing whitespace/newlines, rejects blank and leading-space lines. `seal` = JSON (sortedKeys) → `ChaChaPoly.seal(...).combined`; `open` throws on failure (reuse `VaultError.corrupt`).
- [ ] **Step 4:** `swift test --filter HistoryTests` → PASS.
- [ ] **Step 5:** commit `feat(core): sealed per-host command history`; `git push`.

### Task 2: History import (core)

**Files:** Create `Sources/BowlineCore/Autocomplete/HistoryImport.swift`; Test `Tests/BowlineCoreTests/HistoryImportTests.swift`

**Produces:**
```swift
public enum HistoryImport {
    public static func zsh(_ data: Data) -> [String]    // oldest first
    public static func bash(_ data: Data) -> [String]
}
```

- [ ] **Step 1: Failing tests:** `testZshExtendedFormat` (`": 1700000000:0;ls -la\n"` → `["ls -la"]`); `testZshPlainLines`; `testZshContinuedLines` (`"echo a \\\nb"` → one command `"echo a \nb"`); `testBashSkipsTimestampComments` (`#1700000000` lines dropped); `testInvalidUTF8DoesNotDropNeighbours` (bad byte in middle line; first and last still returned); `testBlankLinesSkipped`.
- [ ] **Step 2:** run → FAIL.
- [ ] **Step 3:** Implement. Decode with `String(decoding:as: UTF8.self)` (lossy, keeps neighbours). zsh: strip `^: \d+:\d+;`, join lines ending in an odd number of backslashes with `\n`.
- [ ] **Step 4:** run → PASS.
- [ ] **Step 5:** commit `feat(core): zsh and bash history import`; push.

### Task 3: Suggestion engine + disable gate (core)

**Files:** Create `Sources/BowlineCore/Autocomplete/Suggestions.swift`; Test `Tests/BowlineCoreTests/SuggestionTests.swift`

**Consumes:** `HistoryEntry` (Task 1), `Snippet` (Models.swift).
**Produces:**
```swift
public struct Suggestion: Equatable, Sendable, Identifiable {
    public enum Source: Sendable { case history, snippet, option, path }
    public var id: String { "\(source)-\(text)" }
    public var text: String; public var detail: String?; public var source: Source
}
public enum OptionsTable { public static let commands: [String: [String]] }   // "git" -> ["status","commit",...], "ls" -> ["-la",...]
public struct SuggestionEngine {
    public static func suggest(for input: String, history: [HistoryEntry], snippets: [Snippet], limit: Int = 8) -> [Suggestion]
}
public struct AutocompleteGate: Codable, Equatable, Sendable {
    public var disabledUntil: Date?; public var sessionOff: Bool
    public func isActive(now: Date = .now) -> Bool
}
```

- [ ] **Step 1: Failing tests:** `testEmptyInputReturnsNothing`; `testHistoryPrefixOrderedByRecencyThenCount`; `testHistoryExactMatchExcluded` (don't suggest what's already typed); `testSnippetMatchesLabelOrText` (snippet text suggested as-is, detail = label); `testOptionsAfterCommand` (`"git "` → includes `git status`); `testLimitAndSourceOrder` (history before snippet before option); `testGateInactiveWhenFutureExpiry`, `testGateActiveAfterExpiry`, `testGateSessionOff`.
- [ ] **Step 2:** run → FAIL.
- [ ] **Step 3:** Implement. Case-sensitive prefix for history, case-insensitive substring for snippets. Options table: ~15 common commands (git, ls, docker, systemctl, tar, grep, ssh, kubectl…), small.
- [ ] **Step 4:** run → PASS.
- [ ] **Step 5:** commit `feat(core): suggestion engine and autocomplete gate`; push.

### Task 4: Bar, history capture, shortcut (app)

**Files:** Create `Sources/Bowline/AppModel+Autocomplete.swift`, `Sources/Bowline/Views/CommandBar.swift`; Modify `AppModel.swift` (state), `Views/RootView.swift` (bar under the terminal), `BowlineApp.swift` (menu item, ⌘; shortcut).

**Consumes:** Tasks 1, 3; `AppModel.focusedPane`, `TerminalSession.view.send(txt:)`, `terminalContentSnapshot(...).inputState.isAlternateBuffer`.
**Produces on `AppModel`:** `var showCommandBar: Bool`, `var history: HistoryStore`, `var gate: AutocompleteGate`, `func sendFromBar(_ line: String)`, `func scope(for: TerminalSession) -> String`, `func saveHistory()`.

- [ ] **Step 1:** `AppModel+Autocomplete`: load `history.sealed` from the same Application Support dir as the vault with the vault key (corrupt or missing → empty `HistoryStore`, keep the bad file as `.corrupt`); `saveHistory()` writes atomically, 0600. `sendFromBar` records (scope = host UUID string or `"local"`), types `line + "\r"` into the focused pane, saves history, beeps if no pane.
- [ ] **Step 2:** `CommandBar` view: `TextField` + popup list of `SuggestionEngine.suggest` results. ↑/↓ select, Tab accepts into the field, Enter sends, Esc closes. Hidden when the focused pane is on the alt screen or `gate.isActive()` is false (field still works, suggestions off).
- [ ] **Step 3:** Wire menu "Command Bar" ⌘; toggling `showCommandBar`.
- [ ] **Step 4 (verify):** `swift build` clean; `swift test` all pass. Manual: `swift run Bowline`, local tab, ⌘;, type `echo hi`, Enter → runs in pane, relaunch, type `ec` → suggests `echo hi`; `vim` hides the bar.
- [ ] **Step 5:** commit `feat(app): command bar with history suggestions`; push.

### Task 5: History tab, import, save-as-snippet, disable toggle (app)

**Files:** Create `Views/HistoryPanel.swift`; Modify `RootView.swift` (inspector gets a Snippets/History picker), `AppModel+Autocomplete.swift`, `SettingsView.swift`.

**Consumes:** Tasks 1–3; `AppModel.upsert(_ snippet:)`, `Snippet(label:text:)`.
**Produces:** `AppModel.importShellHistory(_ url: URL, kind: ShellKind)` (`enum ShellKind { zsh, bash }`), `AppModel.saveAsSnippet(_ command: String)`, `AppModel.disableAutocomplete(for: Duration?)`.

- [ ] **Step 1:** History tab lists the focused pane's scope entries, newest first; context menu: Run, Paste into bar, Save as snippet, Delete. Search field.
- [ ] **Step 2:** "Import ~/.zsh_history / ~/.bash_history" via `NSOpenPanel` (user picks the file; app is not sandboxed but still ask); imported commands are recorded in the current scope with an old date so they rank below real use.
- [ ] **Step 3:** Settings: toggle "Autocomplete suggestions" with "Off for this session / for a day"; stored in `gate`, session flag not persisted.
- [ ] **Step 4 (verify):** `swift test`; manual: import a `~/.zsh_history` copy, suggestions appear; save a history item as snippet, appears in Snippets; "off for a day" stops suggestions.
- [ ] **Step 5:** commit `feat(app): history panel, shell history import, autocomplete toggle`; push.

### Task 6: Remote and local path completion

**Files:** Create `Sources/BowlineCore/Autocomplete/PathComplete.swift`; Test `Tests/BowlineCoreTests/PathCompleteTests.swift`; Modify `AppModel+Autocomplete.swift`, `CommandBar.swift`

**Produces:**
```swift
public enum PathComplete {
    public static func lastToken(of input: String) -> (token: String, range: Range<String.Index>)?   // nil unless it contains "/" or starts with "~"
    public static func split(_ token: String) -> (dir: String, prefix: String)                     // "/etc/ho" -> ("/etc/", "ho")
    public static func shellQuote(_ s: String) -> String                                            // single-quote escape
    public static func parse(lsOutput: String, prefix: String) -> [String]                          // dirs keep trailing "/"
}
```

- [ ] **Step 1: Failing tests:** `testLastTokenNeedsSlashOrTilde`; `testSplit`; `testShellQuoteEscapesSingleQuote` (`it's` → `'it'\''s'`); `testShellQuoteNeutralisesSubstitution` (`$(rm -rf /)` stays inside single quotes); `testParseFiltersPrefixKeepsSlash`; `testParseIgnoresBlankLines`.
- [ ] **Step 2:** run → FAIL.
- [ ] **Step 3:** Implement. `~` is left unquoted by the caller as `~/` + quoted rest; `shellQuote` itself always quotes.
- [ ] **Step 4:** run → PASS.
- [ ] **Step 5:** App probe in `AppModel+Autocomplete`: for host panes run `ssh -F <session config> -S <ControlPath> -o BatchMode=yes -o ControlMaster=no <alias> ls -1p -- <quoted dir>` (reuse how `FileBrowser` builds its ssh via the session's rendered config, `LaunchSpec`), 2 s timeout, cache per dir for 10 s, only if the master is up (no master → no suggestions, never prompt). Local panes: `FileManager.contentsOfDirectory` with trailing `/` on dirs. Debounce 150 ms; stale results dropped. Merge as `.path` suggestions.
- [ ] **Step 6 (verify):** `swift test`; manual: ssh pane, type `ls /etc/ho` in bar → `hosts`, `hostname`; dir named `a b'$(touch x)` completes and creates nothing remotely.
- [ ] **Step 7:** commit `feat: path completion in command bar`; push.

### Task 7: AI text-to-command

**Files:** Create `Sources/BowlineCore/Autocomplete/CommandPrompt.swift`; Test `Tests/BowlineCoreTests/CommandPromptTests.swift`; Modify `AppModel+Autocomplete.swift`, `CommandBar.swift`

**Consumes:** `ChatClient`, `ChatMessage`, `ChatEvent.text`, `URLSessionChatClient(settings:)`, `vault.ai`.
**Produces:**
```swift
public enum CommandPrompt {
    public static func messages(request: String, os: String?, shell: String?) -> [ChatMessage]
    public static func clean(_ reply: String) -> String?    // one command line, nil if empty
    public static func generate(request: String, os: String?, shell: String?, client: ChatClient) async throws -> String
}
```

- [ ] **Step 1: Failing tests** (use a stub `ChatClient`): `testCleanStripsFences` (```` ```bash\nfind . -size +1G\n``` ```` → `find . -size +1G`); `testCleanTakesFirstCommandLineFromProse`; `testCleanKeepsPipesAndQuotes`; `testCleanEmptyIsNil`; `testGenerateConcatenatesTextEvents`; `testMessagesMentionOSAndNoExecuteInstruction` (system message says "output only one command, no explanation").
- [ ] **Step 2:** run → FAIL.
- [ ] **Step 3:** Implement; no tools in the request (plain chat). `clean` strips fences and a leading `$ `, picks the first non-empty line.
- [ ] **Step 4:** run → PASS.
- [ ] **Step 5:** Bar: ↓ on an empty field enters prompt mode (placeholder "Describe what you want…"); Enter calls `generate` (Task: OS from host's detected OS if present, else nil), places the result in the field selected and editable, returns to normal mode; Esc cancels. No AI settings/key → ↓ does nothing. Errors shown inline in the bar, never sent to the pane. Result is never sent without a second Enter.
- [ ] **Step 6 (verify):** `swift test`; manual with a real key: ↓ "find files over 1GB" → editable command, pane unchanged until Enter.
- [ ] **Step 7:** commit `feat(ai): text-to-command in the command bar`; push.

### Task 8: AI snippet generation

**Files:** Modify `CommandPrompt.swift` (add `snippet` fn), `Tests/BowlineCoreTests/CommandPromptTests.swift`, snippet editor in `Views/Editors.swift`

**Produces:** `CommandPrompt.snippet(request: String, client: ChatClient) async throws -> (label: String, text: String)` — reply format `LABEL: ...\n<body>`; uses `{{name}}` placeholders where input varies.

- [ ] **Step 1: Failing tests:** `testSnippetParsesLabelAndBody`; `testSnippetFallsBackToFirstLineLabel` (no `LABEL:` line); `testSnippetKeepsMultilineBody`; `testSnippetStripsFences`.
- [ ] **Step 2:** run → FAIL; **Step 3:** implement; **Step 4:** run → PASS.
- [ ] **Step 5:** Snippet editor gets a wand button + one-line prompt field; fills label/text, user still presses Save. Hidden when no AI key.
- [ ] **Step 6:** commit `feat(ai): snippet generation wand`; push.

### Task 9: Sudo password fill (droppable)

**Files:** Create `Sources/BowlineCore/Autocomplete/SudoPrompt.swift`; Test `Tests/BowlineCoreTests/SudoPromptTests.swift`; Modify `CommandBar.swift`, `AppModel+Autocomplete.swift`

**Produces:** `public enum SudoPrompt { public static func isPrompt(_ cursorLine: String) -> Bool }`

- [ ] **Step 1: Failing tests:** `testSudoPasswordPrompts` (`"[sudo] password for bob: "` and `"Password:"` → true); `testOrdinaryOutputFalse` (`"password.txt  notes"`, `"echo Password: x"` → false); `testNonEnglishNotMatchedIsFalseNotCrash`.
- [ ] **Step 2:** run → FAIL; **Step 3:** implement (anchored regexes on the trimmed line end); **Step 4:** PASS.
- [ ] **Step 5:** App: after a bar-sent command beginning with `sudo`, poll the focused pane's cursor line (≤ 1/s, only while the bar is open); when `isPrompt` is true show a "Fill password" chip. Click types the host's resolved password (via `Resolve`, same source as the askpass broker answers) + `\r`; the text is never added to history, never logged by the app. No stored password → no chip.
- [ ] **Step 6 (verify):** manual against a host with a stored password; `echo "Password:"` doesn't show the chip. If the cursor line can't be read reliably, revert this task, record the ceiling in the notes, and skip it.
- [ ] **Step 7:** commit `feat(app): sudo password fill chip`; push.

### Task 10: Docs and manual check

**Files:** Modify `README.md` (M9 row ✅ + features), create the shipped notes at the bottom of this plan file ("What shipped", "Departures and ceilings", "Manual check").

- [ ] **Step 1:** Fill notes in the M8 plan's format. Record: history is bar-only (shell-typed commands are invisible), path completion needs a live ControlMaster, Task 9 outcome.
- [ ] **Step 2:** Run the spec's manual check list; tick items honestly (unrun = unticked).
- [ ] **Step 3:** commit `docs: M9 notes and README status`; push. Merge `--no-ff` into main and tag `v0.9.0` ("M9 · Autocomplete") only after the manual check passes; then delete merged branch/worktree (per CLAUDE.md).

---

## Self-review

- Spec coverage: bar (4), history + import + save-as-snippet + disable toggle (1,2,5), snippets/options suggestions (3), paths (6), ↓ AI (7), wand (8), password fill (9), alt-screen hide (4), docs/tag (10).
- Types consistent: `scope: String` used in Tasks 1, 4, 5; `Suggestion.Source.path` produced in 6 and declared in 3.
- Ceilings to state in the notes: shell-typed commands aren't in history; no fish; path probe needs a live master.
