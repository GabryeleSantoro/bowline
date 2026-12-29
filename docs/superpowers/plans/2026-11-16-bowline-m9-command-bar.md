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
- [ ] **Step 3:** commit `docs: M9 notes and README status`; push. Merge `--no-ff` into main and tag `v0.9.0` ("M9 · Autocomplete & AI") only after the manual check passes; then delete merged branch/worktree (per CLAUDE.md).

---

## Self-review

- Spec coverage: bar (4), history + import + save-as-snippet + disable toggle (1,2,5), snippets/options suggestions (3), paths (6), ↓ AI (7), wand (8), password fill (9), alt-screen hide (4), docs/tag (10).
- Types consistent: `scope: String` used in Tasks 1, 4, 5; `Suggestion.Source.path` produced in 6 and declared in 3.
- Ceilings to state in the notes: shell-typed commands aren't in history; no fish; path probe needs a live master.

---

## What shipped
- Command bar (Cmd+;) under a terminal pane. It sends the line into the pane's pty and suggests as you type: history, snippets, options of 88 common commands (also after `sudo`, and for two-word commands such as `docker compose`) and paths. It hides while the pane is on the alternate screen (`vim`). A line typed with a leading space is sent but kept out of history.
- History store: sealed with the vault key in `history.sealed` beside the vault, one scope per host, capped at 5000 entries. Only bar-sent commands are recorded.
- Shell history import (zsh and bash) from the History panel's import button. Imported entries sort below real use and never evict real entries at the cap.
- Save as snippet from a history row, and a History tab listing entries.
- Disable autocomplete for the session or for a day (Settings toggle with expiry).
- Path completion, local and remote. Remote goes over the existing ControlMaster only, never opens a new login.
- Down arrow in the bar turns a plain-English request ("find files over 1GB") into an editable command via the AI client. It is never run automatically.
- Snippet wand: describe a snippet, the model fills label and text.
- Sudo password fill chip: when a pane's cursor line is a `[sudo] password for <user>:` or bare `Password:` prompt right after a `sudo` line sent from the bar, a chip offers to type the target host's saved password. It is armed for a limited window (60s), and the prompt must be first seen within 8s of arming. The chip disarms when the prompt is gone or never appeared.

## Departures and ceilings
- History is bar-only: commands typed directly in the shell are invisible to it.
- bash/zsh/sh only, no fish (same as the AI agent).
- Path probe needs a live ControlMaster for that host (no master, no suggestions, and no password prompt). Only absolute or `~/` directories; names with spaces or backslashes in the typed directory are rejected. Control bytes in remote names are dropped. The probe pins the ControlPath and uses `ProxyCommand=/usr/bin/false`, so it fails closed instead of logging in again.
- `{{name}}` snippet variables are not expanded by the app today (README: variables still to come). Wand output keeps them as inert text.
- The OS/shell hint sent to the model is always nil, because no detected OS is stored.
- A `withTools` flag was added to the chat request; the extra tools key still passes through when it is false.
- Sudo fill matches only a cursor line that is exactly `[sudo] password for <user>:` or `Password:` (English only), and only while armed. Other sudo forms do not arm (leading space, `sudoedit`, `FOO=1 sudo`, pipelines). It fills only the target host's password, not jump hops, and the chip does not say whose password it is.
- Task 9 (sudo fill) is droppable per the spec. It shipped, and its real-host check passed.
- Remote path suggestions are printable ASCII only. Sessions run with `-F` and no `SendEnv`, so the remote shell uses the server's default locale, and on a non-UTF-8 (C/POSIX) remote readline's convert-meta turns high-bit bytes into editing commands: U+0145 (C5 85) becomes M-E then M-C-e (shell-expand-line), which strips the backslash escapes before Enter runs the line. Non-ASCII remote names are therefore not offered; local names (this Mac's UTF-8 shell) still are. Bracketed paste as the default was rejected. Text the user or the AI puts in the bar is not filtered this way (only control and format characters are dropped from every bar line).
- Windows OpenSSH with cmd.exe as the default shell is out of scope: cmd.exe ignores the probe's POSIX quoting, so the typed directory text (the user's own, never a listed name) is not inert there.
- Sudo seen-then-gone has no row identity: a `Password:` prompt that was seen, vanished and reappeared cannot be told apart from the original. Narrow, same class as the accepted 8s window.

