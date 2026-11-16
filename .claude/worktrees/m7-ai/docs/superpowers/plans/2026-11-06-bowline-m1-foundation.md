# Bowline M1 — Foundation Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A daily-usable native macOS SSH client. It has a sealed vault of hosts and groups (with inheritance), SSH and local terminal tabs, native prompts for passwords, host keys and 2FA, and reconnect.

**Architecture:** A SwiftPM package with two targets. `BowlineCore` is pure logic and fully unit-tested. `Bowline` is the SwiftUI app. Sessions run the system `/usr/bin/ssh` inside SwiftTerm's PTY view, using a generated per-session `ssh_config`. Every ssh prompt is routed through the app's own binary in askpass mode, which talks over a unix socket to the app's broker.

**Tech Stack:** Swift 6.4, SwiftUI/AppKit, macOS 15+, SwiftTerm `exact: "1.99.1"`, CryptoKit, Security, swift-testing, OpenSSH 10.3 (system).

**Spec:** `docs/superpowers/specs/2026-11-06-bowline-design.md` (M1 row of §7; decisions D1, D2, D3, D4, D5, D7, D8)

## Global Constraints

- Platform floor `.macOS(.v15)`. Swift tools 6.0. Strict concurrency stays on.
- SwiftTerm is the only package dependency (`exact: "1.99.1"`).
- No secret (password, passphrase, key) appears in argv, in a child environment, in a log, or on disk unsealed.
- Vault file: `~/Library/Application Support/Bowline/vault.sealed`, ChaChaPoly combined format. The previous version is kept as `vault.sealed.bak`. The key comes from Keychain service `app.bowline`, account `vault-key`.
- Runtime dir: `~/.bowline/run` (0700). Falls back to `/tmp/bowline-<uid>` when `run.path.utf8.count > 42` (the ControlPath plus OpenSSH's 17-char temp suffix must fit 103 bytes).
- Host alias in generated configs: `bowline-<uuid lowercased>`.
- ssh is launched as `/usr/bin/ssh -F <run>/sessions/<sessionID>.conf <alias>`.
- Askpass env names: `SSH_ASKPASS`, `SSH_ASKPASS_REQUIRE=force`, `BOWLINE_ASKPASS_SOCK`, `BOWLINE_ASKPASS_TOKEN`.
- Default port 22. `ServerAliveInterval 30`, `ServerAliveCountMax 3`, `ControlPersist 60`, `StrictHostKeyChecking ask`.
- App identity: name "Bowline", bundle id `app.bowline.Bowline`, version `0.1.0`.

## Review Focus

1. A username or address containing a newline, quote, or whitespace (from typing or a future import) must be rejected, never rendered into `ssh_config` (config injection → `ProxyCommand` execution). Pinned in Task 4.
2. IPv6 addresses, including zone ids (`fe80::1%en0`), must reach ssh intact. `%` must be escaped as `%%` in `HostName`. Pinned in Task 4 (verified with `ssh -G`).
3. A wrong stored password must be auto-sent once only. The retry must go to the dialog instead of burning all of ssh's attempts. Pinned in Task 5.
4. An undecryptable or tampered vault file must raise an error and must never be overwritten by an empty vault. Pinned in Task 3 (store) and Task 6 (app refuses to save after a failed load).
5. A group cycle (A→B→A, from a bad edit or bad data) must not hang resolution or the sidebar. Pinned in Task 2.

---

### Task 1: Package scaffold + RuntimePaths

**Files:**
- Create: `Package.swift`, `.gitignore`, `Sources/BowlineCore/SSH/RuntimePaths.swift`, `Sources/Bowline/Entry.swift` (temporary `print`), `Tests/BowlineCoreTests/RuntimePathsTests.swift`

**Interfaces:**
- Produces: `public struct RuntimePaths: Sendable { support, run: URL; vault, vaultBackup, knownHosts, askpassSocket, controlDir, sessionsDir: URL; static func make(home: URL, support: URL, uid: UInt32) -> RuntimePaths; static var standard: RuntimePaths; func prepare() throws }`

- [x] **Step 1: `git init`. Write `Package.swift`** (targets `BowlineCore`, executable `Bowline` depending on `BowlineCore` + `SwiftTerm`, test target `BowlineCoreTests`) and `.gitignore` (`.build/`, `.swiftpm/`, `build/`, `*.app`).
- [x] **Step 2: Write failing tests**

```swift
@Test func shortHomeUsesDotBowline() {
  let p = RuntimePaths.make(home: URL(filePath: "/Users/al"), support: URL(filePath: "/s"), uid: 501)
  #expect(p.run.path == "/Users/al/.bowline/run")
  #expect(p.askpassSocket.path == "/Users/al/.bowline/run/askpass.sock")
  #expect(p.vault.path == "/s/vault.sealed")
}
@Test func longHomeFallsBackToTmp() {
  let p = RuntimePaths.make(home: URL(filePath: "/Users/" + String(repeating: "x", count: 40)), support: URL(filePath: "/s"), uid: 501)
  #expect(p.run.path == "/tmp/bowline-501")
}
@Test func prepareCreatesPrivateDirs() throws { /* make() in a temp dir, prepare(), assert posixPermissions == 0o700 for run, controlDir, sessionsDir */ }
```

- [x] **Step 3: Run** `swift test --filter RuntimePathsTests`. Expected: FAIL (type missing).
- [x] **Step 4: Implement `RuntimePaths`**. `prepare()` creates `support`, `run`, `controlDir` and `sessionsDir` with `.posixPermissions: 0o700` and re-applies 0700 if they already exist.
- [x] **Step 5: Run** `swift test`. Expected: PASS. `swift build`: succeeds (SwiftTerm resolves).
- [x] **Step 6: Commit** `feat: scaffold package and runtime paths`

### Task 2: Vault models + inheritance resolver + filtering

**Files:**
- Create: `Sources/BowlineCore/Vault/Models.swift`, `Sources/BowlineCore/Vault/Resolve.swift`, `Tests/BowlineCoreTests/ResolveTests.swift`

**Interfaces:**
- Produces:
  - `public struct ConnectionSettings: Codable, Hashable, Sendable { var port: Int?; var username: String?; var password: String? }`
  - `public struct Host: Codable, Hashable, Identifiable, Sendable { id: UUID; label: String; address: String; groupID: UUID?; tags: [String]; settings: ConnectionSettings }`
  - `public struct HostGroup: Codable, Hashable, Identifiable, Sendable { id: UUID; label: String; parentID: UUID?; settings: ConnectionSettings }`
  - `public struct VaultData: Codable, Equatable, Sendable { var version: Int = 1; var hosts: [Host]; var groups: [HostGroup] }`
  - `public struct ResolvedConnection: Equatable, Sendable { address: String; port: Int; username: String?; password: String? }`
  - `extension VaultData { func resolve(_ host: Host) -> ResolvedConnection; func ancestors(of groupID: UUID?) -> [HostGroup] /* nearest first, cycle-safe */; func descendantIDs(of groupID: UUID) -> Set<UUID> /* includes self, cycle-safe */; func hosts(inGroup: UUID?, query: String, tags: Set<String>) -> [Host]; var allTags: [String] /* sorted, unique */ }`

- [x] **Step 1: Write failing tests**

```swift
@Test func hostOverridesGroupPerField() {
  let g = HostGroup(label: "prod", settings: .init(port: 2222, username: "ubuntu"))
  let h = Host(label: "web", address: "10.0.0.1", groupID: g.id, settings: .init(username: "root"))
  let r = VaultData(hosts: [h], groups: [g]).resolve(h)
  #expect(r == ResolvedConnection(address: "10.0.0.1", port: 2222, username: "root", password: nil))
}
@Test func nestedGroupsInheritNearestFirst() { /* parent.port=2200, child.port=nil, child.username="a"; host in child → port 2200, username "a" */ }
@Test func defaultsWhenNothingSet() { /* port 22, username nil */ }
@Test func cycleDoesNotHang() {
  var a = HostGroup(label: "a"); var b = HostGroup(label: "b")
  a.parentID = b.id; b.parentID = a.id
  let v = VaultData(hosts: [], groups: [a, b])
  #expect(v.ancestors(of: a.id).count == 2)
  #expect(v.descendantIDs(of: a.id) == [a.id, b.id])
}
@Test func filterByGroupIncludesSubgroups() { /* host in child appears for parent; root (nil) shows all */ }
@Test func filterQueryMatchesLabelAddressUserTagsCaseInsensitive() { }
@Test func tagFilterRequiresAllTags() { /* tags ["db","prod"]: filter {"db"} hit, {"db","eu"} miss */ }
```

- [x] **Step 2: Run** `swift test --filter ResolveTests`. Expected: FAIL.
- [x] **Step 3: Implement.** Memberwise inits with defaults (`id = UUID()`, empty tags/settings). Resolution walks `[host.settings] + ancestors(of: host.groupID).map(\.settings)` and takes the first non-nil per field. `ancestors` stops on a repeated id.
- [x] **Step 4: Run** `swift test`. Expected: PASS.
- [x] **Step 5: Commit** `feat: vault models with group inheritance`

### Task 3: Sealed VaultStore + Keychain key

**Files:**
- Create: `Sources/BowlineCore/Vault/VaultStore.swift`, `Sources/BowlineCore/Vault/Keychain.swift`, `Tests/BowlineCoreTests/VaultStoreTests.swift`

**Interfaces:**
- Consumes: `VaultData`, `RuntimePaths.vault/vaultBackup`
- Produces: `public struct VaultStore: Sendable { init(fileURL: URL, backupURL: URL, key: SymmetricKey); func load() throws -> VaultData; func save(_: VaultData) throws }`, `public enum VaultError: Error, Equatable { case corrupt }`, `public enum Keychain { static func vaultKey() throws -> SymmetricKey }`

- [x] **Step 1: Write failing tests**

```swift
@Test func missingFileLoadsEmpty() throws { #expect(try store().load() == VaultData()) }
@Test func roundTrip() throws { /* save vault with one host incl. password → load equals */ }
@Test func fileIsNotPlaintext() throws { /* save host with password "hunter2" → raw bytes don't contain "hunter2" or the label */ }
@Test func tamperedFileThrowsAndIsUntouched() throws {
  /* save, flip last byte, load → throws VaultError.corrupt; file bytes unchanged after the failed load */
}
@Test func wrongKeyThrows() throws { }
@Test func saveKeepsPreviousAsBackup() throws { /* save v1, save v2 → backup opens to v1 */ }
```

- [x] **Step 2: Run** `swift test --filter VaultStoreTests`. Expected: FAIL.
- [x] **Step 3: Implement.** Encode with `JSONEncoder` (`.sortedKeys`), seal with `ChaChaPoly.seal(_:using:).combined`, and write with `.atomic`. Before writing, copy any existing file over `backupURL`. Any decode or open failure maps to `.corrupt`. `Keychain.vaultKey()` does a `SecItemCopyMatching` for a generic password (`app.bowline` / `vault-key`). If none exists, it `SecItemAdd`s 32 random bytes (`SymmetricKey(size: .bits256)`). No unit test, since this is a thin Security wrapper.
- [x] **Step 4: Run** `swift test`. Expected: PASS.
- [x] **Step 5: Commit** `feat: sealed vault store`

### Task 4: ssh_config renderer + launch specs

**Files:**
- Create: `Sources/BowlineCore/SSH/SSHConfig.swift`, `Sources/BowlineCore/SSH/LaunchSpec.swift`, `Tests/BowlineCoreTests/SSHConfigTests.swift`

**Interfaces:**
- Consumes: `ResolvedConnection`, `RuntimePaths`
- Produces:
  - `public enum SSHConfig { static func alias(for id: UUID) -> String; static func render(_: ResolvedConnection, alias: String, paths: RuntimePaths) throws -> String }`, `public enum ConfigError: Error, Equatable { case invalid(field: String) }`
  - `public struct LaunchSpec: Equatable, Sendable { executable: String; args: [String]; environment: [String: String]; execName: String? }`
  - `public struct AskpassEnv: Sendable { executable: String; socket: String; token: String }`
  - `public enum Launch { static func ssh(configFile: URL, alias: String, askpass: AskpassEnv, base: [String: String]) -> LaunchSpec; static func localShell(_ shell: String, base: [String: String]) -> LaunchSpec; static func baseEnvironment(_ process: [String: String]) -> [String: String] }`

- [x] **Step 1: Write failing tests**

```swift
@Test func rendersCoreOptions() throws {
  let s = try SSHConfig.render(.init(address: "example.com", port: 2222, username: "root", password: "x"), alias: "bowline-a", paths: paths)
  #expect(s.contains("Host bowline-a\n"))
  #expect(s.contains("  HostName example.com\n  Port 2222\n  User root\n"))
  #expect(!s.contains("x\n"))                       // password never rendered
  #expect(s.contains("  ControlPath \"\(paths.controlDir.path)/%C\""))
  #expect(s.contains("  StrictHostKeyChecking ask"))
}
@Test(arguments: ["bad\nProxyCommand evil", "a b", "a\"b", "a'b", "a%b", ""])
func rejectsUnsafeUsername(_ u: String) { #expect(throws: ConfigError.invalid(field: "username")) { try render(user: u) } }
@Test(arguments: ["ex ample.com", "a\nb", "-oProxyCommand=x", ""])
func rejectsUnsafeAddress(_ a: String) { #expect(throws: ConfigError.invalid(field: "address")) { try render(address: a) } }
@Test func sshResolvesRenderedConfig() throws {
  // write render(address: "fe80::1%en0", port: 2200, user: "deploy") to a temp file,
  // run /usr/bin/ssh -G -F <file> bowline-a, parse output
  #expect(out["hostname"] == "fe80::1%en0"); #expect(out["port"] == "2200"); #expect(out["user"] == "deploy")
  #expect(out["serveraliveinterval"] == "30")
}
@Test func sshLaunchCarriesAskpassEnvButNoSecrets() {
  let spec = Launch.ssh(configFile: URL(filePath: "/r/s.conf"), alias: "bowline-a", askpass: .init(executable: "/A/Bowline", socket: "/r/askpass.sock", token: "t"), base: ["HOME": "/Users/al"])
  #expect(spec.executable == "/usr/bin/ssh"); #expect(spec.args == ["-F", "/r/s.conf", "bowline-a"])
  #expect(spec.environment["SSH_ASKPASS_REQUIRE"] == "force"); #expect(spec.environment["TERM"] == "xterm-256color")
}
@Test func baseEnvironmentKeepsAllowListAndDefaultsLang() {
  let e = Launch.baseEnvironment(["HOME": "/h", "SECRET_TOKEN": "s", "PATH": "/bin"])
  #expect(e["SECRET_TOKEN"] == nil); #expect(e["LANG"] == "en_US.UTF-8"); #expect(e["PATH"] == "/bin")
}
@Test func localShellIsLoginShell() { #expect(Launch.localShell("/bin/zsh", base: [:]).execName == "-zsh") }
```

- [x] **Step 2: Run** `swift test --filter SSHConfigTests`. Expected: FAIL.
- [x] **Step 3: Implement.** Username allow-list: non-empty, no whitespace, no control characters, none of `"'\%#`. Address: non-empty, characters in `[A-Za-z0-9._:%\-\[\]]`, and must not start with `-`. Strip brackets from `[v6]`, and escape `%` as `%%` in `HostName`. Quote paths with `"`. Render lines in this order: HostName, Port, User?, UserKnownHostsFile (`"<support>/known_hosts" "~/.ssh/known_hosts"`), StrictHostKeyChecking, ControlMaster auto, ControlPath, ControlPersist 60, ServerAliveInterval 30, ServerAliveCountMax 3. `baseEnvironment` allow-list: HOME, USER, LOGNAME, PATH, SHELL, TMPDIR, LANG, LC_ALL, LC_CTYPE, SSH_AUTH_SOCK. Default LANG to `en_US.UTF-8` and PATH to `/usr/bin:/bin:/usr/sbin:/sbin`.
- [x] **Step 4: Run** `swift test`. Expected: PASS.
- [x] **Step 5: Commit** `feat: ssh config renderer and launch specs`

### Task 5: Askpass — socket, client, classifier, auto-answer policy

**Files:**
- Create: `Sources/BowlineCore/Askpass/UnixSocket.swift`, `Sources/BowlineCore/Askpass/Askpass.swift`, `Tests/BowlineCoreTests/AskpassTests.swift`
- Modify: `Sources/Bowline/Entry.swift` (askpass mode branch)

**Interfaces:**
- Produces:
  - `public struct AskpassRequest: Codable, Sendable { token: String; prompt: String }`, `public struct AskpassResponse: Codable, Sendable { answer: String? }`
  - `public final class AskpassServer: @unchecked Sendable { init(path: String, handler: @escaping @Sendable (AskpassRequest) async -> AskpassResponse) throws; func stop() }`
  - `public enum AskpassClient { static func request(_: AskpassRequest, socketPath: String) throws -> AskpassResponse; static func main(arguments: [String], environment: [String: String]) -> Int32 }`
  - `public enum PromptKind: Equatable, Sendable { case password(user: String, host: String), passphrase, hostKeyConfirm, other }` + `static func classify(_ prompt: String) -> PromptKind`
  - `public struct AutoAnswerPolicy: Sendable { init(connection: ResolvedConnection); mutating func autoAnswer(_ kind: PromptKind) -> String? }`

- [x] **Step 1: Write failing tests**

```swift
@Test func classifiesPrompts() {
  #expect(PromptKind.classify("root@10.0.0.1's password: ") == .password(user: "root", host: "10.0.0.1"))
  #expect(PromptKind.classify("(deploy@db.local) Password: ") == .password(user: "deploy", host: "db.local"))
  #expect(PromptKind.classify("Enter passphrase for key '/k': ") == .passphrase)
  #expect(PromptKind.classify("The authenticity of host 'x (1.2.3.4)' can't be established.\nED25519 key fingerprint is SHA256:abc.\nAre you sure you want to continue connecting (yes/no/[fingerprint])? ") == .hostKeyConfirm)
  #expect(PromptKind.classify("(root@x) Verification code: ") == .other)
}
@Test func storedPasswordSentOnceOnly() {
  var p = AutoAnswerPolicy(connection: .init(address: "10.0.0.1", port: 22, username: "root", password: "pw"))
  #expect(p.autoAnswer(.password(user: "root", host: "10.0.0.1")) == "pw")
  #expect(p.autoAnswer(.password(user: "root", host: "10.0.0.1")) == nil)   // retry → dialog
}
@Test func noAutoAnswerForOtherHostOrKinds() { /* host mismatch → nil; .hostKeyConfirm → nil; no stored password → nil */ }
@Test func socketRoundTrip() async throws {
  let path = "/tmp/bowline-test-\(UUID().uuidString.prefix(8)).sock"
  let server = try AskpassServer(path: path) { req in .init(answer: req.token == "t" ? "ok:" + req.prompt : nil) }
  defer { server.stop() }
  #expect(try AskpassClient.request(.init(token: "t", prompt: "p"), socketPath: path).answer == "ok:p")
  #expect(try AskpassClient.request(.init(token: "bad", prompt: "p"), socketPath: path).answer == nil)
  // socket file mode is 0600
}
@Test func clientMainExitCodes() { /* answer → prints, returns 0; nil → 1; missing socket → 1 */ }
```

- [x] **Step 2: Run** `swift test --filter AskpassTests`. Expected: FAIL.
- [x] **Step 3: Implement.** BSD sockets: `socket(AF_UNIX, SOCK_STREAM)`, unlink any stale path, `bind`, `chmod 0600`, `listen`. Accepts run on a dedicated thread. Each connection reads one `\n`-terminated JSON line (cap 64 KiB), awaits the handler, writes one JSON line, and closes. `AskpassClient.main` builds the prompt from `arguments.dropFirst().joined(separator: " ")` and prints the answer followed by `\n`. Classifier: take the last line for password matching (regexes `^(.+)@(.+)'s password: ?$` and `^\((.+)@(.+)\) [Pp]assword: ?$`). `hostKeyConfirm` = contains "Are you sure you want to continue connecting". Passphrase = has prefix "Enter passphrase". The policy answers a password only when host matches case-insensitively, user matches (or the connection has no user), a password is stored, and it hasn't been used yet.
- [x] **Step 4:** In `Entry.main`, if `BOWLINE_ASKPASS_SOCK` is set, `exit(AskpassClient.main(arguments: CommandLine.arguments, environment: ProcessInfo.processInfo.environment))` before any UI.
- [x] **Step 5: Run** `swift test`. Expected: PASS.
- [x] **Step 6: Commit** `feat: askpass broker plumbing`

### Task 6: App shell, AppModel, vault UI

**Files:**
- Create: `Sources/Bowline/BowlineApp.swift`, `Sources/Bowline/AppModel.swift`, `Sources/Bowline/Views/RootView.swift`, `Sources/Bowline/Views/HostsView.swift`, `Sources/Bowline/Views/Editors.swift`, `Sources/Bowline/Views/SettingsView.swift`
- Modify: `Sources/Bowline/Entry.swift`

**Interfaces:**
- Consumes: Tasks 1–5
- Produces: `@MainActor @Observable final class AppModel { var vault: VaultData /* didSet → debounced save (300 ms) */; var loadError: String?; var sessions: [TerminalSession]; var selection: TabSelection; var prompt: PendingPrompt?; func connect(_ host: Host); func connect(group: UUID); func openLocalTerminal(); func close(_ id: UUID) }`, `enum TabSelection: Hashable { case vault, session(UUID) }`

- [x] **Step 1:** Create `BowlineApp` with a single `Window("Bowline", id: "main")`, a `Settings { SettingsView() }` scene, and commands: Cmd+L local terminal, Cmd+T show Vault + focus search, Cmd+W close current session tab (on the Vault tab, close the window), Cmd+Shift+[ / ] previous/next tab, Cmd+1…9 select tab, Cmd+N new host.
- [x] **Step 2:** `AppModel.init` calls `RuntimePaths.standard.prepare()`, `Keychain.vaultKey()` and `VaultStore.load()`. **On load failure, set `loadError` and disable saving** (Review Focus 4). `RootView` then shows an error screen naming the file, and does not create an empty vault.
- [x] **Step 3:** `HostsView`: `NavigationSplitView`. The sidebar has "All Hosts", a group tree (`OutlineGroup` over children computed from `parentID`), and a Tags section of toggles. The content is a `List(selection:)` of `hosts(inGroup:query:tags:)` with `.searchable`, showing label, `user@address:port` and tag chips. Context menu: Connect, Edit, Duplicate, Copy SSH Command, Delete. Group context menu: Quick Connect, Edit, New Subgroup, Delete (its hosts move to the parent). Return connects. Hosts are draggable onto groups. A toolbar menu offers New Host and New Group.
- [x] **Step 4:** `Editors.swift` holds two sheets with Cancel/Save. `HostEditor` has Label, Address, Port (inherit placeholder), Username, Password (`SecureField`), Group picker and Tags (comma-separated). Save is disabled while address or username fails the Task 4 validators, and inline errors are shown. `GroupEditor` has Label, Parent picker excluding `descendantIDs(of: self)`, and Port/Username/Password defaults.
- [x] **Step 5:** `SettingsView` has a "Local shell" path (default `$SHELL`, else `/bin/zsh`) and a "Font size" stepper (9–24, default 13), both stored with `@AppStorage`.
- [ ] **Step 6: Verify (manual GUI — pending)** `swift build` succeeds. Launch with `swift run Bowline`, create a group and a host, quit, relaunch: the data persists. Corrupt `vault.sealed` with `printf x >>`, relaunch: the error screen shows and the file is unchanged (`shasum` before and after).
- [x] **Step 7: Commit** `feat: app shell and hosts vault UI`

### Task 7: Terminal sessions, tabs, prompts, reconnect

**Files:**
- Create: `Sources/Bowline/TerminalSession.swift`, `Sources/Bowline/Views/TerminalPane.swift`, `Sources/Bowline/Views/TabBar.swift`, `Sources/Bowline/Views/PromptSheet.swift`
- Modify: `Sources/Bowline/AppModel.swift`, `Sources/Bowline/Views/RootView.swift`

**Interfaces:**
- Consumes: `SSHConfig.render`, `Launch.ssh/localShell`, `AskpassServer`, `PromptKind`, `AutoAnswerPolicy`
- Produces: `@MainActor @Observable final class TerminalSession: Identifiable { id: UUID; title: String; hostID: UUID?; state: State /* .running, .exited(Int32?) */; let view: LocalProcessTerminalView; func start(); func terminate() }`, `struct PendingPrompt: Identifiable { id; sessionTitle: String; kind: PromptKind; prompt: String; reply: (String?) -> Void }`

- [x] **Step 1:** `TerminalSession.start()` does the following. For SSH: render the config to `sessionsDir/<id>.conf` (0600) and register a fresh random token → (`AutoAnswerPolicy`, sessionID) in `AppModel`. Then `view.startProcess(executable:args:environment:execName:)` from the `LaunchSpec`, with the askpass executable = `Bundle.main.executablePath`. On `processTerminated`: state = `.exited(code)`, delete the conf file, unregister the token. The title comes from the host label (SSH) or "Local" (shell). The terminal font is `NSFont.monospacedSystemFont(ofSize: fontSize)`.
- [x] **Step 2:** The broker handler in `AppModel` (installed once at init on `askpassSocket`) does three things. Unknown token → `answer: nil`. Policy auto-answer → return it. Otherwise it enqueues a `PendingPrompt` on the main actor and awaits the reply through a continuation.
- [x] **Step 3:** `PromptSheet` handles three cases. `.hostKeyConfirm` shows the full message in monospace with buttons **Cancel** (→ "no") and **Accept & Save** (→ "yes", default). `.password`, `.passphrase` and `.other` show the message plus a `SecureField`, with a "Save password to host" toggle (password kind only; writes `host.settings.password`). Cancel → `nil`. Prompts queue FIFO, one sheet at a time.
- [x] **Step 4:** `TabBar` shows a fixed "Vault" tab, then session tabs (title, a status dot that is green while running and red when exited, a close button), then a "+" menu (Local Terminal, and hosts by label). `RootView` keeps every session view alive in a `ZStack` and shows the selected one (others `opacity(0)` + `allowsHitTesting(false)`). `TerminalPane` is an `NSViewRepresentable` returning `session.view`. When exited, it overlays "Disconnected (exit N)" with **Reconnect** (Return) and **Close** buttons.
- [ ] **Step 5: Verify (manual GUI — pending)** Run `swift run Bowline`. Cmd+L gives a zsh prompt, `echo $TERM` prints `xterm-256color`, and `vim` works. Add host `localhost` (enable Remote Login if available) or any reachable host, then connect. The host-key dialog appears once, the password from the vault is auto-sent, and a wrong saved password shows a dialog on the retry. Close the window during a session: no zombie `ssh` remains (`pgrep -fl bowline-` shows none).
- [x] **Step 6: Commit** `feat: terminal sessions with askpass prompts`

### Task 8: App bundle script

**Files:**
- Create: `scripts/bundle.sh`, `README.md` (build/run instructions only)

- [x] **Step 1:** `scripts/bundle.sh [debug|release]` does the following: runs `swift build -c <cfg>`, assembles `build/Bowline.app/Contents/{MacOS,Resources}`, copies the binary and any `*.bundle` resource bundles from the build dir into `Contents/Resources`, writes `Info.plist` (bundle id, name, version `0.1.0`, `LSMinimumSystemVersion 15.0`, `NSHighResolutionCapable`), and runs `codesign --force --deep -s -`.
- [x] **Step 2: Verify** `scripts/bundle.sh release && open build/Bowline.app` launches. Run `codesign -v build/Bowline.app` → valid. A local terminal works when launched from Finder, so the PATH/LANG defaults are effective.
- [x] **Step 3: Commit** `chore: app bundle script`

---

## Self-review notes

- Spec coverage (M1 row): sealed vault (T3), hosts/groups/tags/search/quick connect/duplicate/copy command (T6), inheritance (T2), SSH + local tabs (T7), askpass password/host key/2FA (T5, T7), manual reconnect (T7), Settings scene (T6), `.app` (T8). The M1 acceptance criteria map to T6 Step 6 and T7 Step 5.
- Deferred on purpose: identities and keys (M2), keep-alive per host (M4), themes (M3). The `ConnectionSettings` fields grow in those milestones as Optionals, so old vaults still decode.
- Added during execution: `scripts/e2e-askpass.sh` runs real ssh → Bowline askpass → broker against a throwaway unprivileged sshd (host-key confirm, passphrase, ControlMaster reuse, unknown-token refusal). Platform floor raised 14 → 15 for SwiftUI `searchFocused`. A quit confirmation was added while sessions are live, and Cmd+W on the Vault tab no longer closes the window when sessions exist.
