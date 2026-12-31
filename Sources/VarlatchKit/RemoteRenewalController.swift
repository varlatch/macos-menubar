import Combine
import Foundation

/// Renewing a session from another device, such as a phone (Varlatch
/// ADR-0074), through the CLI only: the app never talks to a server.
///
/// It reads what `status --json` already says (`remoteRenewal`) and runs
/// `varlatch session renew --remote --wait --json`:
/// - at start-up, for a request still waiting, to finish it;
/// - otherwise once per stored credential, on its own, when the session is
///   expiring or expired less than 24 hours ago, the machine is enrolled
///   and no request was made for that credential yet (`lastOutcome` is the
///   CLI's record of it; the app keeps no record of its own on disk);
/// - and when the person asks (**Ask on Phone**).
///
/// After a denial, an expiry, a cancel or a refusal it never asks again on
/// its own. With a CLI that has no `session renew --remote`, everything
/// here stays hidden and nothing runs.
@MainActor
public final class RemoteRenewalController: ObservableObject {
    /// What the installed CLI's `session` commands can do.
    public struct Capability: Equatable, Sendable {
        /// `session renew --remote`: without it, everything is hidden.
        public var renew = false
        /// `session renew --remote --cancel`.
        public var cancel = false
        /// `session remote-renewal enable|disable`.
        public var enroll = false
        /// `session cleanup`.
        public var cleanup = false

        public static let none = Capability()

        public init(renew: Bool = false, cancel: Bool = false, enroll: Bool = false, cleanup: Bool = false) {
            self.renew = renew
            self.cancel = cancel
            self.enroll = enroll
            self.cleanup = cleanup
        }

        /// From `varlatch help session`.
        public static func parse(help: String) -> Capability {
            var c = Capability()
            var enable = false, disable = false
            for line in help.split(whereSeparator: \.isNewline) {
                if line.contains("varlatch session renew"), line.contains("--remote") {
                    c.renew = true
                    if line.contains("--cancel") { c.cancel = true }
                }
                if line.contains("varlatch session remote-renewal enable") { enable = true }
                if line.contains("varlatch session remote-renewal disable") { disable = true }
                if line.contains("varlatch session cleanup") { c.cleanup = true }
            }
            c.enroll = enable && disable
            return c.renew ? c : .none
        }
    }

    /// A short command under way for a server.
    public enum Busy: Equatable, Sendable { case cancelling, enabling, disabling, cleaningUp }

    /// An enrollment waiting for the person's confirmation.
    public struct Enrollment: Equatable, Sendable {
        public var url: String
        public var expiresAt: Date?
    }

    /// What a server's row shows for remote renewal.
    public struct Row: Equatable, Sendable {
        public enum Toggle: Equatable, Sendable { case on, off, confirming, disabled }
        public enum Ask: Equatable, Sendable {
            case available
            /// Not before this time ("Ask again after 14:05").
            case notBefore(Date)
        }

        /// The state in plain words; nil shows nothing.
        public var line: String?
        /// The page a click on the line opens: a waiting request's, or the
        /// enrollment's confirmation page.
        public var link: String?
        /// The line reports something that went wrong.
        public var isError = false
        /// A second line: how the last attempt ended while a request is
        /// still waiting, or why a toggle or clean-up did not work.
        public var notice: String?
        public var cancel = false
        /// **Ask on Phone**, in the row's menu.
        public var ask: Ask?
        /// **Ask on Phone** as a button on the row too: after an outcome, and
        /// from when the session is about to end.
        public var askShown = false
        public var cleanUp = false
        /// The **Remote Renewal** switch; nil when the CLI cannot change it.
        public var toggle: Toggle?
        /// A command for this server is under way.
        public var working = false

        public static let hidden = Row()
    }

    @Published public private(set) var capability = Capability.none
    /// Servers with a `--wait` run under way.
    @Published public private(set) var waiting: Set<String> = []
    @Published public private(set) var busy: [String: Busy] = [:]
    /// How the last run this app made for a server ended, while the same
    /// credential is stored.
    @Published public private(set) var reports: [String: RemoteRenewalReport] = [:]
    @Published public private(set) var enrollments: [String: Enrollment] = [:]
    /// Why the last toggle or clean-up did not work, per server.
    @Published public private(set) var notices: [String: String] = [:]

