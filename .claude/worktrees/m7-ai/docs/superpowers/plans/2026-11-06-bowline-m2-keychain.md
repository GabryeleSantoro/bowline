# Bowline M2 — Keychain Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** SSH keys, identities and certificates live in the sealed vault, sessions authenticate through a private ssh-agent with no prompt, and the known-hosts file gets a screen with import.

**Architecture:** All key handling goes through OpenSSH binaries fed over stdin or askpass, never argv and never a plaintext file: `ssh-keygen` (generate), `ssh-add -` (load and validate), `ssh-agent` (one private agent per app run). Sessions reference keys only by their public half (`IdentityFile <id>.pub` + `IdentityAgent`). Pure logic (models, resolver, known-hosts parser, export script, tool runner, agent wrapper) lives in `BowlineCore` and is tested against the real binaries; the app adds the wiring and the screens.

**Tech Stack:** Swift 6.2 tools, SwiftUI, macOS 15+, CryptoKit (SHA-256 fingerprints), swift-testing, OpenSSH 10.3p1 (`/usr/bin/ssh-keygen`, `/usr/bin/ssh-add`, `/usr/bin/ssh-agent`, `/usr/sbin/sshd` for tests).

**Spec:** `docs/superpowers/specs/2026-11-06-bowline-design.md` (M2 row of §7; D5, D6; §5 "Keychain & auth" rows marked 2, "Identities" and "Known hosts" rows)

## Global Constraints

- Everything in the M1 plan's Global Constraints still holds (no new package dependency; strict concurrency; askpass env names).
- No secret (private key, passphrase, password) in argv, a child environment, a log, or a plaintext file. Keys reach tools over stdin; passphrases over askpass.
- Agent socket: `<run>/agent.sock`. Public key files: `~/Library/Application Support/Bowline/keys/<uuid>.pub`, certificates `keys/<uuid>-cert.pub`, dir 0700, files 0600.
- Session config for a host with a key adds exactly: `IdentityAgent "<run>/agent.sock"`, `IdentityFile "<keys>/<uuid>.pub"`, `CertificateFile "<keys>/<uuid>-cert.pub"` (only with a certificate), `IdentitiesOnly yes`. Hosts without a key render as in M1.
- Older vault files (no `keys`, `identities`, `keyID`, `identityID`) must keep decoding. New fields are Optional or default to `[]`.
- Key types offered: Ed25519 (default), ECDSA P-256/P-384/P-521, RSA 3072/4096.
- Default export path `~/.ssh/authorized_keys`.

## Deviations from the spec (decided by experiments on this machine, 2026-11-06)

1. **Import validation** uses a scratch agent (`ssh-add -`, then `ssh-add -L`) instead of `ssh-keygen -y -f /dev/stdin`. OpenSSH 10.3 refuses a stdin pipe: `Permissions 0660 for '/dev/stdin' are too open`. `ssh-add -` skips that check, reads OpenSSH and legacy PEM keys, and asks for the passphrase through askpass.
2. **Certificates** are written next to the public key and passed with `CertificateFile`. The private key stays in the agent. A cert-only login against sshd with `TrustedUserCAKeys` worked with no prompt, so no temp dir holds the private key.
3. **Generate** never passes `-N` (that is argv). ssh-keygen asks `Enter passphrase for "k" (empty for no passphrase):` and `Enter same passphrase again:` through askpass. With no user passphrase, a random 32-character one is generated and saved on the key, so the temp file is always encrypted (`aes256-ctr`). The result is checked to be encrypted before it is read. An unencrypted result is deleted and the generation fails, because a cancelled askpass makes ssh-keygen fall back to an empty passphrase.
4. **Agent lifetime:** `ssh-agent -a <sock> /bin/cat` with cat's stdin a pipe held by the app, not `-D`. When the app exits or crashes, cat sees EOF and exits, and the agent (which watches its parent) exits within 10 s and removes its socket. No orphan agent keeps keys after a crash.
5. **Identity inheritance:** an identity expands at the level that sets it: its username, password and key fill that level's empty fields, then nearest-level inheritance runs as in M1. This matches the spec whenever the identity is the nearest setter. It differs from a literal "fill after the whole walk" in one case: a host's identity beats a group's username, which is what a user picking an identity on a host expects.
6. **ML-DSA** is not offered: `ssh -Q key` on Apple OpenSSH 10.3 lists no mldsa type. Detection waits for an ssh that has one.
7. **"fs_usage grep" acceptance** needs root, so it stays a manual step (Task 8, step 4). The automated equivalent: Task 3 asserts generated keys are encrypted, and Task 4 asserts sessions reference only `.pub` files and log in through the agent.

