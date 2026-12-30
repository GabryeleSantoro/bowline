# M10 Import/export Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Bring hosts in from `~/.ssh`, CSV, PuTTY, MobaXterm and SecureCRT through one preview-and-pick sheet, and write the vault's hosts out as an `ssh_config` or CSV file.

**Architecture:** Each format has one parser in `BowlineCore/Import` that returns an `ImportPreview` (hosts, plus what was skipped and why). `ImportPreview.init` is the only validation point, and `VaultData.apply` the only commit point, so no parser can put an unsafe value in the vault. The app adds one sheet, one model extension and menu items.

**Tech Stack:** Swift 6.2, SwiftUI (macOS 15), Foundation (`XMLDocument`), CryptoKit, `/usr/bin/ssh -G`, swift-testing.

**Spec:** `docs/superpowers/specs/2026-11-06-bowline-design.md`: §5 "Import / export", the PPK row of the key table, §7 row 10. The decisions below fill in what it leaves open.

## Decisions

Calls made while planning. Change any of them before Task 1.

| # | Decision | Why |
|---|---|---|
| 1 | Two menu entries: "From ~/.ssh…" and "From File…". The file's format is detected, not asked for | One panel instead of four |
| 2 | `ssh -G` runs only on `~/.ssh/config`, never on a config the user picks | `Match exec` commands **do run** during `-G` (tested). In the user's own config they already run on every `ssh`; in a stranger's file they would be code execution |
| 3 | **CSV export leaves the Password column empty.** CSV import accepts passwords | Invariant: no secret in a plaintext file |
| 4 | Private keys are never exported. In `ssh_config` a comment names the key | Same invariant |
| 5 | A host already in the vault (same address, port, username, protocol) is listed but unticked | Importing twice must not double the list |
| 6 | An unticked jump host that a ticked host needs is reused from the vault if it is there, otherwise imported too | A chain with a missing hop would silently connect directly |
| 7 | `ProxyCommand` hosts are imported without it, with a visible note | Spec: "reported as skipped". The host itself is still useful |
| 8 | Only keys that ticked hosts use are imported, and only from `~/.ssh/config`. PuTTY, MobaXterm and SecureCRT give Windows paths, which become a note | Unused keys can go through Keychain → Import Key |
| 9 | **Departure from spec:** an encrypted `.ppk` gets an error with the `puttygen` command to run; Bowline does not run `puttygen` itself | Saves a second passphrase path for an optional tool. Unencrypted PPK v2 and v3 convert natively |
| 10 | Passwords stored by SecureCRT and MobaXterm are not imported | Both are encrypted with their own schemes |
| 11 | Port forwards in `~/.ssh/config` and PuTTY become rules with auto-start off. Exports leave rules out | In an exported config every `ssh host` would grab those ports |

## Global Constraints

- No new dependency. Logic and tests in `BowlineCore`; `Bowline` holds UI and file panels only.
- Work on branch `worktree-m10-import-export`. One commit per task, then `git tag -a` the next patch version (`CLAUDE.md`). Never push.
- Secrets never go in argv, the environment or a plaintext file.
- Everything headed for `ssh_config` passes `SSHConfig.validAddress`, `isValidUsername`, `isValidProxy` or `PortForward.argument()`.
- No vault format change: every imported field already exists in `VaultData`.
- Import is disabled while `model.loadError != nil`.
- New tests use swift-testing (`@Test`, `#expect`) with fixtures as string literals in the test file. Keys in fixtures are throwaway and made for the test.

## Review Focus

- **Windows line endings.** Swift treats `"\r\n"` as one `Character`, so splitting on `"\n"` misses it: a CRLF file must import the same as an LF one. Tests in Tasks 3, 4, 5.
- **Excel CSV** (BOM, `;` separator, quoted newlines) must import like a plain one. Test in Task 3.
- **Hostile values** (newline in a username, `-oProxyCommand=…` as an address) must be dropped or skipped, never stored. Test in Task 1.
- **A nested or circular jump chain** (`a` via `b` via `c`; `a` via `a`) must flatten to every hop in order, and must not hang. Test in Task 2.
- **Importing the same source twice** must add no hosts, groups or keys the second time. Tests in Tasks 1 and 9.

## Files

| File | Responsibility |
|---|---|
| `Sources/BowlineCore/Import/ImportPreview.swift` | Types, validation, `VaultData.apply` |
| `Sources/BowlineCore/Import/SSHConfigImport.swift` | Aliases, `ssh -G` output, chains |
| `Sources/BowlineCore/Import/CSVHosts.swift` | CSV read and write |
| `Sources/BowlineCore/Import/ImportFile.swift` | Text decoding, format detection |
| `Sources/BowlineCore/Import/{PuTTYImport,MobaXtermImport,SecureCRTImport}.swift` | One parser each |
| `Sources/BowlineCore/Import/SSHConfigExport.swift` | A portable `ssh_config` |
| `Sources/BowlineCore/Vault/PPK.swift` | Unencrypted `.ppk` → OpenSSH |
| `Sources/Bowline/AppModel+Import.swift`, `Views/ImportSheet.swift` | Panels, commit, sheet |

