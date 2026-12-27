# AI Inside Each Terminal Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the AI tab with one AI chat per terminal pane, floating over the pane and driven from the command bar.

**Architecture:** The chat's state machine moves from `AppModel+AI.swift` into a self-contained `AIChat` in `BowlineCore`, so it can be tested with the existing mocks. Each `TerminalSession` owns one. A card in the pane's overlay shows it; the command bar gains an AI mode that talks to the focused pane's chat.

**Tech Stack:** Swift 6.2, SwiftUI, Observation, Swift Testing, SwiftTerm 1.99.1.

**Spec:** `docs/superpowers/specs/2026-12-27-ai-in-terminal-design.md`

## Global Constraints

- macOS 15+, Swift 6.2 strict concurrency, no new dependencies.
- `AgentLoop`, `ShellPolicy`, `CommandWrap`, `TerminalExecutor` stay unchanged.
- Opening, growing or hiding the chat, and switching Command / AI, never changes the terminal's size.
- No keyboard shortcut on any approval button; Return never approves.
- An approval shows the whole command (it scrolls, never truncates).
- Every task ends with a commit and `git push` on branch `ai-in-terminal`.

## Review Focus

1. The terminal disconnects while an approval waits: the command must not run, now or after a reconnect. (Task 1)
2. Two panes work at once, then one is stopped: the other carries on. (Task 1)
3. Provider changed in Settings while several agents run: only those using the old provider stop. (Task 1)
4. Text streams in while the user types in the bar or edits a command: focus stays there. (Tasks 2, 5)
5. The user types a message, then switches pane: it stays with the first terminal. (Tasks 3, 5)

## Files

| File | Change |
|---|---|
| `Sources/BowlineCore/AI/AIChat.swift` | Create: one chat's state and rules |
| `Tests/BowlineCoreTests/AIChatTests.swift` | Create |
| `Tests/BowlineCoreTests/AgentLoopTests.swift` | Drop `private` from the mocks and helpers `AIChatTests` reuses |
| `Sources/Bowline/AppModel+AI.swift` | Shrinks to glue: settings, open, send, badge |
| `Sources/Bowline/TerminalSession.swift` | Owns `let chat = AIChat()` |
| `Sources/Bowline/Views/AIView.swift` | `git mv` to `AIChatCard.swift`; tab view replaced by the card |
| `Sources/Bowline/Views/AIBar.swift` | Create: the command bar's AI mode |
| `Sources/Bowline/Views/CommandBar.swift` | Command / AI switch |
| `Sources/Bowline/Views/RootView.swift` | Focus fix, card overlay, no AI tab, approval dot on session tabs |
| `AppModel.swift`, `BowlineApp.swift`, `CommandPalette.swift`, `HistoryPanel.swift` | Remove `.ai`, `aiOpen()`, bar mode |

---

### Task 1: `AIChat` in BowlineCore

**Files:** Create `Sources/BowlineCore/AI/AIChat.swift`, `Tests/BowlineCoreTests/AIChatTests.swift`. Modify `Tests/BowlineCoreTests/AgentLoopTests.swift`.

**Interfaces:**
- Consumes: `AgentLoop`, `ChatClient`, `CommandExecutor`, `[ChatItem].apply`, `AISettings.sameProvider(as:)`.
- Produces:

```swift
@MainActor @Observable public final class AIChat {
    public struct PendingApproval: Identifiable { public let id: UUID; public let command: String; public let reply: (Approval) -> Void }
    public private(set) var mode: AIMode              // .ask at start
    public private(set) var items: [ChatItem]
    public private(set) var pendingApproval: PendingApproval?
    public private(set) var busy: Bool
    public private(set) var confirmingFull: Bool
    public var draft: String                          // unsent AI message
    public var hidden: Bool                           // a new approval sets it to false
    public init()
    public func open(defaultMode: AIMode)             // applies the default once, until newChat or sessionEnded
    public func selectMode(_ mode: AIMode)            // .full only sets confirmingFull
    public func confirmFull()
    public func cancelFull()
    public func send(_ text: String, settings: AISettings?, client: (AISettings) -> any ChatClient, executor: any CommandExecutor)
    public func stop()
    public func newChat(defaultMode: AIMode)
    public func sessionEnded()
    public func providerChanged(to settings: AISettings?)
}
```