## Review Focus

1. A vault saved by M1 (no key or identity fields) must open with every host intact. Pinned in Task 1.
2. A wrong saved passphrase must not loop: ssh-add re-asks with `Bad passphrase, try again for (stdin):`, which must go to the user (or cancel), never be auto-answered. Pinned in Task 2.
3. Importing an encrypted key without its passphrase must fail fast with ssh-add's message, not hang. Pinned in Task 3.
4. A pasted key with CRLF line endings or surrounding whitespace (copied from Windows or a web page) must import. Pinned in Task 3.
5. Exporting to an `authorized_keys` that lacks a trailing newline, or that already has the key, must leave one correct line per key. Pinned in Task 6.

---

### Task 1: Key and identity models, compatible decoding, resolver

**Files:**
- Modify: `Sources/BowlineCore/Vault/Models.swift`, `Sources/BowlineCore/Vault/Resolve.swift`
- Test: `Tests/BowlineCoreTests/ResolveTests.swift`, `Tests/BowlineCoreTests/VaultStoreTests.swift`

**Interfaces:**
- Produces:
  - `struct SSHKey: Codable, Hashable, Identifiable, Sendable { id: UUID; label: String; privateKey: String; publicKey: String /* "type base64" */; passphrase: String? /* nil = ask when loading */; certificate: String?; var keyType: String /* first field of publicKey */ }`, init with defaults `id = UUID()`, `passphrase = nil`, `certificate = nil`.
  - `struct Identity: Codable, Hashable, Identifiable, Sendable { id: UUID; label: String; username: String?; password: String?; keyID: UUID? }`
  - `ConnectionSettings.keyID: UUID?`, `ConnectionSettings.identityID: UUID?` (init params default nil)
  - `VaultData.keys: [SSHKey]`, `VaultData.identities: [Identity]`, with a custom `init(from:)` using `decodeIfPresent ?? []`
  - `ResolvedConnection.key: SSHKey?` (init param `key: SSHKey? = nil`)
  - `VaultData.removeKey(_ id: UUID)` clears `keyID` on hosts, groups and identities. `VaultData.removeIdentity(_ id: UUID)` clears `identityID` on hosts and groups.

- [ ] **Step 1: Write failing tests**

```swift
@Test func decodesM1VaultWithoutKeys() throws {
    let json = #"{"version":1,"groups":[],"hosts":[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","label":"a","address":"a.com","tags":[],"settings":{"port":2222}}]}"#
    let v = try JSONDecoder().decode(VaultData.self, from: Data(json.utf8))
    #expect(v.hosts.count == 1 && v.hosts[0].settings.port == 2222 && v.hosts[0].settings.keyID == nil)
    #expect(v.keys.isEmpty && v.identities.isEmpty)
}
// group username "root"; host identityID → Identity(username "deploy", keyID k) ⇒ username "deploy", key k
@Test func hostIdentityBeatsGroupUsername()
// group identityID → Identity(username "deploy", password "p", keyID k); host username "alice" ⇒ "alice", "p", k
@Test func hostFieldBeatsGroupIdentity()
// host keyID and identityID point at nothing ⇒ key nil, username nil, no crash
@Test func danglingReferencesResolveToNil()
// key referenced by host, group, identity; removeKey ⇒ all three keyIDs nil, keys empty
@Test func removeKeyClearsReferences()
@Test func removeIdentityClearsReferences()
```

