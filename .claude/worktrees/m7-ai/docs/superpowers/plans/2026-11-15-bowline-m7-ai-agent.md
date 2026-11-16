# M7 AI Agent Tab Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** An AI tab where the user chats with an OpenAI-compatible model (OpenRouter, Ollama, LM Studio, custom) that runs shell commands in a chosen terminal session, gated by Ask / Safe / Full access modes.

**Architecture:** All logic that can be pure lives in `BowlineCore/AI/` (settings, command policy, command wrapping/output extraction, SSE chat decoding, the agent loop behind small protocols) and is tested with Swift Testing. `Bowline` adds the glue: a `CommandExecutor` that types into a `TermView` and polls its buffer, a `URLSession` chat client, `AppModel+AI.swift`, and the SwiftUI views.

**Tech Stack:** Swift 6.2, SwiftUI, SwiftTerm 1.99.1 (no new dependencies), `URLSession`, Swift Testing.

**Spec:** `docs/superpowers/specs/2026-11-15-ai-agent-tab-design.md`

## Global Constraints

- macOS 15+, Swift 6.2 strict concurrency, no new package dependencies.
- New vault fields are Optional / `decodeIfPresent` so older vault files keep decoding.
- API key lives only inside the sealed vault document: never in `UserDefaults`, logs, argv or env.
- `http://` endpoints allowed only for `localhost`, `127.0.0.1`, `::1`; everything else must be `https://`.
- Modes: `ask` (default), `safe`, `full`. Safe auto-runs only allowlisted single simple commands; anything doubtful asks.
- Commands are single-line in every mode (newline → rejected back to the model).
- Command timeout default 60 s; output sent to the model truncated to the last 8192 bytes with a truncation note.
- Full access: confirmation names the target session ("Full access on <title>"), asked again when the target changes; no hard-deny list.
- Target session locked per chat; session exit/close aborts the loop.
- Ctrl-C sent only while an AI command is in flight.
- Follow repo conventions: `AppModel+X.swift` extensions, `@Observable`, `@AppStorage` for non-secret prefs. Milestone M7 → tag `v0.7.0` on merge to main (see memory: tag milestone on merge).

## Review Focus

- Safe-mode bypasses: `ls; rm -rf x`, `` ls `rm x` ``, `ls $(rm x)`, `cat a > b`, `find . -delete`, `ls\nrm x`, `ls &`, `ls\trm`: none may classify read-only. (Task 2)
- Model emits a tool call with malformed/partial JSON arguments or no `command` key: loop reports an error to the model and continues, no crash. (Tasks 4, 5)
- Terminal output containing the end-marker text (e.g. `cat` of a log that has it) must not end the command early: nonce is random per run. (Task 3)
- Remote end gone / provider returns 401 or lacks tool support / stream ends mid-tool-call: clear error shown, loop stops cleanly. (Tasks 4, 5)
- Stop pressed while awaiting approval, while streaming, and while a command runs: all three end the loop; only the last sends Ctrl-C. (Task 5)

---

### Task 1: AI settings in the vault

**Files:**
- Create: `Sources/BowlineCore/AI/AISettings.swift`
- Modify: `Sources/BowlineCore/Vault/Models.swift` (`VaultData`: add `public var ai: AISettings?`, init parameter `ai: AISettings? = nil`, `decodeIfPresent` in `init(from:)`)
- Test: `Tests/BowlineCoreTests/AISettingsTests.swift`