---

### Task 1: Preview model, validation and commit

**Files:**
- Create: `Sources/BowlineCore/Import/ImportPreview.swift`
- Test: `Tests/BowlineCoreTests/ImportPreviewTests.swift`

**Interfaces:**
- Produces:

```swift
public struct ImportedHost: Identifiable, Equatable, Sendable {
    public var id: UUID, label: String, address: String
    public var port: Int?, username: String?, password: String?, transport: Transport?  // nil = the source didn't say
    public var groupPath: [String], tags: [String]
    public var proxy: String?, forwardAgent: Bool?
    public var jumps: [UUID]          // other ImportedHost ids, first hop first
    public var keyFile: String?       // absolute path
    public var forwards: [PortForward]
    public var notes: [String]        // what didn't carry over, shown in the preview
    public init(id: UUID = UUID(), label: String, address: String, …)  // the rest default to nil / []
}
public struct SkippedImport: Equatable, Sendable { public var name: String, reason: String }
public struct ImportPreview: Equatable, Sendable {
    public private(set) var hosts: [ImportedHost]
    public private(set) var skipped: [SkippedImport]
    public init(hosts: [ImportedHost], skipped: [SkippedImport] = [])  // validates
}
extension VaultData {
    public func existingHost(like host: ImportedHost) -> UUID?
    @discardableResult
    public mutating func apply(_ preview: ImportPreview, selected: Set<UUID>, keys: [String: UUID] = [:]) -> Int
}
```

- [ ] **Step 1: Write the failing tests**
  - `invalidAddressIsSkipped`: addresses `"-oProxyCommand=x"`, `"a\nUser root"` and `""` leave `hosts` empty and give 3 `skipped` entries.
  - `invalidPortIsSkipped`: ports `0` and `70000` are skipped.
  - `badOptionalFieldsAreDroppedWithNote`: username `"a\nProxyCommand x"`, proxy `"ftp://x"` and a forward with `bindPort: 0` → the host stays, all three are gone, `notes.count == 3`.
  - `invalidHopIsDroppedWithNote`: a host whose `jumps` names a skipped host → `jumps == []` and one note.
  - `applyCreatesNestedGroupsOnce`: two hosts with `groupPath: ["Prod", "Web"]` → 2 groups, `Web.parentID == Prod.id`, both hosts in `Web`. With `Prod` already in the vault it is reused.
  - `applyTwiceAddsNothingNew`: after one `apply`, `existingHost(like:)` is non-nil for each host; applying the hosts for which it is nil returns 0 and leaves `hosts` and `groups` unchanged.
  - `sameAddressOtherUserIsNotADuplicate`: `root@h` in the vault, `deploy@h` imported → `existingHost` is nil.
  - `unselectedHopIsImported`: select only A, which jumps through B → returns 2, and A's `jumpHostIDs` equals `[B's vault id]`.
  - `unselectedHopReusesVaultHost`: B is already in the vault → returns 1, and A points at the existing id.
  - `forwardsAndKeysAttach`: `keyFile: "/k"` with `keys: ["/k": id]` sets `settings.keyID`; the forward lands in `vault.forwards` with the new host's `hostID` and `autoStart == false`.
- [ ] **Step 2: Run** `swift test --filter ImportPreview`. Expected: compile failure.
- [ ] **Step 3: Implement.**
  - Validation: a bad address or port skips the host; a bad username, proxy, forward or hop is dropped with a note. Trim whitespace first. An empty label becomes the address.
  - `existingHost` compares against `resolve(host)`: address case-insensitively, port (`nil` = 22, or 23 for telnet), username, transport (`nil` = `.ssh`).
  - `apply` returns the number of hosts added. Set `jumpHostIDs` only when `jumps` is non-empty. Hops are pulled in recursively, with a visited set.
- [ ] **Step 4: Run** `swift test --filter ImportPreview`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(core): import preview, validation and commit into the vault`, then tag.

### Task 2: `~/.ssh/config`

**Files:**
- Create: `Sources/BowlineCore/Import/SSHConfigImport.swift`
- Test: `Tests/BowlineCoreTests/SSHConfigImportTests.swift`

**Interfaces:**
- Consumes: Task 1 types, `Tool.run`, `Launch.baseEnvironment`.
- Produces:

```swift
public enum SSHConfigImport {
    /// Literal names on `Host` lines, in file order, each once, following `Include`.
    public static func aliases(in config: URL, sshDir: URL) -> [String]
    /// One alias from `ssh -G` output. `baseline` is the output for an empty config. `proxyJump` is the raw value.
    static func host(alias: String, output: String, baseline: String, home: URL) -> (host: ImportedHost, proxyJump: String?)
    public static func load(config: URL, sshDir: URL, environment: [String: String]) async throws -> ImportPreview
}
```