- [ ] **Step 2: Run `swift test --filter "ResolveTests|VaultStoreTests"`.** Expected: compile failure (no `SSHKey`).
- [ ] **Step 3: Implement the models and `resolve`.** Map each level's settings through `expandIdentity` (fill `username`, `password`, `keyID` from that level's identity where nil), then take the nearest non-nil per field as in M1. Look up `key` by the resolved `keyID`.
- [ ] **Step 4: Run the same filter.** Expected: PASS, M1 tests included.
- [ ] **Step 5: Commit** `feat(core): keys and identities in the vault model`

### Task 2: Tool runner and askpass policy for key tools

**Files:**
- Create: `Sources/BowlineCore/SSH/Tool.swift`
- Modify: `Sources/BowlineCore/Askpass/Askpass.swift`, `Sources/BowlineCore/SSH/LaunchSpec.swift`
- Test: `Tests/BowlineCoreTests/ToolTests.swift`, `Tests/BowlineCoreTests/AskpassTests.swift`

**Interfaces:**
- Produces:
  - `struct ToolResult: Sendable { status: Int32; stdout: String; stderr: String; func checked() throws -> ToolResult }`, where `checked()` throws `ToolError(message:)` with stderr trimmed (or `"exit <n>"` when stderr is empty) on non-zero status.
  - `struct ToolError: Error, Equatable, CustomStringConvertible { message: String }`
  - `enum Tool { static func run(_ executable: String, _ args: [String], stdin: Data = Data(), environment: [String: String]) async throws -> ToolResult }`, which writes stdin then closes it and drains stdout and stderr concurrently.
  - `AskpassEnv.variables: [String: String]` (the four askpass vars). `Launch.ssh` uses it.
  - `AutoAnswerPolicy.init(passphrase: String?)`: answers every `.passphrase` prompt with it and nothing else. `init(connection:)` is unchanged.
  - `PromptKind.classify`: a last line starting `Enter passphrase` or `Enter same passphrase again` → `.passphrase`.

- [ ] **Step 1: Write failing tests**

```swift
@Test func runPipesStdinAndCapturesOutput() async throws {
    let r = try await Tool.run("/bin/cat", [], stdin: Data("hi".utf8), environment: [:])
    #expect(r.status == 0 && r.stdout == "hi")
}
@Test func checkedThrowsStderr() async throws {
    let r = try await Tool.run("/bin/sh", ["-c", "echo boom >&2; exit 3"], environment: [:])
    #expect(throws: ToolError(message: "boom")) { try r.checked() }
}
@Test func classifiesKeyToolPrompts() {
    #expect(PromptKind.classify("Enter passphrase for \"k\" (empty for no passphrase): ") == .passphrase)
    #expect(PromptKind.classify("Enter same passphrase again: ") == .passphrase)
    #expect(PromptKind.classify("Enter passphrase for (stdin): ") == .passphrase)
    #expect(PromptKind.classify("Bad passphrase, try again for (stdin): ") == .other)
}
@Test func toolPolicyAnswersPassphrasesOnly() {
    var p = AutoAnswerPolicy(passphrase: "pw")
    #expect(p.autoAnswer(.passphrase) == "pw" && p.autoAnswer(.passphrase) == "pw")
    #expect(p.autoAnswer(.password(user: "a", host: "h")) == nil && p.autoAnswer(.other) == nil)
    var none = AutoAnswerPolicy(passphrase: nil)
    #expect(none.autoAnswer(.passphrase) == nil)
}
```

- [ ] **Step 2: Run `swift test --filter "ToolTests|AskpassTests"`.** Expected: compile failure.
- [ ] **Step 3: Implement.** `AutoAnswerPolicy` stores `connection: ResolvedConnection?` and `passphrase: String?`. The password branch is unchanged when `connection` is set.
- [ ] **Step 4: Run the same filter.** Expected: PASS.
- [ ] **Step 5: Commit** `feat(core): tool runner, passphrase auto-answer`

### Task 3: Key generation, import validation, private agent

