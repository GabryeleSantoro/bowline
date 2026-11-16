import BowlineCore
import Foundation
import Observation

/// A started rule: its own `ssh -N` and what the list shows. A rule with no run is stopped.
@MainActor @Observable
final class ForwardRun {
    enum State: Equatable {
        case connecting
        case running
        case retrying(at: Date)
        case failed(String)

        /// Everything but `.failed` holds (or is about to hold) an ssh child.
        var isActive: Bool { if case .failed = self { false } else { true } }
    }

    var state = State.connecting
    /// Owns the attempt's askpass prompts; new for every attempt, so a late exit of an old one is ignored.
    @ObservationIgnored var owner = UUID()
    @ObservationIgnored var connection: ResolvedConnection?
    @ObservationIgnored var process: ForwardProcess?
    @ObservationIgnored var token: String?
    @ObservationIgnored var configFile: URL?
    @ObservationIgnored var retries = 0
    /// When ssh signed in; `nil` while it hasn't. Only a forward that was up can drop, so time at a password
    /// dialog never counts as uptime.
    @ObservationIgnored var upSince: Date?
    /// The user cancelled a prompt of this attempt: the failure is theirs, never retried.
    @ObservationIgnored var promptCancelled = false
}

extension PortForward {
    /// The label, else what the rule reaches.
    var displayName: String {
        if !label.isEmpty { return label }
        return kind == .dynamic ? "SOCKS :\(bindPort)" : "\(destinationHost):\(destinationPort)"
    }
}

extension AppModel {
    // MARK: Rules

    func upsert(_ rule: PortForward) {
        let wasOn = forwardRuns[rule.id]?.state.isActive ?? false
        if let i = vault.forwards.firstIndex(where: { $0.id == rule.id }) { vault.forwards[i] = rule } else { vault.forwards.append(rule) }
        if wasOn { startForward(rule) } // the edit takes effect at once
    }

    func duplicate(_ rule: PortForward) {
        var copy = rule
        copy.id = UUID()
        copy.label = rule.displayName + " copy"
        vault.forwards.append(copy)
    }

    func deleteForwards(_ ids: Set<UUID>) {
        ids.forEach(stopForward)
        vault.forwards.removeAll { ids.contains($0.id) }
    }

    /// `ssh -N -L … user@host`, what the rule amounts to on the command line (jump hops and proxy not shown).
    func forwardCommand(_ rule: PortForward) -> String? {
        guard let host = vault.hosts.first(where: { $0.id == rule.hostID }), let flag = try? rule.argument() else { return nil }
        return "ssh -N " + flag.joined(separator: " ") + sshCommand(for: host).dropFirst(3)
    }

    var activeForwardCount: Int { forwardRuns.values.count { $0.state.isActive } }

    // MARK: Start / stop

    func toggleForward(_ rule: PortForward) {
        if forwardRuns[rule.id]?.state.isActive == true { stopForward(rule.id) } else { startForward(rule) }
    }

    func startForward(_ rule: PortForward) {
        stopForward(rule.id)
        let run = ForwardRun()
        forwardRuns[rule.id] = run
        launch(rule, run)
    }

    /// Ends the rule's ssh (if any) and forgets the run. Its exit, when it comes, is ignored.
    func stopForward(_ id: UUID) {
        guard let run = forwardRuns.removeValue(forKey: id) else { return }
        end(run)
    }

    func startAutoForwards() {
        for rule in vault.forwards where rule.autoStart { startForward(rule) }
    }

    func stopAllForwards() {
        forwardRuns.values.forEach(end)
        forwardRuns = [:]
    }

    private func end(_ run: ForwardRun) {
        run.process?.stop()
        for p in prompts where p.sessionID == run.owner { answer(p, with: nil) }
        cleanUp(run)
    }

    private func cleanUp(_ run: ForwardRun) {
        if let token = run.token { unregisterAuth(token) }
        if let file = run.configFile { try? FileManager.default.removeItem(at: file) }
        run.token = nil
        run.configFile = nil
        run.process = nil
    }

    /// Checks what can fail before ssh starts, loads the keys, then runs `ssh -N`. The token and config stay until
    /// ssh exits: a ProxyJump hop re-reads the config.
    private func launch(_ rule: PortForward, _ run: ForwardRun) {
        run.owner = UUID()
        run.state = .connecting
        run.upSince = nil
        run.promptCancelled = false
        guard let host = vault.hosts.first(where: { $0.id == rule.hostID }) else {
            return run.state = .failed("The host was deleted. Edit the rule to pick another.")
        }
        let c = vault.resolve(host)
        guard c.transport != .telnet else { return run.state = .failed("Port forwarding needs SSH, and this host uses Telnet.") }
        if rule.kind != .remote, !PortCheck.isFree(address: rule.bindAddress ?? "127.0.0.1", port: rule.bindPort) {
            return run.state = .failed("Port \(rule.bindPort) is already in use on this Mac.")
        }
        run.connection = c
        let owner = run.owner, id = rule.id, alias = SSHConfig.alias(for: host.id)
        Task {
            do {
                try await ensureKeysLoaded(for: c, session: owner)
                guard forwardRuns[id] === run, run.owner == owner else { return } // stopped while the key loaded
                let conf = try writeSessionConfig(c, alias: alias, name: "fwd-\(owner.uuidString)")
                run.configFile = conf
                let token = registerAuth(AutoAnswerPolicy(connection: c), session: owner)
                run.token = token
                let spec = try Launch.forward(configFile: conf, alias: alias, rule: rule, askpass: askpassEnv(token: token),
                                              base: Launch.baseEnvironment(ProcessInfo.processInfo.environment))
                run.process = try ForwardProcess.start(spec, onAuthenticated: {
                    Task { @MainActor in
                        guard run.owner == owner, run.state == .connecting else { return }
                        run.state = .running
                        run.upSince = .now
                    }
                }, onExit: { code, reason in
                    Task { @MainActor in self.forwardEnded(id, run, owner: owner, code: code, reason: reason) }
                })
            } catch {
                cleanUp(run)
                if forwardRuns[id] === run, run.owner == owner { run.state = .failed("\(error)") }
            }
        }
    }

    /// ssh exited by itself. A drop is retried like a terminal session (`Reconnect`); anything else shows ssh's reason.
    private func forwardEnded(_ id: UUID, _ run: ForwardRun, owner: UUID, code: Int32?, reason: String?) {
        guard forwardRuns[id] === run, run.owner == owner else { return } // stopped or restarted
        cleanUp(run)
        for p in prompts where p.sessionID == owner { answer(p, with: nil) }
        if code == 255, !run.promptCancelled, UserDefaults.standard.object(forKey: "autoReconnect") as? Bool ?? true,
           let delay = Reconnect.delay(ranFor: run.upSince.map { Date.now.timeIntervalSince($0) } ?? 0, retries: &run.retries) {
            let at = Date.now.addingTimeInterval(TimeInterval(delay))
            run.state = .retrying(at: at)
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                guard let self, forwardRuns[id] === run, run.state == .retrying(at: at),
                      let rule = vault.forwards.first(where: { $0.id == id }) else { return }
                launch(rule, run)
            }
            return
        }
        run.state = .failed(reason ?? code.map { "ssh exited with code \($0)." } ?? "ssh was ended by a signal.")
    }
}