Facts checked against OpenSSH 10.5 while planning:

- With nothing configured, `-G` still prints `user <local user>`, `port 22` and six default `identityfile` lines. A value equal to the `/dev/null` baseline therefore means "not set" and becomes `nil`.
- Forwards print as `localforward 8080 [localhost]:80`, `localforward [::1]:8081 [fe80::1]:81`, `localforward [*]:82 [h]:1`, `dynamicforward 1080`. A remote SOCKS forward prints `remoteforward 9000 [socks]:0`, and a unix socket prints its path.
- `ProxyJump none` prints no `proxyjump` line. `ssh://u@h:23` prints as `u@h:23`.
- `identityfile` keeps `~` and `%d` unexpanded, and a path with spaces has no quotes.
- `ssh` resolves a relative `Include` against `~/.ssh`, even with `-F` elsewhere. End-to-end tests must use absolute `Include` paths.

- [ ] **Step 1: Write the failing tests**
  - `aliasesSkipPatterns`: `Host web prod-web`, `Host *.x !y`, `host = "db"`, `Host web`, `# Host no` → `["web", "prod-web", "db"]`.
  - `aliasesFollowIncludes`: relative `Include inc/*.conf` finds hosts under `sshDir`; a file that includes itself terminates.
  - `defaultsAreNotSettings`: output equal to the baseline → `port`, `username`, `keyFile`, `forwardAgent` all nil.
  - `forwardsParse`: the lines above → local 8080→localhost:80, local with bind `::1`, local with bind `*`, dynamic 1080; the `[socks]:0` and unix socket lines each give a note. Bind `*` maps to `bindAddress: "0.0.0.0"`, because `validAddress` rejects `*`.
  - `keyPathExpands`: `~/a b` and `%d/.ssh/k` expand against `home`; `%h` in a path gives a note and no `keyFile`; with several files the first that exists wins.
  - `proxyCommandIsNoted`: `proxycommand nc -x a:1 %h %p` → one note containing `ProxyCommand`, `proxy == nil`.
  - `loadResolvesRealConfig` (real `ssh -G`): `Host *` with `User star`, plus `Host web` with `HostName 10.0.0.5` and `Port 2222` → address `10.0.0.5`, port 2222, username `star`.
  - `chainsFlatten`: `a` jumps `b`, `b` jumps `c` → `a.jumps` is `[c, b]`. `ProxyJump admin@bast:2200,b2` with `bast` not an alias → an extra host labelled `admin@bast:2200`, username `admin`, port 2200. `a` jumping through `a` finishes with `jumps == []`.
  - `brokenConfigThrows`: `Port abc` → `load` throws a `ToolError` whose message contains `Bad port`.