**Files:**
- Create: `Sources/BowlineCore/SSH/Agent.swift`, `Sources/BowlineCore/Vault/KeyTool.swift`
- Test: `Tests/BowlineCoreTests/KeyToolTests.swift`

**Interfaces:**
- Consumes: `Tool.run`, `ToolResult.checked()`, `ToolError` (Task 2).
- Produces:
  - `enum KeyKind: String, CaseIterable, Identifiable, Sendable { ed25519, ecdsa256, ecdsa384, ecdsa521, rsa3072, rsa4096; var title: String; var keygenArgs: [String] /* ["-t","ed25519"], ["-t","ecdsa","-b","256"], ["-t","rsa","-b","3072"] … */ }`
  - `final class SSHAgent: @unchecked Sendable { let socket: String; static func start(socket: String) async throws -> SSHAgent; func stop(); func add(privateKey: String, environment: [String: String]) async throws; func remove(publicKeyFile: String) async throws; func publicKeys() async throws -> [String] /* "type base64" per key, [] when empty */ }`
    - `start`: unlink the socket path, run `/usr/bin/ssh-agent -a <socket> /bin/cat` with stdin a `Pipe` the instance keeps and stdout/stderr null. Poll for the socket up to 2 s, else throw `ToolError(message: "ssh-agent did not start")`. `stop` terminates the process (the agent exits ≤10 s later).
    - `add`: `ssh-add -q -` with stdin `KeyTool.normalize(privateKey)`, env `environment` plus `SSH_AUTH_SOCK=<socket>`, `.checked()`.
  - `enum KeyTool`:
    - `static func generate(_ kind: KeyKind, comment: String, environment: [String: String]) async throws -> (privateKey: String, publicKey: String)`: temp dir 0700 under `FileManager.default.temporaryDirectory`, `ssh-keygen -q <kind.keygenArgs> -C <comment> -f <dir>/k` with stdin empty and the askpass env (no `-N`). Throw `ToolError(message: "generated key was not encrypted")` unless `isEncrypted`. Remove the dir in `defer`. `publicKey` is the first two fields of `k.pub`.
    - `static func publicKey(of privateKey: String, scratchSocket: String, environment: [String: String]) async throws -> String`: start an `SSHAgent` at `scratchSocket`, `add`, return `publicKeys().first`, `stop` in `defer`.
    - `static func isEncrypted(_ privateKey: String) -> Bool`: for OpenSSH format, true when the ciphername after `openssh-key-v1\0` isn't `none`. For PEM, true when it contains `ENCRYPTED`.
    - `static func normalize(_ privateKey: String) -> String`: CRLF → LF, trim whitespace and newlines, append `"\n"`.
    - `static func fingerprint(_ publicKey: String) -> String?`: `"SHA256:" + base64(SHA256(blob))` with `=` padding removed. nil if the second field isn't base64.
    - `static func isValidCertificate(_ text: String) -> Bool`: one line, first field ends with `-cert-v01@openssh.com`, second field base64.

- [ ] **Step 1: Write failing tests.** A helper writes an askpass script into a temp dir (`#!/bin/sh\necho pw`). A cancelling askpass is `/usr/bin/false`. Env: `SSH_ASKPASS`, `SSH_ASKPASS_REQUIRE=force`, `PATH`.

```swift
@Test(arguments: KeyKind.allCases)
func generatesEncryptedKeys(_ kind: KeyKind) async throws {
    let k = try await KeyTool.generate(kind, comment: "t", environment: askpass("pw"))
    #expect(k.privateKey.hasPrefix("-----BEGIN OPENSSH PRIVATE KEY-----") && KeyTool.isEncrypted(k.privateKey))
    #expect(k.publicKey.hasPrefix(["ssh-ed25519", "ecdsa-sha2-nistp", "ssh-rsa"][…kind…]) && k.publicKey.split(separator: " ").count == 2)
}
@Test func generateRefusesUnencryptedResult()      // askpass /usr/bin/false ⇒ throws ToolError("generated key was not encrypted")
@Test func publicKeyOfEncryptedKey()                // generate(pw) ⇒ publicKey(of:) with askpass "pw" == generated publicKey
@Test func encryptedKeyWithoutPassphraseFailsFast() // askpass /usr/bin/false ⇒ throws within 5 s
@Test func importsPEMWithCRLF()                     // ssh-keygen -m PEM -N '' test key, "\n"→"\r\n", leading/trailing spaces ⇒ returns "ssh-rsa …"
@Test func fingerprintMatchesSshKeygen()            // equals field 2 of `ssh-keygen -lf <pub>`
@Test func certificateValidation()                  // "ssh-ed25519-cert-v01@openssh.com AAAA…" true; "ssh-ed25519 AAAA" false; two lines false
@Test func agentAddsListsAndRemoves()               // start → add → publicKeys == [pub] → remove(pub file) → publicKeys == []
```

