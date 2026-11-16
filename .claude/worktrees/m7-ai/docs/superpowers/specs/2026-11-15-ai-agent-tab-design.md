# AI agent tab

Date: 2026-11-15 · Status: draft for review · Supersedes D11 of `2026-11-06-bowline-design.md` (Claude-only, command-bar only)

## 1. Intent

The user wants to say what they want done ("check disk usage and clean old logs on this server") and have an AI do it **inside a real terminal session** (local shell or SSH), the way Claude Code works: the model proposes shell commands, the user's chosen *mode* decides whether each one needs approval, and the user watches it run in the actual terminal pane.

The model may be a hosted provider reached through OpenRouter, or a local model on this machine (Ollama, LM Studio).

## 2. Goals, non-goals, anti-goals

**Goals**
- A new top-level **AI tab** beside Vault and SFTP: a chat view plus a target-session picker.
- The AI runs commands by typing them into the chosen terminal session's pty, then reads the output back and continues until done (agent loop with tool calls).
- Three permission modes (§4), switchable at any time, always visible.
- One provider client, OpenAI-compatible chat completions with tool calling and streaming. Presets: OpenRouter, Ollama, LM Studio, Custom (base URL + optional key + model name).
- API keys stored in the sealed vault, never on disk in plaintext, never logged.
- A **Stop** button that cancels the model request and the agent loop at any time (sends Ctrl-C to the pane if a command is in flight).

**Non-goals (v1)**
- Anthropic/OpenAI native (non-compatible) APIs. Their compatible endpoints work through Custom.
- Persisted chat history (memory only; a new chat on each launch).
- File-edit tools, SFTP tools, multi-session orchestration, MCP.
- Replacing the planned command-bar "↓ text-to-command" (M9). This feature is separate.

**Anti-goals (failure even if it works)**
- A command running without approval in Ask mode, or a non-read-only command running unapproved in Safe mode, for any reason, including a misparse of the command string.
- API keys in logs, argv, env, UserDefaults or plaintext files.
- Terminal contents sent to the model that the user didn't expect: output of commands the AI itself ran is sent (that is the point); nothing else from the pane (scrollback before the AI started) is sent.
- A hung agent loop that can't be stopped.

## 3. Decisions the user made

- It is a **tab**, like Vault and SFTP.
- Commands run **in the terminal**, visible to the user.
- Providers: **OpenRouter or local AI**.
- Modes **like Claude Code**, including a **Full access** mode.

## 4. Modes

| Mode | Behaviour |
|---|---|
| **Ask** (default) | Every command shows an approval card (Run / Edit / Deny). Nothing runs until approved. |
| **Safe** | Commands that classify as read-only run automatically; everything else asks. |
| **Full access** | Nothing asks. A persistent red banner reads "Full access: commands run without approval". Switching *into* this mode needs a confirmation that names the target session ("Full access on prod-db-1"), asked again whenever the target changes. No hard-deny list: Full access means full access (user decision, 2026-11-15). |

"Read-only" in Safe mode is an **allowlist**, not a denylist: the command must be a single simple command whose program is in a short list (`ls cat head tail wc df du ps top uptime whoami id hostname uname pwd echo date stat file grep find` …) and must contain none of: `;` `&&` `||` `|` backticks `$(` `>` `<` newline, or `find` with `-exec/-delete`. Anything unparseable or not on the list asks. The classifier is pure and unit-tested; anything doubtful → ask. (Pipes into allowlisted programs, e.g. `ps aux | grep x`, are the first extension to consider; left to the builder to decide whether to include, default exclude.)

## 5. How commands run (the part that needs care)