    /// Reads `status --json` again; the store then calls `statusRead`.
    public var refreshStatus: (@MainActor () async -> Void)?
    /// Reports whether an external user action (sign-in / Renew or logout)
    /// is running for a server so background `whoami` skips while it runs.
    public var isExternalActionActive: (@MainActor (String) -> Bool)?

    /// `--wait` waits up to 10 minutes from the request, plus the CLI's own
    /// server contacts.
    public var waitTimeout: TimeInterval = 13 * 60
    public var commandTimeout: TimeInterval = 60
    public var cleanupTimeout: TimeInterval = 120
    /// After a run starts, the status is read again once, for the request's
    /// page.
    public var pageReadDelay: TimeInterval = 3
    /// First delay before `whoami` retries settling a pending request after
    /// `--wait` ends unreachable (69) or still pending (75); doubles on each
    /// attempt up to `resumeMaxDelay`.
    public var resumeBaseDelay: TimeInterval = 60
    public var resumeMaxDelay: TimeInterval = 10 * 60
    /// Lead time before `pending.expiresAt` for the final pre-expiry `whoami`
    /// attempt when the backoff would otherwise overshoot expiry.
    public var resumeExpiryLead: TimeInterval = 5
    /// Current time, overridable by tests.
    public var now: () -> Date = Date.init

    /// Per-server state for the level-triggered `whoami` resume scheduler.
    private struct ResumeSchedule {
        var requestKey: String
        var delay: TimeInterval
        var lastAttemptAt: Date?
        var scheduledFireAt: Date?
        var task: Task<Void, Never>?
        var token: UUID?
        var process: CLIProcess?
    }

    private let cli: @MainActor () -> CLIInvocation?
    private var capabilities: [String: Capability] = [:]
    private var asking: [String: Task<Capability?, Never>] = [:]
    private var capabilityKey: String?
    private var runs: [String: CLIProcess] = [:]
    /// Servers stopping an in-flight `whoami` before starting `--wait`.
    private var startingWait: Set<String> = []
    /// Servers currently terminating an in-flight `whoami` child.
    private var stoppingWhoami: Set<String> = []
    private var enrollRuns: [String: CLIProcess] = [:]
    /// Level-triggered `whoami` resume schedulers, keyed by server address
    /// with per-request-id backoff reset.
    private var resumeSchedules: [String: ResumeSchedule] = [:]
    /// Pending request observed during an in-flight `--wait` run (e.g. from
    /// its page read), so a 69 with a null URL still remembers the link and
    /// that a pending request existed.
    private var observedPending: [String: RemoteRenewalStatus.Pending] = [:]
    /// When each stored report's CLI run finished (monotonic nanoseconds),
    /// whether a pending request was associated with it, and which pending
    /// request id it belonged to.
    private var reportCompletedAt: [String: UInt64] = [:]
    private var reportHadPending: Set<String> = []
    private var reportRequestKeys: [String: String] = [:]
    /// Which credential each notice belongs to (key present with nil value
    /// means a credential with no `credentialId`).
    private var noticeCredentials: [String: String?] = [:]
    /// The stored credentials already asked for on the app's own, this run
    /// of the app only: the CLI's journal is the lasting record.
    private var asked: Set<String> = []
    private var servers: [ServerStatus] = []
    private var statusSeen = false
    private var startupDone = false
    private var quitting = false
    /// Status reads this controller asked for that have not finished.
    private var reads = 0

    public init(cli: @escaping @MainActor () -> CLIInvocation?) {
        self.cli = cli
    }

    // MARK: Whether the CLI has it

    /// Asks the CLI once per path and version, with `help session`.
    public func checkCapability(version: Version?) async {
        guard let version, let cli = cli() else {
            capabilityKey = nil
            setCapability(.none)
            return
        }
        let key = cli.path + "\n" + version.description
        capabilityKey = key
        if let known = capabilities[key] {
            setCapability(known)
            return
        }
        let task: Task<Capability?, Never>
        if let running = asking[key] {
            task = running
        } else {
            let timeout = commandTimeout
            task = Task {
                let result = await CLIProcess.run(cli.path, ["help", "session"], environment: cli.environment, timeout: timeout)
                // A timeout or a failed start is not an answer: asked again next time.
                guard result.launchError == nil, !result.timedOut else { return nil }
                return Capability.parse(help: result.stdout + "\n" + result.stderr)
            }
            asking[key] = task
        }
        let answer = await task.value
        asking[key] = nil
        if let answer { capabilities[key] = answer }
        guard capabilityKey == key else { return }
        setCapability(answer ?? .none)
    }