- [ ] **Step 2: Run `swift test --filter KeyToolTests`.** Expected: compile failure.
- [ ] **Step 3: Implement `Agent.swift` and `KeyTool.swift` per the interfaces.**
- [ ] **Step 4: Run the same filter.** Expected: PASS (RSA 4096 generation takes a second or two).
- [ ] **Step 5: Commit** `feat(core): ssh-keygen/ssh-add/ssh-agent wrappers`

### Task 4: Key-aware session config and end-to-end key login

**Files:**
- Modify: `Sources/BowlineCore/SSH/SSHConfig.swift`, `Sources/BowlineCore/SSH/RuntimePaths.swift`, `Sources/BowlineCore/Vault/KeyTool.swift`
- Test: `Tests/BowlineCoreTests/SSHConfigTests.swift`, `Tests/BowlineCoreTests/KeyLoginTests.swift`

**Interfaces:**
- Consumes: `SSHKey`, `ResolvedConnection.key` (Task 1). `SSHAgent`, `KeyTool.generate` (Task 3).
- Produces:
  - `RuntimePaths.agentSocket` (`run/agent.sock`), `.keysDir` (`support/keys`), `.publicKeyFile(for: UUID) -> URL` (`keys/<uuid>.pub`), `.certificateFile(for: UUID) -> URL` (`keys/<uuid>-cert.pub`). `prepare()` also creates `keysDir` (0700).
  - `SSHConfig.render`: when `c.key != nil`, emits the four Global Constraints lines right after `User`.
  - `KeyTool.writePublicFiles(for key: SSHKey, paths: RuntimePaths) throws`: writes `publicKey + "\n"`, writes the certificate when set and removes a stale cert file when not, mode 0600.

- [ ] **Step 1: Write failing tests**

```swift
@Test func rendersAgentIdentity() throws  // key with certificate ⇒ contains the 4 lines with quoted "…/Application Support/Bowline/keys/<uuid>.pub"; key without cert ⇒ no CertificateFile; no key ⇒ none of the 4
@Test func sshResolvesKeyOptions() throws // ssh -G: identityagent, identityfile, certificatefile end with the expected paths; identitiesonly yes
// KeyLoginTests (serialized): unprivileged /usr/sbin/sshd -D on 127.0.0.1:<random 20000…40000>, StrictModes no, UsePAM no,
// PasswordAuthentication no, AuthorizedKeysFile <tmp>/authorized_keys, TrustedUserCAKeys <tmp>/ca.pub; the host key pre-seeded in
// paths.knownHosts as "[127.0.0.1]:<port> <host pub>". Runs ssh -F <rendered> <alias> echo OK with SSH_ASKPASS=/usr/bin/false
// and SSH_ASKPASS_REQUIRE=force, so any prompt fails the test.
@Test func keyOnlyHostConnectsWithoutPrompt() async throws   // generated key in authorized_keys, loaded via SSHAgent ⇒ stdout "OK"
@Test func certificateOnlyHostConnectsWithoutPrompt() async throws // key NOT in authorized_keys, cert from `ssh-keygen -s ca -I t -n $USER -V +1h` ⇒ "OK"
```

