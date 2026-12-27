# AI inside each terminal: design

Date: 2026-12-27 · Status: draft for review · Replaces the AI tab of `2026-11-15-ai-agent-tab-design.md` (its §2 "AI tab", §5 target picker). Everything else there still holds: modes, policy, command capture, providers.

## Intent
The user doesn't want the AI in a separate place. Each terminal should have its own AI chat, integrated with it. They first asked for auto-accept too, then dropped it: Full access already does that.

## Goals
- Every terminal pane has its own conversation, mode and approvals. Several can work at once.
- One input under the terminal: the command bar (⌘;) switches between Command and AI and talks to the focused pane.
- The chat floats over the lower part of its pane and can be hidden. Commands still run in the real terminal.
- The AI tab and its target picker are gone.

## Non-goals
- Any change to what Ask, Safe and Full access allow, to providers, or to how commands are typed and read back.
- Saved chat history (still memory only). One chat working across several terminals.

## Anti-goals
- A keystroke meant for the chat landing in the shell, or a Return typed anywhere approving a command.
- An approval waiting where the user can't see that it is.
- The terminal resizing (SIGWINCH) because the chat opens, grows or closes.
- A request going to a different terminal than the one the bar names.

## Approaches
- **A. Chat floats over the pane, input in the command bar (picked by the user, after a clickable demo).** Shell text is untouched and survives `clear` and resizes. Cost: covers the bottom of the pane until hidden.
- B. AI text printed into the scrollback. Most integrated, but the shell doesn't know about that text: redraws can overwrite it and `clear` wipes the chat.
- Chat column beside each terminal. Ruled out: a separate panel again.

## Behaviour
**Command bar**
- A Command / AI switch. Command mode is today's bar, unchanged (suggestions, ↓ text-to-command, sudo fill).
- AI mode adds the mode picker (Ask / Safe / Full access) and Send, or Stop while busy. The placeholder names the terminal. Return sends, Shift-Return adds a line. No suggestions, and nothing goes into command history.
- ⇧⌘I opens the bar in AI mode for the focused terminal. The palette's "AI" entry does the same. Both need an open terminal tab.
- After sending to the AI, focus stays in the bar. After a command it goes to the terminal, as today.
- AI mode stays visible on the alternate screen (vim, less), where Command mode hides, so Stop is always reachable.
- With no provider set up, AI mode shows a link to Settings.

**Chat card, in the pane**
- Appears with the first message. Transcript, running / "may still be running" strip (Stop, Release), approval (Deny / Edit / Run), New Chat, Hide.
- Hidden, it is a small "AI" button in the pane's corner. A new approval opens it again.
- Takes about 60% of the pane's height at most; in a very small pane it may fill it, so an approval can always be read in full by scrolling.
- Full access keeps its red banner, shown on that pane even when the card is hidden.

**Lifecycle**
- The chat belongs to its session. Closing the pane stops the agent and discards the chat.
- On disconnect the agent stops, the transcript stays with a notice, and the mode goes back to Ask. After a reconnect the next message starts a new conversation with the model.
- Chats start in the default mode from Settings. If that is Full access, the existing confirmation (naming the terminal) appears when AI is first opened there, and again after New Chat or a reconnect.
- Switching tab or pane doesn't stop an agent. Its tab shows the orange "AI is waiting for approval" dot when the approval isn't on screen (another tab, or another pane zoomed).
- A provider change stops every running agent that used the old one.

## My calls, not yet confirmed
- An unsent AI message stays with its terminal: switching panes shows that pane's own draft.
- Without the AI tab, terminal tabs move one number down: the first is ⌘4 instead of ⌘5.
- In a broadcasting tab the AI still types only into its own pane.

## Builder notes
- `AIChat` moves onto `TerminalSession`. `AppModel.ai*` functions take the session. `targetID`, `aiSelectTarget`, `aiTargets` and `aiTargetLocked` go.
- `aiSaveSettings` and `aiSessionEnded` must handle every chat, not one. `AgentLoop`, `ShellPolicy`, `CommandWrap` and `TerminalExecutor` stay as they are.
- `TerminalHost.updateNSView` takes keyboard focus on every update of the active pane. It must not while the bar or an approval's edit field has it, and streamed text must not re-render the terminal host.
- Transcript rows, command card and approval card from `AIView.swift` are reused; the tab view itself is deleted.
- Tests: core suites must stay green. Checked by hand in the app: two panes working at once, focus while text streams, disconnect during an approval, zoom with a hidden approval, Full access confirmation per terminal.