    private func setCapability(_ value: Capability) {
        if capability != value { capability = value }
        evaluate()
    }

    // MARK: Reading the status

    /// Each `status --json` read (the servers shown): drops what belongs to
    /// a credential no longer stored, then starts what should start.
    ///
    /// - Parameter readStartedAt: monotonic uptime nanoseconds when the
    ///   `status --json` command started, so an older read finishing late
    ///   never prunes a newer transient 69/75 report.
    public func statusRead(_ servers: [ServerStatus],
                           readStartedAt: UInt64 = DispatchTime.now().uptimeNanoseconds,
                           now: Date? = nil) {
        let currentNow = now ?? self.now()
        self.servers = servers
        statusSeen = true
        for server in servers {
            if runs[server.server] != nil, let pending = server.remoteRenewal.pending {
                observedPending[server.server] = pending
            }
            if let completedAt = reportCompletedAt[server.server], readStartedAt > completedAt,
               let pending = server.remoteRenewal.pending {
                reportHadPending.insert(server.server)
                if reportRequestKeys[server.server] == nil {
                    reportRequestKeys[server.server] = pending.requestKey
                }
            }
        }
        let keptReports = reports.filter { entry in
            guard let server = servers.first(where: { $0.server == entry.key && $0.credentialId == entry.value.credentialId }) else {
                return false
            }
            // Drop an unreachable/pending report only when a status read
            // STARTED after that run finished shows the request settled,
            // replaced by a different pending request id, or disabled.
            if entry.value.isTransient,
               let completedAt = reportCompletedAt[entry.key],
               readStartedAt > completedAt {
                if let pending = server.remoteRenewal.pending {
                    if let expectedKey = reportRequestKeys[entry.key], pending.requestKey != expectedKey {
                        return false
                    }
                } else if (reportHadPending.contains(entry.key) || server.remoteRenewal.disabled),
                          (server.remoteRenewal.lastOutcome != nil || server.remoteRenewal.disabled) {
                    return false
                }
            }
            return true
        }
        if keptReports != reports {
            reports = keptReports
            reportCompletedAt = reportCompletedAt.filter { keptReports[$0.key] != nil }
            reportHadPending = reportHadPending.filter { keptReports[$0] != nil }
            reportRequestKeys = reportRequestKeys.filter { keptReports[$0.key] != nil }
        }
        let keptNotices = notices.filter { entry in
            guard let server = servers.first(where: { $0.server == entry.key }) else { return false }
            if let expected = noticeCredentials[entry.key] {
                return server.credentialId == expected
            }
            return true
        }
        if keptNotices != notices {
            notices = keptNotices
            noticeCredentials = noticeCredentials.filter { keptNotices[$0.key] != nil }
        }
        evaluate(now: currentNow)
    }

    private func evaluate(now: Date? = nil) {
        guard capability.renew, statusSeen, !quitting else { return }
        let currentNow = now ?? self.now()
        for server in servers {
            guard runs[server.server] == nil, !startingWait.contains(server.server),
                  busy[server.server] == nil else { continue }
            let key = Self.key(server)
            let remote = server.remoteRenewal
            if !startupDone, remote.pending != nil, !remote.disabled {
                // Finish what was asked before the app started (a disabled
                // server uses the `whoami` resume instead, never `renew --remote`).
                asked.insert(key)
                startWait(server)
            } else if remote.enrolled, !remote.disabled, remote.pending == nil, remote.lastOutcome == nil, !remote.chainEndPending,
                      server.inRemoteRenewalWindow(now: currentNow), !asked.contains(key) {
                asked.insert(key)
                startWait(server)
            }
        }
        startupDone = true
        reconcileResume(now: currentNow)
    }

    /// Level-triggered condition: whether `server` should have a bounded
    /// `whoami` resume tick armed right now. Derived purely from state, so
    /// a stale status read or failed action can never lose the retry.
    private func needsResume(for server: ServerStatus, now: Date) -> Bool {
        guard capability.renew, statusSeen, !quitting else { return false }
        guard let pending = server.remoteRenewal.pending else { return false }
        if let expiresAt = pending.expiresAt, expiresAt <= now { return false }
        let address = server.server
        guard runs[address] == nil, !startingWait.contains(address),
              !stoppingWhoami.contains(address),
              busy[address] == nil, enrollRuns[address] == nil,
              !(isExternalActionActive?(address) ?? false) else {
            return false
        }
        guard startupDone else { return false }
        return true
    }