## Deferred minors
- T1 history store: no schema version; empty scope arrays remain after remove.
- T2 import: CRLF input not split; per-line regex compile; zsh metafied non-ASCII garbled.
- T3 engine: no cross-source dedupe; `Suggestion.id` not unique within a source; unstable sort tie. The app layer works around duplicate ids and whitespace-only input.
- T4 bar: history save runs on the main actor and the file is briefly 0644 before chmod; save silently returns when `logKey` is nil (it reuses the log key); TextField not refocused after the alt screen flips back; Tab is always handled and a row tap does not set the selection.
- T5 import/UI: import count is overstated (leading-space lines skipped) and runs on the main thread; Save as snippet has an empty label, no duplicate check and no feedback; stale expiry UserDefaults key never cleared; "off" wording is session; import always lands in the focused pane's scope; a second import can tie with or outrank the first (cosmetic).
- T6 paths: escaped names do not round-trip and spaces are not tokenised; worst case about 4s, not 2s; cancellation does not kill ssh and there is no in-flight dedupe; failures not cached; `contentsOfDirectory` on the main actor; cache never pruned and relative dirs keyed without cwd; results keyed by text, not pane; `ForwardAgent=no` omitted; a ControlPath containing a space breaks the `-o` arg (fails closed); 3 ssh calls per uncached probe and `-G` not cached; CRLF in a name hides the next; dead `control != none` check.
- T7 text-to-command: stale generating task can clear a newer handle; `clean()` may return a prose line if the model ignores the instruction, truncates multi-line to line 1, and mishandles a single-line fence; no in-progress indicator; `takeDraft` can overwrite the description while prompting; test gaps (generate error path, nil OS).
- T8 wand: fence stripping drops any ``` line in the body; a whole-reply fence breaks LABEL parsing; explicit label is uncapped; Generate overwrites a typed label/text without warning; Return in the request field may trigger the default Save (unverified).
- T9 sudo: arming rule untested inline in the app; chip does not show whose password and no username compare; narrow race when the user also types the password; a prompt wrapped on a narrow pane is missed; check and use read the pane separately.

## Manual check (passed, v0.9.0)
The three items left open below were confirmed by the user in the real app on 2026-12-29 (build 117, before the bar was restyled in `d3de214`). The restyled bar's suggestions, Tab, click and Run were confirmed again on 2026-12-30.

Run 2026-12-29 on a throwaway copy of the app (own bundle id, data and vault), its window in the background, driven by key events sent inside the app and by background clicks. Remote side: a local `sshd` with bash in `LANG=C` and a stand-in `sudo` that checks the password. AI: a local Granite 3B through `llama-server`.

Found and fixed: the suggestion list opened downward over the field; the caret stayed mid-word after accepting a suggestion; a history file that could not be read was overwritten; Return in the wand field could also save (guarded; the double action itself was not reproduced).

⌘; is remapped by macOS to fit the keyboard: on the Italian layout it is ⌘è, as the Terminal menu shows.

Spec items:
- [x] Bar sends a command into a local pane and into an ssh pane; both appear in history; relaunch keeps them.
- [x] Import zsh history; suggestions show it (import called directly, not through the button's file dialog).
- [x] `vim` (alt screen) hides the bar; leaving vim brings it back.
- [x] Down arrow with "find files over 1GB" gives an editable command and does not run it.
- [x] Disable for a day: no suggestions; re-enable works (set in the model, not through the Settings toggle).

Bar behavior:
- [x] Tab and Esc are handled in the bar's text field.
- [x] Focus returns to the terminal after the bar sends, after Esc, and after ⌘; hides it.
- [x] A line with a leading space is sent but not recorded.
- [x] The History tab lists the pane's entries.
- [x] Save as snippet from a history row (right-click menu).
- [x] The terminal does not resize while typing in the bar (suggestion rows are an overlay).
- [x] Clicking a suggestion row drawn over the terminal accepts it; clicks on the terminal outside the rows still reach it.
- [x] After a bar-sent `sudo` on a key-auth host, focus lands in the pane, not the bar.
- [x] `vim` and `git log` sent from the bar accept keys right away.
- [x] ⌘; shows and hides the bar and focus returns to the pane on hide.
- [x] ⌘; works right after opening a terminal in the active app.
- [x] ⌘; does not collide with a system Edit-menu shortcut.
- [x] The bar's `focused = true` wins over `TerminalHost.updateNSView`'s focus grab when the bar appears.

Path completion (ssh pane with a live ControlMaster):
- [x] `ls /etc/ho` suggests `/etc/hosts`-style paths.
- [x] A hostile dir name such as `a b'$(touch x)` is listed inertly: no `x` file is created on the host.
- [x] With no ControlMaster, no suggestions appear and no password prompt shows.
- [x] A hostile remote name like `$(touch x)Ņ` on a `LANG=C` bash host creates nothing and is not even offered.

AI:
- [x] Snippet wand fills label and text (local model, no API key).
- [x] Return in the wand request field does not trigger Save.

Sudo fill (real host with a saved password):
- [x] The chip shows at a `[sudo] password for …:` prompt and fills correctly, by click and by ⌘↩ (stand-in `sudo`).
- [x] The same with the real `sudo` on a real host.
- [x] `echo "Password:"` shows no chip.
- [x] `printf 'Password:'; sleep 30` shows no chip.
- [x] Esc, closing the pane and the alt screen leave no chip behind.