- [x] **Step 1: Write the failing tests** (`@MainActor @Suite(.timeLimit(.minutes(1)))`; reuse `ScriptedClient`, `FakeTerminal`, `call`, `turn`, `until`, `ok`). Shared setup: `let s = AISettings(preset: .ollama, model: "m")`, chat `c`, client `api`, terminal `t`, and a helper `go(_ c:_ api:_ t:)` that calls `c.send("go", settings: s, client: { _ in api }, executor: t)`.

| Test | Script | Assertions |
|---|---|---|
| `approvedCommandRuns` | `[turn(call("make"))]`, reply `.run("make")` | `t.ran == ["make"]`, `!c.busy` at the end, items are user, command, assistant "done" |
| `chatsAreIndependent` | two chats, each waiting on an approval; `a.stop()` | `!a.busy`, `a.pendingApproval == nil`, `b.pendingApproval != nil`; approving b runs only in b's terminal |
| `disconnectDeniesPendingApproval` | waiting approval; keep `card`; `c.sessionEnded()`; `card.reply(.run("make"))` | `t.ran.isEmpty`, `!c.busy`, `c.mode == .ask`, last item `.notice("Terminal disconnected: the AI stopped")` |
| `sendAfterDisconnectStartsOver` | finish a send, `sessionEnded()`, send again | `api.requests.last` holds only the system and the new user message; earlier items still shown |
| `disconnectLeavesUnusedChatEmpty` | `sessionEnded()` on a new chat | `c.items.isEmpty` |
| `fullNeedsConfirmation` | `selectMode(.full)` | mode still `.ask`, `confirmingFull`; after `confirmFull()` `.full`; `confirmFull()` without a request does nothing |
| `defaultFullAsksAgainAfterNewChatAndDisconnect` | `open(.full)`, `confirmFull()`, `newChat(.full)`; then confirm, `sessionEnded()`, `open(.full)` | each time mode is `.ask` and `confirmingFull` |
| `openKeepsChosenMode` | `open(.ask)`, `selectMode(.safe)`, `open(.ask)` | mode is `.safe` |
| `providerChangeStopsOnlyOldProvider` | a busy with `s`, b busy with settings `n` (model "n"); `providerChanged(to: n)` on both | a not busy with a notice, b still busy |
| `defaultModeChangeStopsNothing` | busy with `s`; `providerChanged(to:)` `s` with `defaultMode = .safe` | still busy |
| `newApprovalUnhides` | `hidden = true` while busy, approval arrives | `!c.hidden` |
| `notConfigured` | send with `settings: nil`, then with an empty model | last item `.notice("Configure a provider in Settings")`, no request |