    /// Sleep duration for the next `whoami` tick: `min(delay, expiresAt - now - resumeExpiryLead)`
    /// (never below 0), so backoff never skips the final attempt before expiry
    /// while avoiding a tight loop once an attempt has already run inside the
    /// pre-expiry lead window.
    private func effectiveResumeDelay(for schedule: ResumeSchedule, pending: RemoteRenewalStatus.Pending, now: Date) -> TimeInterval {
        var sleep = max(0, schedule.delay)
        if let expiresAt = pending.expiresAt {
            let leadTime = expiresAt.addingTimeInterval(-resumeExpiryLead)
            let untilLead = leadTime.timeIntervalSince(now)
            if untilLead > 0 {
                sleep = min(sleep, untilLead)
            } else {
                let attemptedInWindow = schedule.lastAttemptAt.map { $0 >= leadTime } ?? false
                if !attemptedInWindow {
                    sleep = 0
                } else {
                    sleep = max(sleep, expiresAt.timeIntervalSince(now))
                }
            }
        }
        return sleep
    }

    /// Ensures every server with `needsResume` has a `whoami` tick armed,
    /// resetting backoff when the pending request id changes and clamping the
    /// fire time before `pending.expiresAt`. Never tears a schedule down
    /// permanently when `needsResume` is temporarily false.
    private func reconcileResume(now: Date) {
        guard !quitting else { return }
        for server in servers {
            let address = server.server
            guard needsResume(for: server, now: now), let pending = server.remoteRenewal.pending else {
                continue
            }
            let reqKey = pending.requestKey
            if var existing = resumeSchedules[address] {
                if existing.requestKey != reqKey {
                    existing.task?.cancel()
                    existing.task = nil
                    existing.token = nil
                    existing.scheduledFireAt = nil
                    existing.requestKey = reqKey
                    existing.delay = resumeBaseDelay
                    existing.lastAttemptAt = nil
                    resumeSchedules[address] = existing
                } else if existing.task != nil, existing.process == nil {
                    let target = now.addingTimeInterval(effectiveResumeDelay(for: existing, pending: pending, now: now))
                    if let scheduled = existing.scheduledFireAt, scheduled > target.addingTimeInterval(0.05) {
                        existing.task?.cancel()
                        existing.task = nil
                        existing.token = nil
                        existing.scheduledFireAt = nil
                        resumeSchedules[address] = existing
                    }
                }
                if resumeSchedules[address]?.task == nil, resumeSchedules[address]?.process == nil {
                    armResumeTick(for: address, pending: pending, now: now)
                }
            } else {
                resumeSchedules[address] = ResumeSchedule(requestKey: reqKey, delay: resumeBaseDelay)
                armResumeTick(for: address, pending: pending, now: now)
            }
        }
    }

    private func armResumeTick(for address: String, pending: RemoteRenewalStatus.Pending, now: Date) {
        guard !quitting, var schedule = resumeSchedules[address],
              schedule.task == nil, schedule.process == nil else { return }
        let token = UUID()
        let delay = effectiveResumeDelay(for: schedule, pending: pending, now: now)
        schedule.token = token
        schedule.scheduledFireAt = now.addingTimeInterval(delay)
        schedule.task = Task { [weak self] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
            guard let self, !self.quitting,
                  self.resumeSchedules[address]?.token == token else { return }
            self.resumeSchedules[address]?.task = nil
            self.resumeSchedules[address]?.token = nil
            self.resumeSchedules[address]?.scheduledFireAt = nil
            await self.resumeTick(for: address)
        }
        resumeSchedules[address] = schedule
    }