- [ ] **Step 2: Run `swift test --filter "SSHConfigTests|KeyLoginTests"`.** Expected: FAIL.
- [ ] **Step 3: Implement.** The `run` dir for the test must stay short (`/tmp/bwk-<8 hex>`), because the agent socket and ControlPath live in it.
- [ ] **Step 4: Run the same filter.** Expected: PASS.
- [ ] **Step 5: Commit** `feat(core): sessions authenticate through the private agent`

### Task 5: Known hosts parser and editor

**Files:**
- Create: `Sources/BowlineCore/SSH/KnownHosts.swift`
- Test: `Tests/BowlineCoreTests/KnownHostsTests.swift`

**Interfaces:**
- Consumes: `KeyTool.fingerprint` (Task 3).
- Produces:
  - `struct KnownHostEntry: Identifiable, Equatable, Sendable { id: Int /* 0-based line index */; marker: String? /* "@cert-authority" | "@revoked" */; hosts: String /* raw field */; keyType: String; key: String; var isHashed: Bool /* hosts starts "|1|" */; var fingerprint: String?; var target: KnownHostTarget? }`
  - `struct KnownHostTarget: Equatable, Sendable { address: String; port: Int? }`: the first comma-separated host that isn't hashed and has no `*`, `?` or `!`. `[h]:p` → `(h, p)`. nil when there's a marker or no such host.
  - `enum KnownHosts { static func parse(_ text: String) -> [KnownHostEntry]; static func removing(_ ids: Set<Int>, from text: String) -> String; static func merging(_ incoming: String, into text: String) -> (text: String, added: Int) }`. Merge dedupes on (marker, hosts, keyType, key), skips comments, blanks and malformed lines, and adds a separating newline when `text` lacks a trailing one.

- [ ] **Step 1: Write failing tests** on this fixture (line indices 0–6):

```
# comment
example.com,10.0.0.1 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl

|1|F1E1KeoE/eEWhi10WpGv4OdiO6Y=|3988QV0VE8wmZL7suNrYQLITLCg= ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQ
[db.local]:2222 ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTY=
@cert-authority *.corp ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl
malformed
```

```swift
@Test func parsesEntries()          // ids == [1, 3, 4, 5]; entry 3 isHashed; entry 5 marker "@cert-authority" and target nil
@Test func targets()                // 1 ⇒ ("example.com", nil); 4 ⇒ ("db.local", 2222); 3 ⇒ nil
@Test func removingKeepsOtherLinesVerbatim() // removing([4]) == fixture minus line 4, comment and "malformed" intact, trailing newline kept
@Test func mergingAddsOnlyNewEntries()       // merging(fixture + new line, into: fixture) ⇒ added 1; merging into "a b c" (no newline) ⇒ "a b c\n<line>\n"
```

- [ ] **Step 2: Run `swift test --filter KnownHostsTests`.** Expected: compile failure.
- [ ] **Step 3: Implement.** Split on `"\n"` keeping empty lines. A line is an entry when it has ≥3 whitespace-separated fields after an optional `@` marker.
- [ ] **Step 4: Run the same filter.** Expected: PASS.
- [ ] **Step 5: Commit** `feat(core): known_hosts parse/remove/merge`

### Task 6: Export a public key to a host

**Files:**
- Create: `Sources/BowlineCore/SSH/KeyExport.swift`
- Test: `Tests/BowlineCoreTests/KeyExportTests.swift`

**Interfaces:**
- Produces:
  - `KeyExport.defaultPath = "~/.ssh/authorized_keys"`
  - `KeyExport.remoteCommand: String`, the constant `"sh -c '" + script + "'"`. It carries no user data: the path and key arrive on stdin. The script is fixed as follows (no single quotes, POSIX sh, busybox-safe):
    ```
    IFS= read -r p; IFS= read -r k; case "$p" in "~/"*) p="$HOME/${p#??}";; esac; umask 077; mkdir -p "$(dirname "$p")" || exit 1; if [ -f "$p" ] && grep -qF "$k" "$p"; then exit 0; fi; if [ -s "$p" ] && [ -n "$(tail -c 1 "$p")" ]; then echo >> "$p"; fi; printf "%s\n" "$k" >> "$p"
    ```
  - `KeyExport.input(path: String, publicKey: String) throws -> Data` = `"\(path)\n\(publicKey)\n"`. Throws `ConfigError.invalid(field: "path")` when the path is empty, contains a newline or starts with `-`, and `.invalid(field: "publicKey")` when the key contains a newline.