- The AI tab holds a *target* `TerminalSession` (picker lists open terminal tabs/panes; if none, a button opens a local terminal). Sessions that exited can't be targeted.
- To run a command the app types it into the pane (`TermView` / SwiftTerm send) followed by Enter, wrapped so completion and exit code can be detected, e.g. appending a unique end marker the app recognises in the terminal buffer. Exact mechanism is the builder's call (marker echo vs OSC 133 shell integration vs idle-timeout fallback); requirements: works over SSH with an unknown remote shell (bash/zsh/sh at minimum), returns exit code when possible, has a timeout (default 60 s) after which the model is told the command is still running, and output returned to the model is truncated (default last ~8 KB, noting the truncation).
- The marker must not make the visible command line ugly beyond what is unavoidable; the user's own typing in the pane while a command runs is not captured.
- Output is read from the terminal buffer region between the command and the end marker.
- Only one command in flight per session. The agent loop is sequential.

## 6. Providers and settings

- Settings gain an **AI** section: provider preset, base URL, model, API key (vault-stored), default mode (Ask).
- OpenRouter preset: `https://openrouter.ai/api/v1`. Ollama: `http://localhost:11434/v1`. LM Studio: `http://localhost:1234/v1`. Local presets need no key.
- Local providers are the only plain-HTTP endpoints allowed; any other `http://` URL is refused (key would travel in clear).
- Provider config lives in the vault document as new Optional fields (older vault files must keep decoding, per `ConnectionSettings` convention); the key is inside the sealed document.
- Model name is a free text field (builder may add "fetch models" from `/models` as a nicety).

## 7. Constraints

- Swift 6.2 strict concurrency, macOS 15+, no new dependencies (use `URLSession` and its SSE line streaming; JSON via `Codable`).
- Pure logic (SSE parsing, tool-call assembly, read-only classifier, marker/output extraction, output truncation) lives in `BowlineCore` with tests in `BowlineCoreTests`; views and session glue in `Bowline`.
- Follow existing conventions (AppModel extensions like `AppModel+Forwards.swift`, `@Observable`, `@AppStorage` for non-secret prefs).
- Delivered as milestone **M7** → tag `v0.7.0` per the repo's merge convention.

## 8. System prompt / model context

The model is told: it is operating a shell in the user's terminal; the target's OS/shell if known (probe once via a read-only command, not hardcoded); it has one tool, `run_command(command)`; prefer small non-interactive commands; never run interactive programs (vim, top without `-b`, ssh prompts); report results briefly. Interactive prompts (sudo password, y/n) are not handled in v1: the command times out and the model is told it is waiting for input; the user can type into the pane themselves.

## 9. Left to the builder

- UI layout and styling of the chat (match existing tabs), approval card design, how the picker presents panes.
- Completion-marker mechanism (§5) and timeout/truncation defaults within the stated bounds.
- Allowlist contents beyond the examples; whether to include pipes (default no).
- Streaming implementation details, error display (network down, 401, model lacks tool support → clear message).
- Test strategy for the session glue (mock terminal transport behind a small protocol is fine).

## 10. Calls made by the designer (not yet confirmed by the user)

- **Target is locked per chat.** If the target session exits or its tab closes mid-loop, the loop aborts and the chat says so. Starting a new chat picks a new target.
- **Edited commands:** an edit in the approval card counts as explicit approval of the edited text (no re-classification), and the model is told the command that actually ran.
- **Single-line only, all modes:** commands containing a newline are rejected back to the model. The end marker carries a per-run random nonce so terminal output can't spoof it.
- **Stop / Ctrl-C:** Ctrl-C is sent only while an AI command is in flight. On timeout the loop pauses, the model is told the command may still be running, and the user decides (Stop or let it continue).
- **Output capture:** read through SwiftTerm's `Terminal` buffer API; if it can't distinguish wrapped lines or the alt screen well enough, the builder may tap the pty stream instead.
- **Vault locked or failed to load:** the AI tab shows "unavailable" like the other tabs. Local providers need no key.
- **Safe-mode allowlist** allows reading any file (`cat`, `grep`, `find`). Output goes to the model provider, so with a hosted provider that includes anything readable; the Safe mode footnote in the UI says so.