    /// One tick of the bounded `whoami` resume scheduler. Runs
    /// `varlatch whoami --server <addr> --json` (which settles any waiting
    /// request via `beforeContact -> Resume` and can never create a new one)
    /// when `needsResume` holds; skips without losing the schedule when
    /// another action is in flight.
    private func resumeTick(for address: String) async {
        guard !quitting else { return }
        let currentNow = now()
        guard let server = servers.first(where: { $0.server == address }),
              let pending = server.remoteRenewal.pending,
              pending.expiresAt.map({ $0 > currentNow }) ?? true else {
            // Pending cleared, expired, or server removed: drop idle entry
            // until a fresh status read shows a waiting request again.
            resumeSchedules[address] = nil
            return
        }
        if let existingKey = resumeSchedules[address]?.requestKey, existingKey != pending.requestKey {
            resumeSchedules[address]?.requestKey = pending.requestKey
            resumeSchedules[address]?.delay = resumeBaseDelay
            resumeSchedules[address]?.lastAttemptAt = nil
        }
        guard needsResume(for: server, now: currentNow) else {
            // An action (wait / cancel / disable / enable / cleanup) is in
            // flight: skip this tick without tearing down the schedule.
            armResumeTick(for: address, pending: pending, now: currentNow)
            return
        }
        guard let cli = cli() else { return }
        let process = CLIProcess(executable: cli.path,
                                 arguments: ["whoami", "--server", address, "--json"],
                                 environment: cli.environment)
        resumeSchedules[address]?.process = process
        process.start(timeout: commandTimeout)
        let result = await process.wait()
        guard resumeSchedules[address]?.process === process else {
            // Terminated by a user action (or stopAll): do not advance
            // backoff or race a status read against the action.
            return
        }
        resumeSchedules[address]?.process = nil
        guard !quitting else { return }
        if !result.signaled || result.timedOut {
            if var schedule = resumeSchedules[address] {
                schedule.lastAttemptAt = now()
                let maxDelay = max(resumeBaseDelay, resumeMaxDelay)
                schedule.delay = min(max(schedule.delay * 2, resumeBaseDelay), maxDelay)
                resumeSchedules[address] = schedule
            }
            await readStatusAgain()
            reconcileResume(now: now())
        }
    }

    /// Whether a background `whoami` child is currently running for `address`.
    public func hasRunningWhoami(for address: String) -> Bool {
        resumeSchedules[address]?.process != nil
    }

    /// Terminates an in-flight background `whoami` child for `address` and
    /// waits for it to exit, keeping the server's resume schedule intact so
    /// a failed action can still continue resuming afterwards.
    public func stopRunningWhoami(for address: String) async {
        guard let process = resumeSchedules[address]?.process else { return }
        resumeSchedules[address]?.process = nil
        stoppingWhoami.insert(address)
        defer { stoppingWhoami.remove(address) }
        process.terminate()
        _ = await process.wait()
    }

    /// Records an action's failure notice against the credential stored now
    /// (after the action's status refresh), so a credential change during
    /// that same action never suppresses its failure notice, while a later
    /// fresh sign-in still drops it.
    private func recordActionNotice(_ text: String?, for address: String) {
        guard let text else { return }
        if let server = servers.first(where: { $0.server == address }) {
            setNotice(text, for: address, credentialId: server.credentialId)
        } else if !statusSeen {
            setNotice(text, for: address, credentialId: nil)
        }
    }

    /// Terminates an in-flight `--wait` child for `address` and waits for it
    /// to exit (one CLI child per server).
    private func stopRunningWait(for address: String) async {
        startingWait.remove(address)
        if let process = runs.removeValue(forKey: address) {
            waiting.remove(address)
            process.terminate()
            _ = await process.wait()
        } else {
            waiting.remove(address)
        }
    }

    private func setReport(_ report: RemoteRenewalReport?, for address: String,
                           completedAt: UInt64? = nil, hadPending: Bool = false,
                           requestKey: String? = nil) {
        if let report {
            reports[address] = report
            reportCompletedAt[address] = completedAt ?? DispatchTime.now().uptimeNanoseconds
            if hadPending { reportHadPending.insert(address) } else { reportHadPending.remove(address) }
            reportRequestKeys[address] = requestKey
        } else {
            reports[address] = nil
            reportCompletedAt[address] = nil
            reportHadPending.remove(address)
            reportRequestKeys[address] = nil
        }
    }

    private func setNotice(_ text: String?, for address: String, credentialId: String? = nil) {
        if let text {
            notices[address] = text
            noticeCredentials[address] = credentialId
        } else {
            notices[address] = nil
            noticeCredentials[address] = nil
        }
    }

    private static func key(_ server: ServerStatus) -> String {
        server.server + "\n" + (server.credentialId ?? "")
    }