**Interfaces:**
- Produces:
  - `public enum AIMode: String, Codable, CaseIterable, Sendable { case ask, safe, full }`
  - `public enum AIPreset: String, Codable, CaseIterable, Sendable { case openRouter, ollama, lmStudio, custom }` with `public var baseURL: String` (`https://openrouter.ai/api/v1`, `http://localhost:11434/v1`, `http://localhost:1234/v1`, `""`) and `public var needsKey: Bool` (true only for openRouter; custom = optional, so false).
  - `public struct AISettings: Codable, Equatable, Sendable { var preset: AIPreset; var baseURL: String; var model: String; var apiKey: String?; var defaultMode: AIMode }` with `public init(preset: AIPreset = .openRouter, baseURL: String? = nil, model: String = "", apiKey: String? = nil, defaultMode: AIMode = .ask)` (baseURL defaults to the preset's).
  - `public func AISettings.endpoint() throws -> URL`: `<baseURL>/chat/completions`, throws `ConfigError` for empty model, unparseable URL, or non-local `http`.

- [ ] **Step 1: Write failing tests**: `decodesVaultWithoutAI` (old JSON → `ai == nil`); `roundTripsAISettings`; `endpointAppendsChatCompletions` (`https://openrouter.ai/api/v1/` and without trailing slash both → `https://openrouter.ai/api/v1/chat/completions`); `allowsHTTPOnlyForLoopback` (parameterised: `http://localhost:11434/v1`, `http://127.0.0.1:1/v1`, `http://[::1]:1/v1` ok; `http://example.com/v1`, `http://192.168.1.5/v1` throw); `rejectsEmptyModel`.
- [ ] **Step 2: Run** `swift test --filter AISettingsTests` → FAIL (types undefined).
- [ ] **Step 3: Implement** the types above in `AISettings.swift`; wire `VaultData`. Reuse the existing `ConfigError` (grep for its cases; add one only if none fits).
- [ ] **Step 4: Run** `swift test --filter AISettingsTests` → PASS; run `swift test` → all pass.
- [ ] **Step 5: Commit** `feat(core): AI provider settings in the vault`

### Task 2: Shell policy (read-only classifier and mode gate)

**Files:**
- Create: `Sources/BowlineCore/AI/ShellPolicy.swift`
- Test: `Tests/BowlineCoreTests/ShellPolicyTests.swift`

**Interfaces:**
- Consumes: `AIMode` (Task 1).
- Produces:
  - `public enum CommandVerdict: Equatable, Sendable { case readOnly, needsApproval, rejected(String) }`
  - `public enum ShellPolicy { public static func classify(_ command: String) -> CommandVerdict }`: `rejected` for empty/whitespace-only or any newline/carriage return; `readOnly` only when the whole string tokenises as ONE simple command whose first token (basename) is in the allowlist (`ls cat head tail wc df du ps uptime whoami id hostname uname pwd echo date stat file grep find`) and the string contains none of `; & | < > ` ` $( ${ \` and a tab-free structure; `find` also needs no `-exec -execdir -delete -ok -fprint -fls`; else `needsApproval`.
  - `public enum Gate: Equatable, Sendable { case run, ask }` and `public func AIMode.gate(for verdict: CommandVerdict) -> Gate`: ask → `.ask`; safe → `.run` only for `.readOnly`; full → `.run`. `.rejected` is handled by the caller before gating.

- [ ] **Step 1: Write failing tests**: `classifiesReadOnly` (`ls -la /var/log`, `df -h`, `cat /etc/hostname`, `grep -rn foo .`, `ps aux`); `classifiesNeedsApproval` (parameterised: `rm -rf x`, `ls; rm x`, `` ls `x` ``, `ls $(x)`, `cat a > b`, `find . -delete`, `find . -exec rm {} +`, `ls &`, `ls | sh`, `sudo ls`, `ls && ls`, `ls\trm x`? is read-only only if tab is plain whitespace in args, so assert `ls\t-l` is `.readOnly` and `ls\t;rm` is `.needsApproval`); `rejectsNewlines` (`"ls\nrm x"`, `"ls\r"`); `rejectsEmpty`; `modeGate` table for the three modes × three verdicts (`.rejected` under any mode is not asked about: assert `gate` returns `.ask` for `.rejected` so it can never auto-run).
- [ ] **Step 2: Run** `swift test --filter ShellPolicyTests` → FAIL.
- [ ] **Step 3: Implement** `classify` and `gate`. Approach: reject newlines first; scan characters for the forbidden set before tokenising (quotes do not exempt them: a quoted `;` just asks); then split on spaces/tabs.
- [ ] **Step 4: Run** `swift test --filter ShellPolicyTests` → PASS.
- [ ] **Step 5: Commit** `feat(core): shell command policy and mode gate`

### Task 3: Command wrapping and output extraction

**Files:**
- Create: `Sources/BowlineCore/AI/CommandWrap.swift`
- Test: `Tests/BowlineCoreTests/CommandWrapTests.swift`

**Interfaces:**
- Produces:
  - `public enum CommandWrap`
  - `public static func nonce() -> String` (12 random alphanumerics)
  - `public static func wrapped(_ command: String, nonce: String) -> String`: the single line typed into the pane: `printf '__BWL_S_<nonce>__\n'; <command>; printf '__BWL_E_<nonce>_%d__\n' $?`.
  - `public struct Extracted: Equatable, Sendable { public var output: String; public var exitCode: Int32; public var truncated: Bool }`
  - `public static func extract(from buffer: String, nonce: String, maxBytes: Int = 8192) -> Extracted?`: `nil` until the end marker *with digits* (`__BWL_E_<nonce>_<digits>__`) appears; output = text after the **last** start marker line up to the end marker, trailing newline trimmed; if over `maxBytes`, keep the last `maxBytes` and set `truncated`. The typed command line (which contains the markers with `%d`/no digits) must never satisfy the end match.

- [ ] **Step 1: Write failing tests**: `wrapsSingleLine` (no `\n` in result, contains command, contains both markers); `extractsOutputAndExit` (buffer built from a typed echo line + start marker + `hello\n` + end marker `_0__` → output `hello`, exit 0); `returnsNilBeforeEndMarker`; `typedEchoDoesNotEndCommand` (buffer containing only the wrapped line, as echoed by the terminal, → nil); `ignoresOtherNonce`; `nonZeroExit` (`_127__`); `logContainingMarkerTextOfOtherRunDoesNotConfuse`; `truncatesToLastBytes` (10 000-byte output → 8192 bytes, `truncated == true`, ends with the real tail).
- [ ] **Step 2: Run** `swift test --filter CommandWrapTests` → FAIL.
- [ ] **Step 3: Implement** with plain string search / one `Regex` for the end marker.
- [ ] **Step 4: Run** `swift test --filter CommandWrapTests` → PASS.
- [ ] **Step 5: Commit** `feat(core): wrap commands with nonce markers and extract output`

### Task 4: Chat protocol: request body, SSE decoding

**Files:**
- Create: `Sources/BowlineCore/AI/Chat.swift`
- Test: `Tests/BowlineCoreTests/ChatTests.swift`

**Interfaces:**
- Produces:
  - `public struct ToolCall: Equatable, Sendable { public var id: String; public var name: String; public var arguments: String }` plus `public var command: String?` (parses `arguments` JSON `{"command": "..."}`; nil if malformed or missing).
  - `public struct ChatMessage: Equatable, Sendable { public enum Role: String, Sendable { case system, user, assistant, tool }; var role: Role; var content: String?; var toolCalls: [ToolCall]; var toolCallID: String? }`
  - `public enum ChatEvent: Equatable, Sendable { case text(String), toolCalls([ToolCall]) }`
  - `public static func ChatRequest.body(model: String, messages: [ChatMessage]) -> Data`: JSON with `stream: true` and the single `run_command` tool (`{"type":"function","function":{"name":"run_command","description":…,"parameters":{"type":"object","properties":{"command":{"type":"string"}},"required":["command"]}}}`), messages in OpenAI wire format (assistant `tool_calls`, tool `tool_call_id`).
  - `public struct SSEDecoder { public init(); public mutating func feed(line: String) throws -> [ChatEvent] }`: handles `data: {...}` lines, ignores blanks/`:` comments, yields `.text` per content delta, accumulates `tool_calls` fragments by `index` (id/name once, `arguments` concatenated) and emits one `.toolCalls` at `finish_reason` or `[DONE]`; throws `ChatError.api(String)` for a `{"error":{"message":…}}` payload.
  - `public enum ChatError: Error, Equatable, Sendable { case api(String), http(Int), truncatedStream }`

- [ ] **Step 1: Write failing tests**: `decodesTextDeltas`; `assemblesToolCallFromFragments` (name in chunk 1, arguments split over 3 chunks → one call with joined JSON); `emitsToolCallsOnDone`; `ignoresKeepAliveComments`; `throwsOnErrorPayload`; `toolCallCommandParsing` (valid, malformed JSON → nil, missing key → nil); `requestBodyContainsToolAndStream` (decode the Data and assert `stream == true`, tools[0].function.name == "run_command"); `requestBodyEncodesToolResultMessage`.
- [ ] **Step 2: Run** `swift test --filter ChatTests` → FAIL.
- [ ] **Step 3: Implement** with `JSONSerialization`/`Codable` as convenient; no third-party code.
- [ ] **Step 4: Run** `swift test --filter ChatTests` → PASS.
- [ ] **Step 5: Commit** `feat(core): OpenAI-compatible chat request and SSE decoder`

### Task 5: Agent loop

**Files:**
- Create: `Sources/BowlineCore/AI/AgentLoop.swift`
- Test: `Tests/BowlineCoreTests/AgentLoopTests.swift`

**Interfaces:**
- Consumes: `AIMode`, `ShellPolicy`, `ChatMessage`, `ChatEvent`, `ChatError`, `ToolCall` (Tasks 1–4).
- Produces:
  - `public protocol ChatClient: Sendable { func stream(messages: [ChatMessage]) -> AsyncThrowingStream<ChatEvent, Error> }`
  - `public struct CommandOutcome: Equatable, Sendable { var output: String; var exitCode: Int32?; var truncated: Bool; var timedOut: Bool }`
  - `public protocol CommandExecutor: Sendable { func run(_ command: String, timeout: Duration) async throws -> CommandOutcome; func interrupt() async; var isAlive: Bool { get async } }`
  - `public enum Approval: Sendable { case run(String), deny }` (`run` carries the possibly edited command)
  - `public enum AgentUpdate: Equatable, Sendable { case assistantText(String), awaitingApproval(command: String), ran(command: String, CommandOutcome), rejected(String), error(String), finished }`
  - `public final class AgentLoop: @unchecked Sendable` (or an actor) with `init(client: ChatClient, executor: CommandExecutor, system: String, mode: @escaping @Sendable () -> AIMode, approve: @escaping @Sendable (String) async -> Approval, timeout: Duration = .seconds(60), onUpdate: @escaping @Sendable (AgentUpdate) -> Void)`, `func send(_ text: String) async` (runs until the model stops calling tools, an error, or stop), `func stop() async`, `var messages: [ChatMessage]`.
- Behaviour: per tool call: no `command` → tool message "invalid arguments" and continue; `.rejected` → tool message with the reason, `.rejected` update; gate `.ask` → `awaitingApproval` then `approve`; `.deny` → tool message "user denied"; edited command is run and the tool message states the command that actually ran; executor not alive before running → `.error` + stop; timeout → tool message says the command may still be running. `stop()` cancels the streaming task, resumes a pending approval as deny, and calls `executor.interrupt()` only if a command is in flight.

- [ ] **Step 1: Write failing tests** with a scripted `ChatClient` and a recording `CommandExecutor` mock: `askModeRequiresApproval` (executor not called until approve returns); `safeModeRunsReadOnlyWithoutAsking` (approve closure fails the test if called); `safeModeAsksForWrites`; `fullModeNeverAsks`; `denyFeedsBackToModel`; `editedCommandRuns` (approve returns `.run("ls -l")` for `ls` → executor saw `ls -l`, tool message mentions `ls -l`); `multilineCommandRejectedInFullMode`; `malformedArgumentsContinueLoop`; `loopEndsWhenNoToolCalls`; `apiErrorEmitsErrorAndStops` (client throws `ChatError.http(401)`); `stopWhileAwaitingApprovalDoesNotInterrupt`; `stopWhileRunningInterrupts`; `deadSessionAbortsLoop`; `timeoutIsReportedToModel`.
- [ ] **Step 2: Run** `swift test --filter AgentLoopTests` → FAIL.
- [ ] **Step 3: Implement** `AgentLoop`. One `Task` per `send`; keep `stop()` idempotent.
- [ ] **Step 4: Run** `swift test --filter AgentLoopTests` → PASS; `swift test` → all pass.
- [ ] **Step 5: Commit** `feat(core): agent loop with approval modes`

### Task 6: Terminal executor and chat client (app glue)

**Files:**
- Create: `Sources/Bowline/AI/TerminalExecutor.swift`, `Sources/Bowline/AI/URLSessionChatClient.swift`
- Test: none beyond compile; manual verification in Task 8 (SwiftTerm views and `URLSession` aren't unit-testable here; the logic they call is covered by Tasks 3–5).

**Interfaces:**
- Consumes: `CommandExecutor`, `CommandOutcome`, `CommandWrap`, `ChatClient`, `SSEDecoder`, `ChatRequest`, `AISettings.endpoint()`.
- Produces:
  - `@MainActor final class TerminalExecutor: CommandExecutor` with `init(session: TerminalSession)`. `run`: guard `session.state == .running`; clear nothing; type `CommandWrap.wrapped(command, nonce:)` + `\r` via the session's `TermView.send(txt:)`; poll `view.getTerminal().getBufferAsData()` decoded as UTF-8 every 150 ms; return when `CommandWrap.extract` is non-nil, or `timedOut: true` at the timeout. `interrupt()` sends `\u{03}`. `isAlive` reflects `session.state`. If SwiftTerm's buffer text proves unreliable for wrapped lines or the alt screen, tap the pty stream instead (spec §10).
  - `struct URLSessionChatClient: ChatClient` with `init(settings: AISettings)`: POST to `settings.endpoint()`, headers `Content-Type: application/json` and, if a key exists, `Authorization: Bearer <key>`; also OpenRouter's optional `X-Title: Bowline`; stream `bytes.lines` into `SSEDecoder`; non-2xx → `ChatError.http(code)` (read a body snippet for `.api` if present); stream ending without `[DONE]`/finish → `ChatError.truncatedStream`.

- [ ] **Step 1: Implement both files** to the signatures above.
- [ ] **Step 2: Run** `swift build` → builds clean, no concurrency warnings.
- [ ] **Step 3: Commit** `feat(app): terminal command executor and streaming chat client`

### Task 7: AppModel AI state

**Files:**
- Create: `Sources/Bowline/AppModel+AI.swift`
- Modify: `Sources/Bowline/AppModel.swift` (add `case ai` to `TabSelection`; stored properties may need to live in the main class: `var aiChats`-style state must be declared in `AppModel` itself, as extensions can't hold stored properties, so add one `var ai = AIChat()` property there)

**Interfaces:**
- Consumes: Tasks 1, 5, 6; `AppModel.session(_:)`, `AppModel.vault`, `AppModel.tabs`.
- Produces:
  - `@MainActor @Observable final class AIChat` with: `var targetID: UUID?`, `var mode: AIMode`, `var items: [ChatItem]` (`enum ChatItem: Identifiable { case user(String), assistant(String), command(String, CommandOutcome?), notice(String) }`), `var pendingApproval: PendingApproval?` (`command: String`, `reply: (Approval) -> Void`), `var busy: Bool`, `var fullAccessConfirmedFor: UUID?`.
  - On `AppModel`: `func aiSend(_ text: String)`, `func aiStop()`, `func aiNewChat()`, `func aiSelectMode(_ mode: AIMode)` (selecting `.full` sets `pendingFullConfirm`; the view shows the alert naming the target and `aiConfirmFull()` completes it; changing `targetID` while in full resets to `.ask` until reconfirmed), `var aiTargets: [TerminalSession]` (running sessions in tab order), and `func aiSaveSettings(_ s: AISettings)` writing `vault.ai`.
  - A target whose session leaves `sessions` or exits → `aiStop()` + a `.notice("Target session closed")`.
  - Builds `AgentLoop` with a system prompt per spec §8 and `mode: { chat.mode }`.

- [ ] **Step 1: Implement** the above. Keep the system prompt a single `static let` string.
- [ ] **Step 2: Run** `swift build` → clean.
- [ ] **Step 3: Commit** `feat(app): AI chat state and agent wiring`

### Task 8: AI tab UI, settings, shortcut

**Files:**
- Create: `Sources/Bowline/Views/AIView.swift`
- Modify: `Sources/Bowline/Views/RootView.swift` (`TabStrip`: an "AI" `TabItem` with `sparkles` icon after SFTP; `body`: `content(for: .ai) { AIView() }`), `Sources/Bowline/Views/SettingsView.swift` (AI section: preset picker, base URL, model, `SecureField` API key, default mode; saving via `model.aiSaveSettings`), `Sources/Bowline/BowlineApp.swift` (View menu item "AI" with `.keyboardShortcut("i", modifiers: [.command, .shift])`; check it doesn't clash with existing shortcuts)

**Interfaces:**
- Consumes: `AIChat`, `AppModel.ai*` (Task 7).
- Produces: `struct AIView: View`: header with target picker (running sessions; "Open Local Terminal" button when none), mode picker (Ask / Safe / Full access), New Chat button; transcript (user bubbles, assistant text, command cards showing command + collapsible output + exit code); approval card (Run / Edit / Deny, inline text field for Edit); red banner while mode is `.full`; Safe-mode footnote ("Read-only commands run automatically. Output is sent to the model provider."); input field with Send, replaced by Stop while `busy`; "Configure a provider in Settings" empty state when `vault.ai` is nil or the model is empty; Full access confirmation alert naming the target.

- [ ] **Step 1: Implement** the view, tab, settings section and menu item.
- [ ] **Step 2: Run** `swift build` → clean; `swift test` → all pass.
- [ ] **Step 3: Manual verification** with `swift run Bowline`: (a) with Ollama running locally, Ask mode: ask "show disk usage" against a Local terminal → approval card → Run → command visible in the terminal, output appears in chat, model answers; (b) Safe mode: `df -h` runs without asking, `touch /tmp/x` asks; (c) Full: confirmation names the target, commands run unasked, banner visible; switching target drops back to Ask; (d) Stop mid-command interrupts it; (e) close the target tab mid-loop → notice shown; (f) SSH host session works the same; (g) OpenRouter with a key works and the key is absent from `~/.bowline` plaintext (grep the vault dir for the key string).
- [ ] **Step 4: Commit** `feat(app): AI tab, settings and shortcut`

### Task 9: Docs and milestone wrap

**Files:**
- Modify: `README.md` (feature list + AI setup: OpenRouter key, Ollama/LM Studio URLs, modes); create `docs/superpowers/notes/` only if the repo's earlier milestones used one (check commit `34b3ab5` for the M6 pattern and mirror it).

- [ ] **Step 1: Update** README and notes following the M6 pattern.
- [ ] **Step 2: Run** `swift test` → all pass.
- [ ] **Step 3: Commit** `docs: M7 AI agent notes and README`
- [ ] **Step 4:** On merge into main (after the user's go-ahead), tag `v0.7.0`, push tags, delete the merged branch and worktree (see memory `tag-milestone-on-merge`).

## Notes

### What shipped

- AI tab (⇧⌘I) beside Vault and SFTP, with settings and a shortcut.
- One OpenAI-compatible client with presets OpenRouter, Ollama, LM Studio and Custom. Plain http is allowed only for localhost, 127.0.0.1 and ::1.
- The API key is stored only in the sealed vault. It is cleared automatically when the preset or the base URL host changes.
- Modes: **Ask** (default, every command needs approval); **Safe** (a read-only allowlist runs automatically, everything else asks; tabs, control characters and newlines are rejected); **Full access** (no approval).
- Full access confirmation names the target, "Full access on <title> (tab n[, pane m])", and asks again when the target changes. There is no hard-deny list, by design.
- The target session is locked per chat.
- Commands are typed into the real terminal pane inside an `eval '...'` wrapper with a random nonce marker, after a space, Ctrl-E and Ctrl-U that clear text left at the prompt (Ctrl-E because bash's Ctrl-U kills only text left of the cursor; the space so bash doesn't ring the bell on an empty line; checked in a pty against bash, bash -o vi, zsh, zsh vi mode and dash). Output is read back from the terminal, only text after the real start marker. That marker's `printf` first erases the screen below the cursor (ESC[J), so tails of older rows below the prompt can't reach the model.
- Stop sends Ctrl-C only while an AI command is in flight. Commands are never typed while the alt screen is up; Stop's Ctrl-C is still sent.
- A command that can't be typed (a previous one still pending, the alt screen up) ends the turn with an error that tells the user and the model why.
- A command that times out keeps the terminal "busy" until its marker appears or the user presses Release. On zsh a Ctrl-C'd command never prints the marker, so one Release click is needed.

### Deviations from the plan

- A timeout pauses the loop (spec §10).
- `ChatItem` is a struct with `id` and `kind`.
- `ShellPolicy` is stricter than planned: tabs and control characters are rejected, and `find`, `date` and `uname` have their own allowlists.
- The wrapper uses `eval`, so `#`, a trailing `&` or `;`, and quotes cannot hang the shell.
- The Settings scene gets the app model environment.

### Known limitations

- If the user's own non-full-screen program (a REPL, a `read` prompt) is in the foreground, AI typing goes to that program's stdin and cannot be detected. Local panes could use a foreground-process check; not done.
- In SSH, mosh, telnet and serial panes the shell cannot be inspected, so an `ssh` into a nested shell is invisible.
- Only bash, zsh and sh are supported. fish is not: the wrapper uses `$?`, which fish rejects.
- The line kill assumes emacs-style keys or a tty line kill: a shell left in vi command mode, or a program that rebinds Ctrl-E or Ctrl-U, may keep text the user left at the prompt.
- The start marker erases the screen below the cursor (ESC[J): anything shown below the prompt is wiped when a command runs.
- Text the user types in the pane while an AI command runs is echoed and captured as output. Spec §5 ("the user's own typing ... is not captured") can't be honoured by reading the terminal buffer.
- `tmux` and other full-screen programs are not supported.
- Safe mode lets the model read any file; the output goes to the provider.
- Safe mode classifies the command text only: the user's aliases, functions or PATH can make an allowlisted name do anything.
- bash prints job-control noise for `cmd &`.
- The system prompt avoids mentioning macOS-only behaviour.
- Chat history is in memory only.

### Manual verification (GUI)

The manual checklist was not executed by the implementers.

**Merge-blocking:** pressing Return in the Full-access alert must Cancel, not confirm. Verify this before merging.