- [ ] **Step 1: Write failing tests.** Each runs `/bin/sh -c KeyExport.remoteCommand` locally with `HOME=<tmp>`, the way ssh runs a remote command.

```swift
@Test func createsSshDirAndFile()          // ~/.ssh is 0700, authorized_keys is 0600 and == "<key>\n"
@Test func secondExportIsANoOp()           // run twice ⇒ one line
@Test func appendsOnANewLine()             // existing "ssh-rsa AAAA old" (no newline) ⇒ "ssh-rsa AAAA old\n<key>\n"
@Test func customAbsolutePath()            // "<tmp>/a/b/keys" created
@Test(arguments: ["", "a\nb", "-x"]) func rejectsBadPath(_ p: String)
@Test func commandHasNoUserDataOrQuotes()  // script part has no "'"; remoteCommand is constant
```

- [ ] **Step 2: Run `swift test --filter KeyExportTests`.** Expected: compile failure.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run the same filter.** Expected: PASS.
- [ ] **Step 5: Commit** `feat(core): authorized_keys export script`

### Task 7: App wiring

**Files:**
- Create: `Sources/Bowline/AppModel+Keychain.swift`
- Modify: `Sources/Bowline/AppModel.swift`, `Sources/Bowline/TerminalSession.swift`

**Interfaces:**
- Consumes: everything from Tasks 1–6.
- Produces (used by Task 8's views):
  - `PendingPrompt.sessionID: UUID?`. The broker's per-token entry becomes `(policy, sessionID: UUID?, subject: String?)`. An unanswered prompt shows the dialog only when `sessionID` names a live session, otherwise it answers nil (cancel). `subject` replaces `(stdin)` in the dialog text (`key “<label>”`).
  - `registerAuth(_ policy: AutoAnswerPolicy, session: UUID?, subject: String? = nil) -> String`, `askpassEnv(token: String) -> AskpassEnv`, `toolEnvironment(token: String) -> [String: String]` (= `Launch.baseEnvironment(process env)` merged with `askpassEnv.variables`).
  - Agent: `SSHAgent.start(socket: paths.agentSocket.path)` in `init`, held as `Task<SSHAgent, Error>`. `shutdown()` stops it.
  - `ensureKeyLoaded(_ key: SSHKey, session: UUID?) async throws`. It writes the public files, awaits the agent and runs `add` with `AutoAnswerPolicy(passphrase: key.passphrase)`. It remembers loaded ids, and dedupes concurrent loads of one key with an in-flight `[UUID: Task<Void, Error>]`.
  - `generateKey(_ kind: KeyKind, label: String, passphrase: String?) async throws -> SSHKey`: an empty passphrase becomes 32 random alphanumerics. Refuses (`ToolError`) when the askpass server failed to start.
  - `importKey(label: String, privateKey: String, passphrase: String?, savePassphrase: Bool) async throws -> SSHKey`: scratch socket `run/scratch-<8 hex>.sock`, stores the `normalize`d key.
  - `upsert(_ key: SSHKey)`, `upsert(_ identity: Identity)`, `deleteKey(_ id: UUID)` (`vault.removeKey`, `ssh-add -d` if loaded, delete the key's files), `deleteIdentity(_ id: UUID)`.
  - `exportKey(_ keyID: UUID, toHost hostID: UUID, path: String, attach: Bool) async throws`: writes the host's config, runs `/usr/bin/ssh -F <conf> <alias> KeyExport.remoteCommand` with stdin `KeyExport.input`, a non-interactive token (`AutoAnswerPolicy(connection:)`, session nil) and `.checked()`. When `attach`, sets the host's `keyID`.
  - `writeSessionConfig(_ c: ResolvedConnection, alias: String, name: String) throws -> URL` (shared by sessions and export; writes the key's public files when `c.key != nil`).
  - `knownHosts() -> [KnownHostEntry]`, `removeKnownHosts(_ ids: Set<Int>) throws`, `importSystemKnownHosts() throws -> Int` (reads `~/.ssh/known_hosts`, writes `paths.knownHosts` atomically with mode 0600).
  - `TerminalSession.start()`: for a connection with a key, prints a dim `— loading key “<label>” —` line, awaits `ensureKeyLoaded(key, session: id)`, then launches. A failure prints the error and sets `.exited(nil)`.

- [ ] **Step 1: Implement per the interfaces.**
- [ ] **Step 2: Run `swift build`.** Expected: builds with no warnings in `Sources/Bowline`.
- [ ] **Step 3: Run `swift test`.** Expected: all PASS.
- [ ] **Step 4: Commit** `feat(app): private agent, key loading, export, known hosts`

### Task 8: Keychain, identities and known-hosts screens

**Files:**
- Create: `Sources/Bowline/Views/KeychainView.swift` (keys list + generate/import/edit/export sheets, identities list + editor), `Sources/Bowline/Views/KnownHostsView.swift`
- Modify: `Sources/Bowline/Views/HostsView.swift` (sidebar section "Keychain" with Keys, Identities and Known Hosts items; `SidebarItem` gains `.keys`, `.identities`, `.knownHosts`; the detail pane switches), `Sources/Bowline/Views/Editors.swift` (Identity and Key pickers in `CredentialFields`, "Inherited" = nil; picking an identity clears that level's username, password and key), `README.md` (Where things live: `keys/`, `agent.sock`)

**Interfaces:**
- Consumes: Task 7's `AppModel` API, `KeyTool.fingerprint`, `KeyTool.isValidCertificate`, `KeyKind`.

- [ ] **Step 1: Build the screens.**
  - Keys: a row shows label, type, fingerprint and a "cert" badge. A header menu offers Generate Key…, Import Key… and Copy All Public Keys. The row menu offers Edit…, Copy Public Key, Export to Host… and Delete….
  - Generate sheet: label, type picker (Ed25519 default), optional passphrase, spinner, inline error.
  - Import sheet: label, private-key text editor that accepts a dropped file or "Choose File…", passphrase, "Save passphrase" toggle (on).
  - Edit sheet: label, passphrase, certificate (validated with `isValidCertificate`).
  - Export sheet: host picker, path (default `KeyExport.defaultPath`), "Use this key for the host" toggle (on), inline error. Work happens inside the sheet and needs no dialogs (non-interactive token). The error copy suggests opening a session first when ssh needs a password the vault doesn't have.
  - Identities: list plus editor (label, username, password, key picker).
  - Known Hosts: list (host or "hashed", type, fingerprint) with Refresh and "Import from ~/.ssh/known_hosts" in the header. The row menu offers New Host from Entry (prefilled `hostDraft`; disabled without a `target`), Copy Fingerprint and Delete.
- [ ] **Step 2: Run `swift build && swift test`.** Expected: PASS.
- [ ] **Step 3: Manual checklist** (`swift run Bowline`):
  1. Generate an Ed25519 key. Export it to a password host (open a session first or have the password saved). Remove the host's password and reconnect: no prompt.
  2. Import an encrypted key without "Save passphrase", then connect: the passphrase dialog names the key. A wrong passphrase gets a second dialog, not a loop.
  3. Known Hosts lists the hosts from step 1. Delete one: the next connect asks to verify again.
  4. Quit the app: `pgrep -fl ssh-agent` shows no Bowline agent within 10 s.
- [ ] **Step 4: Manual acceptance (needs root):** `sudo fs_usage -w -f filesys | grep -E 'ssh-keygen|ssh-add|ssh-agent|Bowline' | grep -iE 'open|write' | grep -vE '\.pub|known_hosts|\.conf|vault\.sealed|\.sock'` while doing checklist 1–2. Expected: only ssh-keygen's temp `k` (encrypted, removed straight away).
- [ ] **Step 5: Commit** `feat(app): keychain, identities, known hosts screens`