    // MARK: Actions

    /// **Ask on Phone**: a request made by hand, or the waiting one checked
    /// again. Not while a run is under way, when disabled, nor before `retryAfter`.
    public func askOnPhone(_ address: String, now: Date = Date()) {
        guard capability.renew, !quitting, runs[address] == nil, !startingWait.contains(address),
              busy[address] == nil,
              let server = servers.first(where: { $0.server == address }),
              !server.remoteRenewal.disabled else { return }
        if let after = retryAfter(for: server), after > now { return }
        asked.insert(Self.key(server))
        startWait(server)
    }

    private func startWait(_ server: ServerStatus) {
        let address = server.server
        if hasRunningWhoami(for: address) {
            // Stop the running background `whoami` first (one CLI child per
            // server), then launch `--wait`.
            startingWait.insert(address)
            waiting.insert(address)
            setReport(nil, for: address)
            setNotice(nil, for: address)
            Task { [weak self] in
                guard let self else { return }
                await self.stopRunningWhoami(for: address)
                guard !self.quitting, self.startingWait.remove(address) != nil else { return }
                let latest = self.servers.first(where: { $0.server == address }) ?? server
                self.launchWait(latest)
            }
            return
        }
        launchWait(server)
    }

    private func launchWait(_ server: ServerStatus) {
        guard let cli = cli() else {
            waiting.remove(server.server)
            return
        }
        let address = server.server
        let credentialId = server.credentialId
        let startedPending = server.remoteRenewal.pending
        observedPending[address] = startedPending
        let process = CLIProcess(executable: cli.path,
                                 arguments: ["session", "renew", "--remote", "--server", address, "--wait", "--json"],
                                 environment: cli.environment)
        runs[address] = process
        waiting.insert(address)
        setReport(nil, for: address)
        setNotice(nil, for: address)
        process.start(timeout: waitTimeout)
        let delay = pageReadDelay
        Task { [weak self] in
            // The request is sent by then: the status names its page.
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, self.runs[address] === process else { return }
            await self.readStatusAgain()
        }
        Task { [weak self] in
            let result = await process.wait()
            guard let self, self.runs[address] === process else { return }
            let completedAt = DispatchTime.now().uptimeNanoseconds
            let observed = self.observedPending.removeValue(forKey: address)
            self.runs[address] = nil
            self.waiting.remove(address)
            // Stopped by the app (quitting) says nothing.
            if !result.signaled || result.timedOut {
                var report = RemoteRenewalReport.from(result, credentialId: credentialId)
                if report.isNone {
                    self.setReport(nil, for: address)
                } else {
                    if report.url == nil { report.url = observed?.url ?? startedPending?.url }
                    let reqKey = observed?.requestKey ?? startedPending?.requestKey ?? report.requestKey
                    let hadPending = startedPending != nil || report.url != nil || report.requestId != nil || observed != nil
                    self.setReport(report, for: address, completedAt: completedAt, hadPending: hadPending, requestKey: reqKey)
                }
            }
            await self.readStatusAgain()
            self.reconcileResume(now: self.now())
        }
    }

    /// **Cancel**: stops any running `whoami` and `--wait` child, then
    /// cancels the request.
    public func cancel(_ address: String) async {
        guard capability.renew, busy[address] == nil else { return }
        let server = servers.first { $0.server == address }
        let credentialId = server?.credentialId
        let startedPending = server?.remoteRenewal.pending
        let observed = observedPending.removeValue(forKey: address)
        busy[address] = .cancelling
        await stopRunningWhoami(for: address)
        await stopRunningWait(for: address)
        guard let cli = cli() else {
            busy[address] = nil
            reconcileResume(now: now())
            return
        }
        let result = await CLIProcess.run(cli.path, ["session", "renew", "--remote", "--cancel", "--server", address, "--json"],
                                          environment: cli.environment, timeout: commandTimeout)
        let completedAt = DispatchTime.now().uptimeNanoseconds
        var report = RemoteRenewalReport.from(result, credentialId: credentialId)
        if report.isNone {
            setReport(nil, for: address)
        } else {
            if report.url == nil { report.url = observed?.url ?? startedPending?.url }
            let reqKey = observed?.requestKey ?? startedPending?.requestKey ?? report.requestKey
            let hadPending = startedPending != nil || report.url != nil || report.requestId != nil || observed != nil
            setReport(report, for: address, completedAt: completedAt, hadPending: hadPending, requestKey: reqKey)
        }
        await readStatusAgain()
        busy[address] = nil
        evaluate()
    }