- [ ] **Step 2: Run** `swift test --filter SSHConfigImport`. Expected: compile failure.
- [ ] **Step 3: Implement.**
  - Call `/usr/bin/ssh` with `["-G", "-F", config.path, "--", alias]`. Resolve one name that isn't in the file first, through `.checked()`, so a broken config fails once with ssh's own message. After that, an alias that fails becomes a `skipped` entry.
  - Expand includes with `glob(3)`, depth limit 16 (OpenSSH's own).
  - Only the first hop's own `ProxyJump` is prepended, recursively: that is what ssh does, and Bowline ignores a hop's own chain.
  - A hop written `user@host:port` is resolved with `-G` on `host`, then the user and port override.
- [ ] **Step 4: Run** `swift test --filter SSHConfigImport`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(core): read hosts, chains and forwards from ~/.ssh/config`, then tag.

### Task 3: CSV in and out

**Files:**
- Create: `Sources/BowlineCore/Import/CSVHosts.swift`
- Test: `Tests/BowlineCoreTests/CSVHostsTests.swift`

**Interfaces:**
- Consumes: Task 1 types.
- Produces:

```swift
public enum CSVHosts {
    public static let header = ["Groups", "Label", "Tags", "Hostname/IP", "Protocol", "Port", "Username", "Password"]
    public static var template: String { get }                 // the header row alone
    public static func parse(_ text: String) throws -> ImportPreview
    public static func render(_ vault: VaultData) -> String    // Password always empty
    static func rows(_ text: String) -> [[String]]             // RFC 4180
}
```

These column names are meant to match Termius's template, but its documentation doesn't list them. Matching is therefore loose: case-insensitive, any order, `Hostname/IP` also as `hostname`, `host`, `address` or `ip`, `Groups` also as `group`, `Label` also as `name`. Only the address column is required.

- [ ] **Step 1: Write the failing tests**
  - `rowsHandleQuoting`: `a,"b,1","say ""hi""","x\ny"` → 4 fields with those exact contents.
  - `crlfEqualsLF`: the same document with `\r\n` and `\n` gives equal `rows`.
  - `excelVariant`: BOM + `;` separators + CRLF parses to the same hosts as the plain file.
  - `parsesTemplateColumns`: `Prod/Web,web1,"a,b",10.0.0.1,ssh,2222,root,pw` → `groupPath == ["Prod","Web"]`, `tags == ["a","b"]`, port 2222, password `pw`.
  - `blankCellsMeanInherit`: empty Port, Protocol and Username → nil.
  - `badRowsAreSkippedWithLineNumber`: Port `abc` and Protocol `rdp` → 2 skipped, reasons naming the value and the row number; the good row still imports.
  - `missingAddressColumnThrows`: header `foo,bar` → `ToolError`.
  - `exportHasNoPassword`: a vault host, a group and an identity with password `s3cret` → `render` doesn't contain `s3cret`.
  - `roundTrip`: groups two deep (one named `a/b`), tags, a label with a comma and a quote, mosh and telnet hosts → `render`, `parse`, `apply` into an empty vault → same labels, addresses, resolved ports, usernames, transports, tags and group paths.
- [ ] **Step 2: Run** `swift test --filter CSVHosts`. Expected: compile failure.
- [ ] **Step 3: Implement.** Scan `unicodeScalars`, not `Character`s. The separator is whichever of `,` `;` tab appears most in the first line outside quotes. A `/` inside a group name is written `\/`, and a backslash `\\`. `render` writes resolved values, CRLF line ends.
- [ ] **Step 4: Run** `swift test --filter CSVHosts`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(core): import and export hosts as CSV`, then tag.

### Task 4: PuTTY, text decoding and format detection

**Files:**
- Create: `Sources/BowlineCore/Import/ImportFile.swift`, `Sources/BowlineCore/Import/PuTTYImport.swift`
- Test: `Tests/BowlineCoreTests/PuTTYImportTests.swift`

**Interfaces:**
- Consumes: Task 1 types, `CSVHosts.parse`.
- Produces:

```swift
public enum ImportFile {
    public static let maxBytes = 20 * 1024 * 1024
    public static func decode(_ data: Data) -> String                 // CRLF → LF, BOM removed
    public static func parse(_ data: Data) throws -> ImportPreview    // detects the format
}
public enum PuTTYImport { public static func parse(_ text: String) -> ImportPreview }
```

`regedit` writes UTF-16LE with a BOM. A session looks like this:

```
[HKEY_CURRENT_USER\Software\SimonTatham\PuTTY\Sessions\my%20server]
"HostName"="admin@10.0.0.1"
"PortNumber"=dword:00000016
"Protocol"="ssh"
```

| Value | Meaning |
|---|---|
| `UserName` | Username. Wins over `user@` in `HostName` |
| `PublicKeyFile` | Windows path → note |
| `AgentFwd` | dword 1 = forward the agent |
| `ProxyMethod` | dword 0 none, 1 SOCKS4, 2 SOCKS5, 3 HTTP; anything else → note. With `ProxyHost`, `ProxyPort`; a `ProxyUsername` → note |
| `PortForwardings` | `L8080=localhost:80,R9000=h:1,D1080=`. Optional `4` or `6` before the letter, optional `bind:` before the port, `\` escapes `=` `,` `\` |

- [ ] **Step 1: Write the failing tests**
  - `decodesUTF16AndCP1252`: the same `.reg` text as UTF-16LE+BOM, UTF-8 and CP1252 (with `é` in the session name) decodes equal, with no `\r`.
  - `parsesSession`: the sample above → label `my server`, address `10.0.0.1`, username `admin`, port 22.
  - `skipsDefaultsAndSerial`: `Default%20Settings` is ignored silently; `"Protocol"="serial"` gives a skipped entry; an empty `HostName` is skipped.
  - `parsesProxyAndForwards`: `ProxyMethod` 2, host `px`, port 1080 → `socks5://px:1080`; the forwards sample → local, remote and dynamic rules.
  - `unescapesStrings`: `"C:\\keys\\a.ppk"` appears in the note as `C:\keys\a.ppk`.
  - `detectsFormats`: a `.reg` header and a CSV header reach the right parser; `"hello"` throws `ToolError("Bowline can't read this file. …")` listing the supported formats; data over `maxBytes` throws.
- [ ] **Step 2: Run** `swift test --filter PuTTYImport`. Expected: compile failure.
- [ ] **Step 3: Implement.** `decode` tries BOMs, then UTF-8, then CP1252. `parse` detects by content: `Windows Registry Editor` or `REGEDIT4` → PuTTY, otherwise CSV. Tasks 5 and 6 add their checks before the CSV fallback.
- [ ] **Step 4: Run** `swift test --filter PuTTYImport`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(core): import PuTTY sessions from a .reg file`, then tag.

### Task 5: MobaXterm

**Files:**
- Create: `Sources/BowlineCore/Import/MobaXtermImport.swift`
- Modify: `Sources/BowlineCore/Import/ImportFile.swift` (a line starting `[Bookmarks`)
- Test: `Tests/BowlineCoreTests/MobaXtermImportTests.swift`

**Interfaces:**
- Produces: `public enum MobaXtermImport { public static func parse(_ text: String) -> ImportPreview }`

An INI file (`.mobaconf`, `.mxtsessions`, `MobaXterm.ini`). Sections other than `[Bookmarks]` and `[Bookmarks_N]` are ignored. `SubRep=A\B` is the folder path; `ImgNum` is not a session. The field layout comes from a [reverse-engineered description of v23.6](https://gist.github.com/Ruzgfpegk/ab597838e4abbe8de30d7224afd062ea). A session:

```
web= #109#0%10.0.0.1%22%root%%-1%-1%%bast__PIPE__b2%22__PIPE__2200%adm__PIPE__%0%0%0%_CurrentDrive_:\k.ppk%%-1%0%0%0%%1080%%0%0%1#MobaFont%10#0# #-1
```

Split the value on `#`: item 1 is the icon number (ignore it), item 2 the settings, split on `%`:

| Index | Meaning |
|---|---|
| 0 | Type: `0` SSH, `1` Telnet. Others (RDP, VNC, SFTP…) are skipped, naming the type number |
| 1, 2, 3 | Host, port, username (`<default>` or empty = none) |
| 8, 9, 10 | SSH gateways: hosts, ports, users, each list joined by `__PIPE__`. SSH only |
| 14 | Private key path → note. SSH only |
| 19, 20, 21 | Proxy: 1 SOCKS4, 2 SOCKS5, 3 HTTP, others → note; host; port (`1080` even when the type is 0). SSH only |

- [ ] **Step 1: Write the failing tests**
  - `parsesSSHSession`: the sample → address `10.0.0.1`, port 22, username `root`, two hops in order: `adm@bast:22`, then `b2:2200` with no username, and one note with the key path.
  - `foldersNest`: `SubRep=Prod\Web` → `groupPath == ["Prod","Web"]`; an empty `SubRep` → `[]`.
  - `defaultUserIsNil`, `proxyIgnoredWhenTypeZero`, `rdpIsSkipped` (type `4`), `telnetParses` (type `1`, port 23 → `.telnet`).
  - `shortLineDoesNotCrash`: `x=#109#0%h` → host `h`, no port; `y=#109#` → skipped.
  - `sharedGatewayIsOneHost`: two sessions through the same gateway → that gateway appears once in `hosts`.
  - `otherSectionsIgnored`: a `[Passwords]` section contributes nothing, and its values appear in no note or skipped entry.
  - `crlfFileDetected`: a CRLF file through `ImportFile.parse` gives the same hosts.
- [ ] **Step 2: Run** `swift test --filter MobaXtermImport`. Expected: compile failure.
- [ ] **Step 3: Implement.** Split on the first `=`; read fields through a helper that returns `""` past the end. Decode `__PIPE__`, `__PERCENT__`, `__PTVIRG__`, `__DIEZE__` and `__DBLQUO__` after splitting.
- [ ] **Step 4: Run** `swift test --filter MobaXtermImport`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(core): import MobaXterm sessions`, then tag.

### Task 6: SecureCRT

**Files:**
- Create: `Sources/BowlineCore/Import/SecureCRTImport.swift`
- Modify: `Sources/BowlineCore/Import/ImportFile.swift` (contains `<VanDyke`)
- Test: `Tests/BowlineCoreTests/SecureCRTImportTests.swift`

**Interfaces:**
- Produces: `public enum SecureCRTImport { public static func parse(_ text: String) throws -> ImportPreview }`

```xml
<VanDyke version="3.0"><key name="Sessions"><key name="Prod"><key name="web1">
  <string name="Protocol Name">SSH2</string><string name="Hostname">10.0.0.1</string>
  <string name="Username">root</string><dword name="[SSH2] Port">2222</dword>
</key></key></key></VanDyke>
```

A `<key>` with a `Hostname` child is a session; otherwise it is a folder. `Default` is ignored. Protocol `SSH2` or `SSH1` → ssh with `[SSH2] Port` or `[SSH1] Port`; `Telnet` → telnet with `Port`; others are skipped. `Identity Filename V2` → note. Ports are decimal.

These names come from VanDyke's own import scripts and open-source importers, not from a real export. The manual check in Task 10 covers that.

- [ ] **Step 1: Write the failing tests**
  - `parsesNestedSession`: the sample → label `web1`, `groupPath == ["Prod"]`, port 2222, username `root`.
  - `telnetUsesPlainPort`, `defaultIsIgnored`, `serialIsSkipped`, `missingProtocolMeansSSH`.
  - `doctypeIsRefused`: a file with `<!DOCTYPE x [<!ENTITY e SYSTEM "file:///etc/passwd">]>` throws, so no entity is ever expanded.
  - `passwordIsNotKept`: `<string name="Password V2">02:abcd</string>` → `password == nil`, value absent from notes.
  - `brokenXMLThrows`: a truncated file throws `ToolError`.
- [ ] **Step 2: Run** `swift test --filter SecureCRTImport`. Expected: compile failure.
- [ ] **Step 3: Implement** with `XMLDocument(xmlString:options: [.nodeLoadExternalEntitiesNever])`, refusing any `<!DOCTYPE` before parsing. `decode` has already turned the file into a Swift string, so strip the `<?xml … encoding=…?>` line first.
- [ ] **Step 4: Run** `swift test --filter SecureCRTImport`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(core): import SecureCRT sessions`, then tag.

### Task 7: PuTTY `.ppk` keys

**Files:**
- Create: `Sources/BowlineCore/Vault/PPK.swift`
- Modify: `Sources/Bowline/AppModel+Keychain.swift:71` (`importKey`), `Sources/Bowline/Views/KeychainView.swift:267` (`ImportKeySheet`)
- Test: `Tests/BowlineCoreTests/PPKTests.swift`

**Interfaces:**
- Produces:

```swift
public enum PPK {
    public static func isPPK(_ text: String) -> Bool                 // starts with "PuTTY-User-Key-File-"
    public static func openSSH(_ text: String) throws -> String      // unencrypted OPENSSH PRIVATE KEY
}
```

Layout is in PuTTY's manual, [Appendix C](https://the.earth.li/~sgtatham/putty/0.83/htmldoc/AppendixC.html). For unencrypted files:

- MAC input is `string(algorithm) string(encryption) string(comment) string(public blob) string(private blob)`.
- v3 is HMAC-SHA-256 with an **empty key**. v2 is HMAC-SHA-1 with key `SHA1("putty-private-key-file-mac-key")`.
- Private blob: RSA `d p q iqmp`; ECDSA `d`; Ed25519 one length-prefixed seed.
- The OpenSSH private section wants RSA as `n e d iqmp p q`, ECDSA as `curve point d`, Ed25519 as `pub(32)` then `seed‖pub (64)`.

- [ ] **Step 1: Make fixtures.** `brew install putty` once, on the developer's machine (tests must not need it). For each of `ed25519`, `rsa` (2048) and `ecdsa` (256): `puttygen -t <type> -o k.ppk --new-passphrase /dev/null`, and the same with `--ppk-param version=2`. Take the expected public key from `puttygen -L k.ppk`. Also make one passphrase-protected v3 file. Paste them into the test file.
- [ ] **Step 2: Write the failing tests**
  - `convertsKeys` (parameterised over the 6 fixtures): `KeyTool.publicKey(of: PPK.openSSH(ppk), scratchSocket: shortSocket(), environment: askpass(nil))` equals the expected key. The real `ssh-add` is the judge.
  - `crlfFileConverts`: a fixture with CRLF line ends.
  - `tamperedCommentFailsMAC`: changing the comment throws.
  - `encryptedExplainsPuttygen`: the message contains `puttygen key.ppk -O private-openssh -o key`.
  - `unsupportedTypeThrows`: `ssh-dss` and `ssh-ed448` throw, naming the type.
  - `truncatedThrows`: every prefix of a fixture throws and never crashes.
- [ ] **Step 3: Run** `swift test --filter PPK`. Expected: compile failure.
- [ ] **Step 4: Implement `PPK`.** Bounds-check every length. For Ed25519, check that `Curve25519.Signing.PrivateKey(rawRepresentation: seed).publicKey` matches the public blob, padding a seed shorter than 32 bytes with trailing zeros first. Pad the private section to 8 bytes with `1, 2, 3…`.
- [ ] **Step 5: Hook it in.** At the top of `importKey`, convert when `PPK.isPPK(privateKey)`, before both the public key lookup and the vault write. In `ImportKeySheet`, `canSubmit` also accepts `PPK.isPPK(privateKey)`.
- [ ] **Step 6: Run** `swift test --filter PPK && swift build`. Expected: PASS, clean build.
- [ ] **Step 7: Commit** `feat: import PuTTY .ppk keys`, then tag.

### Task 8: `ssh_config` export

**Files:**
- Create: `Sources/BowlineCore/Import/SSHConfigExport.swift`
- Test: `Tests/BowlineCoreTests/SSHConfigExportTests.swift`

**Interfaces:**
- Consumes: `VaultData.resolve`, `SSHConfig.validAddress`, `isValidUsername`, `proxyCommand`.
- Produces: `public enum SSHConfigExport { public static func render(_ vault: VaultData) -> (text: String, skipped: [SkippedImport]) }`

`SSHConfig.render` can't be reused: its blocks point at Bowline's sockets, agent and run directory.

- [ ] **Step 1: Write the failing tests**
  - `aliasesAreSafeAndUnique`: labels `My Server`, `My Server`, `-x`, `*`, and an empty label with address `h` → `My-Server`, `My-Server-2`, `x`, the address, `h`.
  - `sshReadsItBack` (real `ssh -G -F`): a host inheriting user and port from its group, with a two-hop chain → `hostname`, `user`, `port`, and `proxyjump` naming both hops' aliases in order.
  - `proxyBecomesProxyCommand`: `socks5://px:1080` → the same line `SSHConfig.proxyCommand` gives.
  - `noSecrets`: a host with password `s3cret` and a private key → neither appears; `# Key: <label>` does.
  - `labelCannotInjectLines`: key label `"k\nProxyCommand evil"` → no line starts with `ProxyCommand`.
  - `telnetIsSkipped`: listed in `skipped`, absent from the text. Mosh hosts export as ssh.
  - `roundTrip`: write to a temp file, `SSHConfigImport.load`, `apply` to an empty vault → same addresses, ports, usernames and chain lengths.
- [ ] **Step 2: Run** `swift test --filter SSHConfigExport`. Expected: compile failure.
- [ ] **Step 3: Implement.** Allowed alias characters are `[A-Za-z0-9._-]`; others become `-`, then trim leading and trailing `-`; empty falls back to the address, then `host`. A host with a chain writes `ProxyJump` and no `ProxyCommand`. `ForwardAgent yes` only when it is on. Invalid hosts go to `skipped`.
- [ ] **Step 4: Run** `swift test --filter SSHConfigExport`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(core): export hosts as an ssh_config file`, then tag.

### Task 9: Import in the app

**Files:**
- Create: `Sources/Bowline/AppModel+Import.swift`, `Sources/Bowline/Views/ImportSheet.swift`
- Modify: `Sources/BowlineCore/Vault/KeyTool.swift`, `Sources/Bowline/AppModel.swift:72`, `Sources/Bowline/Views/RootView.swift:43`, `Sources/Bowline/BowlineApp.swift:88`, `Sources/Bowline/Views/HostsView.swift` (New Host menu, empty state)
- Test: `Tests/BowlineCoreTests/KeyToolTests.swift`

**Interfaces:**
- Consumes: `SSHConfigImport.load`, `ImportFile.parse`, `VaultData.apply`, `importKey`, `importSystemKnownHosts()`.
- Produces:

```swift
// KeyTool: the public half stored in clear inside an OpenSSH private key, even an encrypted one. nil for PEM.
public static func embeddedPublicKey(_ privateKey: String) -> String?

struct ImportDraft: Identifiable { let id = UUID(); var source: String; var preview: ImportPreview; var isSSHFolder: Bool }
struct ImportSummary { var hosts = 0, keys = 0, knownHosts = 0; var problems: [String] = [] }
extension AppModel {
    func importFromSSHFolder()     // sets importDraft, or saveError
    func importFromFile()          // NSOpenPanel, then the same
    func commit(_ draft: ImportDraft, selected: Set<UUID>, keys: Bool, knownHosts: Bool) async -> ImportSummary
}
// AppModel: var importDraft: ImportDraft?
```

- [ ] **Step 1: Write the failing tests** `embeddedPublicKeyOfEncryptedKey` (a `KeyTool.generate` result gives back its own `publicKey` with no passphrase), `embeddedPublicKeyRejectsJunk` (PEM text, truncated base64 and `""` → nil).
- [ ] **Step 2: Implement `embeddedPublicKey`**, run `swift test --filter embeddedPublicKey`. Expected: PASS.
- [ ] **Step 3: Implement `AppModel+Import`.**
  - `commit` resolves key files first. Read each one once, at most 64 KB. Reuse a vault key with the same public key. An encrypted key is stored with `passphrase: nil`, so Bowline asks on first use; its public half comes from `embeddedPublicKey`, else from `<file>.pub`. Anything else goes through `importKey`. A key that fails becomes a line in `problems`, and its host is still imported.
  - Then make one `var v = vault; v.apply(…); vault = v`, so the vault saves once.
- [ ] **Step 4: Implement `ImportSheet`**, following `KeySheetFrame` and `Editors.swift`:

```
 Import from ~/.ssh                              [Select All] [None]
 ┌──────────────────────────────────────────────────────────────┐
 │ ☑ web        deploy@10.0.0.5:2222    via bast · 2 forwards   │
 │ ☑ db         10.0.0.6                ⚠ ProxyCommand left out │
 │ ☐ old        root@10.0.0.9           Already in vault        │
 └──────────────────────────────────────────────────────────────┘
 ▸ 1 entry can't be imported
 ☑ Import the keys these hosts use     ☑ Copy known hosts
                                          [Cancel]  [Import 2 Hosts]
```

  The two bottom checkboxes show only when `isSSHFolder`. Notes show in full in the row's tooltip. While it works, the button is disabled. Afterwards the sheet closes if `problems` is empty; otherwise it lists them with a Done button. If a file contained passwords, it says: "This file contains passwords in plain text. Delete it when you're done."
- [ ] **Step 5: Wire the menus.** File menu: `Menu("Import Hosts")` with "From ~/.ssh…" and "From File…", after New Group. The same two items go in the New Host dropdown, and the empty state gets an "Import…" menu. All disabled when `loadError != nil`. The sheet hangs off `RootView` as `.sheet(item: $model.importDraft)`.
- [ ] **Step 6: Run** `swift build && swift test`. Expected: clean build, all PASS.
- [ ] **Step 7: Commit** `feat(app): import hosts from ~/.ssh or a file, with a preview`, then tag.

### Task 10: Export in the app, docs, manual check

**Files:**
- Modify: `Sources/Bowline/AppModel+Import.swift`, `Sources/Bowline/BowlineApp.swift`, `README.md`, `docs/superpowers/specs/2026-11-06-bowline-design.md` (PPK row, per decision 9), this file

**Interfaces:**
- Consumes: `SSHConfigExport.render`, `CSVHosts.render`, `CSVHosts.template`.
- Produces: `enum ExportFormat { case sshConfig, csv, csvTemplate }`, `AppModel.exportHosts(_ format: ExportFormat)`.

- [ ] **Step 1: Implement `exportHosts`.** `NSSavePanel` with default names `bowline_ssh_config`, `bowline-hosts.csv` and `bowline-template.csv`; write atomically, mode 0600. The panel's message says passwords and keys are not included. Skipped hosts are listed in an alert afterwards.
- [ ] **Step 2: Wire the menu.** File → `Menu("Export Hosts")`: "As SSH Config…", "As CSV…", "Blank CSV Template…". The first two are disabled when the vault has no hosts.
- [ ] **Step 3: Run** `swift build && swift test`. Expected: clean build, all PASS.
- [ ] **Step 4: Update docs.** README: "What works today" section, roadmap row ✅, status badge, link to these notes. Add "What shipped" and "Departures and ceilings" to this file. In the spec, change the PPK row to match decision 9.
- [ ] **Step 5: Commit** `feat(app): export hosts as ssh_config or CSV`, then tag.
- [ ] **Step 6: Manual check** (merge-blocking). `swift run Bowline` opens the real vault, so copy `~/Library/Application Support/Bowline/vault.sealed` somewhere safe first.
  - [ ] Import from ~/.ssh lists every alias in the real config; an imported host with a key connects.
  - [ ] An encrypted key asks for its passphrase on first connect, not during import.
  - [ ] Opening the same import again shows every host as "Already in vault", unticked.
  - [ ] Export as SSH config, then `ssh -F <file> <alias>` connects.
  - [ ] Export as CSV opens correctly in Numbers, with an empty Password column.
  - [ ] One real export each from PuTTY, MobaXterm and SecureCRT imports. If you can't get one, record that format as untested in "Departures and ceilings".
- [ ] **Step 7: Ship** once the manual check passes: merge `--no-ff` into `main`, tag the merge `v0.10.0` with message `M10 · Import/export`, delete the branch and worktree.

## What shipped

- File → Import Hosts (also in the New Host menu and the empty state): "From ~/.ssh…" and "From File…", one preview sheet.
- File → Export Hosts: SSH config, CSV, blank CSV template. Files are written with mode 0600.
- Keychain → Import Key takes unencrypted `.ppk` files, v2 and v3 (RSA, ECDSA, Ed25519).

Departures from the plan:

- A host that jumps through itself is skipped with ssh's own message ("jumphost loop"), because `ssh -G` refuses it.
- MobaXterm gateways that match a session in the same file reuse that session.
- An export skips a host whose jump host can't be exported.

## Known ceilings

- The importer calls `ssh -G` once per alias, one after another. Fine for hundreds of hosts; run them in parallel if a real config is slow.
- CSV doesn't carry jump chains, proxies or keys. The SSH config export does carry chains and proxies.
- In an exported config, a first hop that has its own chain makes ssh follow it, while Bowline ignores it.
- PuTTY on Linux (`~/.putty/sessions`) and SecureCRT's `.ini` folder are not read.
- "Already in vault" ignores jump hosts: the same private address behind two different bastions counts as one host. Tick it by hand.
- SecureCRT and MobaXterm parsing is tested on hand-written samples, not real exports.
- A `.ppk` whose comment isn't UTF-8 fails its integrity check.

Deferred from the final review:

- Files with many thousands of hosts are slow to open (8,000 MobaXterm sessions, each with its own gateway: about 7 s). Fix: look hosts up in a dictionary.
- PuTTY names with `]` lose what follows it, and non-UTF-8 `%XX` names stay undecoded.
- Starting a second import while one is running replaces its sheet, and a slow `~/.ssh` load shows no progress.
- A MobaXterm session that lists the same gateway twice jumps through it twice.