- [x] **Step 2: Run them** `swift test --filter AIChatTests`. Expected: compile failure, `cannot find 'AIChat' in scope`.
- [x] **Step 3: Implement.** Port the logic of `AIChat` and `aiSend`, `aiMakeLoop`, `aiEndSend`, `aiDropLoop`, `aiNewChat`, `aiSelectMode` from `AppModel+AI.swift` with its comments: the mode mirror, the generation counter, and stop-the-loop-before-denying order must survive. `sessionEnded()` drops the loop, clears `confirmingFull`, forgets that a default was applied, and adds the notice only if there are items. System prompt moves over unchanged. The app keeps its own `AIChat` until Task 3 (its module's type wins there).
- [x] **Step 4: Run** `swift test --filter "AIChatTests|AgentLoopTests"`. Expected: all pass. Then `swift build`: no errors.
- [x] **Step 5: Commit** `feat(core): AIChat, one self-contained AI chat` and push.

### Task 2: The terminal takes focus only when it becomes active

**Files:** Modify `Sources/Bowline/Views/RootView.swift` (`TerminalHost`).

**Interfaces:** Produces: `TerminalHost` never moves focus on an ordinary update.

- [x] **Step 1:** Give `TerminalHost` a `Coordinator` with `var wasActive = false`. In `updateNSView`, schedule the existing focus grab only when `isActive && !wasActive`, then store `isActive`. A rebuilt container has a new coordinator, so a moved pane still gets focus.
- [x] **Step 2:** `swift build`, no errors. No unit test: it is AppKit focus, covered by Task 5's manual check.
- [x] **Step 3: Commit** `fix(app): terminal takes focus only when its pane becomes active` and push.

### Task 3: Chat per session, card in the pane, no AI tab

**Files:** Modify `TerminalSession.swift`, `AppModel.swift`, `AppModel+AI.swift`, `AppModel+Autocomplete.swift`, `RootView.swift`, `BowlineApp.swift`, `CommandPalette.swift`, `HistoryPanel.swift`, `CommandBar.swift`. Move `AIView.swift` to `AIChatCard.swift`. Create `AIBar.swift`.

**Interfaces:**
- Consumes: Task 1's `AIChat`.
- Produces:

```swift
// TerminalSession
let chat = AIChat()
// AppModel
enum BarMode { case command, ai }
var barMode: BarMode                                  // .command at start
var barFocusRequest: Int                              // bumped by aiOpen(), so an open bar takes focus
func aiOpen()                                         // focused pane: AI mode, show bar, chat.open(default); beeps without a tab
func aiSend(_ text: String, in session: TerminalSession)   // only while .running
func aiStop(_ session: TerminalSession)               // ends the send, or one Ctrl-C to a left-over command
func aiReleaseTerminal(_ session: TerminalSession)    // not while busy
func aiWaitingOffscreen(_ tab: TerminalTab) -> Bool
func aiSaveSettings(_ s: AISettings)                  // same key-dropping rule, then providerChanged on every session's chat
// Views
struct AIChatCard: View { let session: TerminalSession }
struct AIBar: View { let session: TerminalSession }
```

- [x] **Step 1: Session and model.** The `.exited` hook and `close(_:)` call `chat.sessionEnded()`. Delete the app's `AIChat`, `ai`, `aiTargets`, `aiTarget`, `aiLabel`, `aiTargetLocked`, `aiSelectTarget`, `aiSessionEnded`, `aiNewChat()` in `init`, and `TabSelection.ai` with every use.
- [x] **Step 2: Card.** Reuse `ChatRow`, `CommandCard`, `ApprovalCard`, the status strip and the http/https-only link rule.
  - `AIChatCard` is an `.overlay(alignment: .bottom)` in `TerminalPane` that takes only the session, so streamed text re-renders the card and not the terminal host. Not shown while the session is exited.
  - Shown when `!items.isEmpty && !hidden`; when hidden, an "AI" button bottom right. Header: "AI", Stop while busy, New Chat, Hide. Hide is disabled while an approval waits.
  - Maximum height: 60% of the pane, or all of it when the pane is under 260 pt. The approval scrolls inside.
  - The red "Full access: commands run without approval" banner is a top overlay, hit testing off, shown whenever mode is `.full`.
  - The Full access alert lives here, titled `Full access on <title>?`, same buttons and message as today, Cancel as the default.
  - Clicking in the card doesn't change the focused pane. The edit field gives up focus when `model.selection` changes.
- [x] **Step 3: Bar.** `CommandBar` gets a leading Command / AI menu bound to `barMode`; Command content is unchanged. AI content is `AIBar`:
  - The text field binds to `session.chat.draft`, so the draft belongs to its terminal. Placeholder `Ask the AI on <title>`.
  - Mode picker as in the old header, including its rebuild when the confirmation closes. Send, or Stop while busy; Send is disabled when the draft is blank or the session isn't running.
  - Return sends and keeps focus; Shift/Option-Return adds a line; input-method handling as in the old composer.
  - Both modes share one fixed bar height. The field grows to 6 lines upward, as a bottom-aligned overlay.
  - Without a provider: "Set up an AI provider to use this" and a `SettingsLink`. With `loadError`: "Vault unavailable".
  - Calls `chat.open(defaultMode:)` on appear, when the focused pane changes, and when its session is running again.
  - The bar's alternate-screen hiding and its hand-over of focus apply in Command mode only.
- [x] **Step 4: Entry points.** Menu "AI" (⇧⌘I, disabled without a tab) and the palette's "AI" (listed only with a tab) call `aiOpen()`. History's "Paste into bar" sets `barMode = .command` first.
- [x] **Step 5: Badge.** `aiWaitingOffscreen(tab)` is true if any pane has a pending approval and either the tab isn't selected or it is zoomed on another pane. In `sessionTabs`, "AI is waiting for approval" wins over "New output".
- [x] **Step 6: Verify.** `swift build` without errors or new warnings; `grep -rnE "AIView|TabSelection\.ai|\.selection = \.ai|model\.ai\b" Sources` prints nothing; `swift test` all pass.
- [x] **Step 7: Commit** `feat(app): AI chat in each terminal replaces the AI tab` and push.

### Task 4: README and notes

**Files:** Modify `README.md`, `CLAUDE.md`, this file.

- [x] **Step 1:** README: the M7 paragraph and roadmap row describe the chat in each terminal and ⇧⌘I through the command bar, instead of an AI tab. Link this plan. `CLAUDE.md`: `AIChat` is in `BowlineCore/AI`, one per `TerminalSession`.
- [x] **Step 2: Commit** `docs: AI lives in each terminal` and push.

### Task 5: Check in the real app

**Files:** none, unless a check fails. Uses a throwaway local OpenAI-compatible server in the scratchpad (Custom preset, `http://127.0.0.1:<port>`) that streams scripted replies, so nothing reaches a real provider. The user's saved AI settings must be put back afterwards; ask before changing them.

- [x] Two split panes: start an agent in each, stop one, the other finishes.
- [x] Type in the bar and in an edited command while another pane streams: every key lands where it was typed.
- [x] Type a message, switch pane, switch back: each pane has its own draft.
- [x] `stty size` is the same before the card opens, with it open, after Hide, and after switching bar mode or writing 6 lines.
- [x] `exit` the shell during an approval, Reconnect: nothing ran, the notice shows, mode is Ask.
- [x] Approval in a zoomed-away pane and in another tab: orange dot. A hidden card reopens.
- [x] Full access asks per terminal, and Return cancels. The banner stays with the card hidden.
- [x] `less` open: Command mode hides, AI mode stays.
- [x] Record what was and wasn't checked at the end of this file, commit, push.

Merging to `main` waits for the user.

## Check results (2026-12-27)

Run in an isolated copy of the app (own folders, fixed test key, fake AI server on localhost, a script sending key and mouse events to its own window), because the user's Bowline was open and shares sockets and vault. All 33 checks passed, covering every item of Task 5, and the 235 unit tests pass.

Not covered, still to try by hand:

- A real provider and an SSH host (local zsh only).
- A real input method (Escape during simulated composition was checked).
- Panes under 260 pt high, where an approval takes the whole pane.

Known limits: the Full access banner covers the terminal's first row; New Chat and disconnects make the model forget, as in M7.

### After the branch review

Fixed, each reproduced first: a late default mode replacing a chosen one; a long draft covering an approval's buttons; same-named terminals in the Full access dialog; no Stop after New Chat with a command still running; Escape during composition closing the bar; and, found while checking, keys going to the shell after opening AI from the palette (intermittent; passed 3 runs of 3 after the fix).

Deferred: a failed auto-reconnect repeats the "Terminal disconnected" notice; in panes of about 260 to 355 pt a very long command pushes the card's header out of view.