    /// The **Remote Renewal** switch.
    public func setRemoteRenewal(_ on: Bool, for address: String) async {
        guard servers.first(where: { $0.server == address })?.remoteRenewal.disabled != true else { return }
        if on { await enable(address) } else { await disable(address) }
    }

    /// `remote-renewal enable --no-wait --json` for the confirmation page,
    /// then `enable --json` waits for the confirmation in the background.
    public func enable(_ address: String) async {
        guard capability.enroll, !quitting, busy[address] == nil, enrollRuns[address] == nil, let cli = cli() else { return }
        busy[address] = .enabling
        setNotice(nil, for: address)
        await stopRunningWhoami(for: address)
        await stopRunningWait(for: address)
        let result = await CLIProcess.run(cli.path, ["session", "remote-renewal", "enable", "--server", address, "--no-wait", "--json"],
                                          environment: cli.environment, timeout: commandTimeout)
        let report = EnrollmentReport.from(result)
        if report.isPending, let url = report.url {
            enrollments[address] = Enrollment(url: url, expiresAt: report.expiresAt)
            waitForEnrollment(address, expiresAt: report.expiresAt)
        }
        await readStatusAgain()
        if !report.isPending { recordActionNotice(report.text, for: address) }
        busy[address] = nil
        evaluate()
    }

    private func waitForEnrollment(_ address: String, expiresAt: Date?) {
        guard let cli = cli() else { return }
        let process = CLIProcess(executable: cli.path,
                                 arguments: ["session", "remote-renewal", "enable", "--server", address, "--json"],
                                 environment: cli.environment)
        enrollRuns[address] = process
        // The CLI waits until the enrollment expires; a little longer here.
        let left = expiresAt.map { $0.timeIntervalSinceNow } ?? 10 * 60
        process.start(timeout: min(max(left, 0) + 120, 30 * 60))
        Task { [weak self] in
            let result = await process.wait()
            guard let self, self.enrollRuns[address] === process else { return }
            self.enrollRuns[address] = nil
            self.enrollments[address] = nil
            let text = (!result.signaled || result.timedOut) ? EnrollmentReport.from(result).text : nil
            await self.readStatusAgain()
            self.recordActionNotice(text, for: address)
            self.evaluate()
        }
    }

    /// `remote-renewal disable`: no more requests for this session. Stops
    /// any running `whoami`, `--wait`, or enrollment confirmation child first.
    public func disable(_ address: String) async {
        guard capability.enroll, busy[address] == nil, let cli = cli() else { return }
        busy[address] = .disabling
        setNotice(nil, for: address)
        await stopRunningWhoami(for: address)
        await stopRunningWait(for: address)
        if let process = enrollRuns[address] {
            enrollRuns[address] = nil
            enrollments[address] = nil
            process.terminate()
            _ = await process.wait()
        }
        let result = await CLIProcess.run(cli.path, ["session", "remote-renewal", "disable", "--server", address],
                                          environment: cli.environment, timeout: commandTimeout)
        await readStatusAgain()
        recordActionNotice(RemoteRenewalWords.disable(result), for: address)
        busy[address] = nil
        evaluate()
    }

    /// **Clean Up Now**: `session cleanup`, which retries ending every
    /// server's earlier chains (the CLI has no per-server form).
    public func cleanUp(_ address: String) async {
        guard capability.cleanup, busy[address] == nil, let cli = cli() else { return }
        busy[address] = .cleaningUp
        setNotice(nil, for: address)
        for serverAddress in Array(resumeSchedules.keys) {
            await stopRunningWhoami(for: serverAddress)
        }
        for serverAddress in Set(runs.keys).union(startingWait) {
            await stopRunningWait(for: serverAddress)
        }
        let result = await CLIProcess.run(cli.path, ["session", "cleanup", "--json"], environment: cli.environment,
                                          timeout: cleanupTimeout)
        await readStatusAgain()
        recordActionNotice(RemoteRenewalWords.cleanup(result), for: address)
        busy[address] = nil
        evaluate()
    }

    /// Reads `status --json` again after a command. Counted, so
    /// `waitUntilIdle` also waits for the read and what it starts: a read
    /// asked for while another one runs returns before it happens.
    private func readStatusAgain() async {
        reads += 1
        await refreshStatus?()
        reads -= 1
    }

    /// The app is quitting: no run it started outlives it. A waiting
    /// request stays with the CLI and is finished at the next start.
    public func stopAll() {
        quitting = true
        startingWait.removeAll()
        for schedule in resumeSchedules.values {
            schedule.task?.cancel()
            schedule.process?.terminate()
        }
        resumeSchedules.removeAll()
        observedPending.removeAll()
        for process in runs.values { process.terminate() }
        for process in enrollRuns.values { process.terminate() }
    }

    /// Until every run under way has ended and the status reads it asked
    /// for are done (for tests).
    public func waitUntilIdle() async {
        while true {
            let open = Array(runs.values) + Array(enrollRuns.values) + resumeSchedules.values.compactMap(\.process)
            if open.isEmpty, startingWait.isEmpty, stoppingWhoami.isEmpty, busy.isEmpty, reads == 0 { return }
            for process in open { _ = await process.wait() }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    // MARK: What a row shows

    /// When a new request may be made: the later of the CLI's record and the
    /// last run's answer.
    public func retryAfter(for server: ServerStatus) -> Date? {
        let fromReport = reports[server.server].flatMap { $0.credentialId == server.credentialId ? $0.retryAfter : nil }
        switch (server.remoteRenewal.retryAfter, fromReport) {
        case let (a?, b?): return max(a, b)
        case let (a, b): return a ?? b
        }
    }

    public func row(for server: ServerStatus, now: Date = Date()) -> Row {
        guard capability.renew else { return .hidden }
        let address = server.server
        let remote = server.remoteRenewal
        let running = runs[address] != nil || startingWait.contains(address)
        let pending = remote.pending != nil
        let report = reports[address].flatMap { candidate -> RemoteRenewalReport? in
            guard candidate.credentialId == server.credentialId else { return nil }
            // A 69/75 explanation belongs to its request id: never show it
            // on a row whose pending request id differs.
            if candidate.isTransient,
               let pending = remote.pending,
               let expectedKey = reportRequestKeys[address],
               pending.requestKey != expectedKey {
                return nil
            }
            return candidate
        }
        var row = Row()
        row.working = running || busy[address] != nil
        if capability.enroll {
            if remote.disabled {
                row.toggle = .disabled
            } else if enrollments[address] != nil {
                row.toggle = .confirming
            } else {
                row.toggle = remote.enrolled || pending ? .on : .off
            }
        }
        let idle = !running && busy[address] == nil
        var ask = Row.Ask.available
        if let after = retryAfter(for: server), after > now { ask = .notBefore(after) }
        if running || pending {
            row.line = RemoteRenewalWords.waiting
            row.link = remote.pending?.url ?? observedPending[address]?.url ?? report?.url
            row.cancel = capability.cancel && busy[address] != .cancelling
            if idle {
                if !remote.disabled {
                    // The run ended (still waiting, or the server could not be
                    // reached): checked again by hand.
                    row.ask = ask
                    row.askShown = true
                }
                if let report, !report.approved, !report.isNone { row.notice = report.text }
            }
        } else if let enrollment = enrollments[address] {
            row.line = RemoteRenewalWords.confirming
            row.link = enrollment.url
        } else if remote.chainEndPending {
            row.line = RemoteRenewalWords.chainEndPending
            row.cleanUp = capability.cleanup && idle
        } else if remote.disabled {
            row.line = RemoteRenewalWords.disabled
            row.isError = false
        } else {
            let text: String?
            if let report {
                text = (report.approved || report.isNone) ? nil : report.text
            } else if let outcome = remote.lastOutcome, outcome != "approved", outcome != "none" {
                text = RemoteRenewalWords.outcome(outcome, rule: nil, exitCode: -1, detail: nil)
            } else {
                text = nil
            }
            row.line = text
            row.isError = text != nil
            // Until the server says that the machine can no longer ask.
            if remote.enrolled, idle, remote.canAsk != false {
                row.ask = ask
                row.askShown = text != nil || server.health(now: now) != .ok
            }
        }
        let notice = notices[address].flatMap { text -> String? in
            if let expected = noticeCredentials[address], expected != server.credentialId { return nil }
            return text
        }
        if let notice, notice != row.line { row.notice = notice }
        return row
    }
}
