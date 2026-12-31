import Foundation
import Testing
@testable import VarlatchKit

private let a = "https://a.example.com"
private let page = "https://a.example.com/me/renewals/rnw_1"

/// `remoteRenewal` objects as `status --json` prints them.
private enum Remote {
    static let enrolled = #"{"enrolled":true,"pending":null,"lastOutcome":null,"retryAfter":null,"chainEndPending":false}"#
    static let disabled = #"{"enrolled":true,"disabled":true,"pending":null,"lastOutcome":null,"retryAfter":null,"chainEndPending":false}"#
    static let disabledPending = #"{"enrolled":true,"disabled":true,"pending":{"requestedAt":"2026-12-05T10:00:00.000Z","expiresAt":"2099-01-01T00:00:00.000Z","url":"\#(page)"},"lastOutcome":null,"retryAfter":null,"chainEndPending":false}"#
    static let disabledCancelled = #"{"enrolled":true,"disabled":true,"pending":null,"lastOutcome":"cancelled","retryAfter":null,"chainEndPending":false}"#
    static let pending = #"{"enrolled":true,"pending":{"requestedAt":"2026-12-05T10:00:00.000Z","expiresAt":"2099-01-01T00:00:00.000Z","url":"\#(page)"},"lastOutcome":null,"retryAfter":null,"chainEndPending":false}"#
    static func pending(url: String = page, expiresAt: Date) -> String {
        #"{"enrolled":true,"pending":{"requestedAt":"2026-12-05T10:00:00.000Z","expiresAt":"\#(iso(expiresAt))","url":"\#(url)"},"lastOutcome":null,"retryAfter":null,"chainEndPending":false}"#
    }
    static func outcome(_ outcome: String, retryAfter: String? = nil) -> String {
        let retry = retryAfter.map { "\"\($0)\"" } ?? "null"
        return #"{"enrolled":true,"pending":null,"lastOutcome":"\#(outcome)","retryAfter":\#(retry),"chainEndPending":false}"#
    }
    static let chainEnd = #"{"enrolled":false,"pending":null,"lastOutcome":null,"retryAfter":null,"chainEndPending":true}"#
}

private func iso(_ date: Date) -> String {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f.string(from: date)
}

struct RemoteRenewalParsingTests {
    @Test func missingFieldReadsAsNothingToReport() throws {
        let doc = try #require(StatusDocument.parse(FakeCLI.status(FakeCLI.server(a))))
        #expect(doc.servers[0].remoteRenewal == .none)
        #expect(doc.servers[0].remoteRenewal == RemoteRenewalStatus(enrolled: false, disabled: false, pending: nil,
                                                                    lastOutcome: nil, retryAfter: nil,
                                                                    chainEndPending: false))
        let null = try #require(StatusDocument.parse(#"{"version":1,"servers":[{"server":"\#(a)","remoteRenewal":null}]}"#))
        #expect(null.servers[0].remoteRenewal == .none)
    }

    @Test func fullObject() throws {
        let doc = try #require(StatusDocument.parse(FakeCLI.status(FakeCLI.server(a, remote: Remote.pending))))
        let remote = doc.servers[0].remoteRenewal
        #expect(remote.enrolled && !remote.disabled)
        #expect(remote.pending?.url == page)
        #expect(remote.pending?.expiresAt == ServerStatus.date("2099-01-01T00:00:00Z"))
        #expect(remote.lastOutcome == nil && !remote.chainEndPending)
        let disabled = try #require(StatusDocument.parse(FakeCLI.status(FakeCLI.server(a, remote: Remote.disabled))))
        #expect(disabled.servers[0].remoteRenewal.enrolled && disabled.servers[0].remoteRenewal.disabled)
        let refused = try #require(StatusDocument.parse(FakeCLI.status(FakeCLI.server(
            a, remote: Remote.outcome("refused", retryAfter: "2099-01-01T00:00:00Z")))))
        #expect(refused.servers[0].remoteRenewal.lastOutcome == "refused")
        #expect(refused.servers[0].remoteRenewal.retryAfter == ServerStatus.date("2099-01-01T00:00:00Z"))
        let emptyOutcome = try #require(StatusDocument.parse(FakeCLI.status(FakeCLI.server(a, remote: Remote.outcome("")))))
        #expect(emptyOutcome.servers[0].remoteRenewal.lastOutcome == nil)
    }

    @Test func capabilityFromHelp() {
        let help = """
        Usage:
          varlatch session renew --remote [--server <url>] [--wait] [--cancel] [--json]
          varlatch session remote-renewal enable [--server <url>] [--no-wait] [--json]
          varlatch session remote-renewal disable [--server <url>]
          varlatch session cleanup [--json]
        """
        #expect(RemoteRenewalController.Capability.parse(help: help)
                == .init(renew: true, cancel: true, enroll: true, cleanup: true))
        let noCancel = help.replacingOccurrences(of: " [--cancel]", with: "")
        #expect(RemoteRenewalController.Capability.parse(help: noCancel).cancel == false)
        // Enrollment needs both commands; nothing at all without renew --remote.
        let noDisable = help.split(separator: "\n").filter { !$0.contains("disable") }.joined(separator: "\n")
        #expect(RemoteRenewalController.Capability.parse(help: noDisable).enroll == false)
        #expect(RemoteRenewalController.Capability.parse(help: "Usage: varlatch <command> [options]") == .none)
        #expect(RemoteRenewalController.Capability.parse(help: "  varlatch session remote-renewal enable\n  varlatch session cleanup") == .none)
    }

    @Test func renewalWindow() {
        let now = Date()
        func status(_ hours: Double, expiring: Bool = false) -> ServerStatus {
            ServerStatus(server: a, issuedAt: now.addingTimeInterval(hours * 3600 - 12 * 3600),
                         expiresAt: now.addingTimeInterval(hours * 3600), expired: hours <= 0, expiring: expiring)
        }
        #expect(!status(10).inRemoteRenewalWindow(now: now))
        #expect(status(1, expiring: true).inRemoteRenewalWindow(now: now))
        #expect(status(-2).inRemoteRenewalWindow(now: now))
        #expect(!status(-25).inRemoteRenewalWindow(now: now))
    }
}

struct RemoteRenewalWordingTests {
    let fake = FakeCLI()

    func renew(_ variant: String, extra: [String: String] = [:]) async -> RemoteRenewalReport {
        fake.set(["FAKE_RENEW": variant].merging(extra) { a, _ in a })
        let result = await CLIProcess.run(FakeCLI.path, ["session", "renew", "--remote", "--server", a, "--wait", "--json"],
                                          environment: fake.environment, timeout: 20)
        return .from(result, credentialId: "crd_x")
    }

    @Test func eachOutcome() async {
        let approved = await renew("approve")
        #expect(approved.approved && approved.exitCode == 0 && approved.text == "Renewed from another device")
        let denied = await renew("deny")
        #expect(denied.exitCode == 77 && denied.text == "Denied on another device")
        let expired = await renew("expire")
        #expect(expired.exitCode == 80 && expired.text == "Expired before anyone approved it")
        let cancelled = await renew("cancel")
        #expect(cancelled.exitCode == 81 && cancelled.text == "Request cancelled")
        let refused = await renew("refuse", extra: ["FAKE_RETRY_AFTER": "2099-01-01T00:00:00Z"])
        #expect(refused.exitCode == 79 && refused.text == "Refused by the server: asked again too soon after a denial")
        #expect(refused.retryAfter == ServerStatus.date("2099-01-01T00:00:00Z"))
        #expect(refused.url == "\(a)/me/renewals/rnw_test")
        let blocked = await renew("refuse", extra: ["FAKE_RULE": "blocked"])
        #expect(blocked.text == "Refused by the server: blocked by an admin")
        let disabled = await renew("disabled")
        #expect(disabled.exitCode == 79 && disabled.text == RemoteRenewalWords.disabled)
        let cancelDisabled = await renew("cancel-disabled")
        #expect(cancelDisabled.exitCode == 81 && cancelDisabled.text == RemoteRenewalWords.disabled)
        let chain = await renew("chain-ended")
        #expect(chain.exitCode == 79 && chain.text == "Chain ended: sign in again")
        let unreachable = await renew("unreachable")
        #expect(unreachable.exitCode == 69 && unreachable.text == "Server unreachable: the request is kept")
        let pending = await renew("pending")
        #expect(pending.exitCode == 75 && pending.text == "Still waiting for approval")
        let other = await renew("other-process")
        #expect(other.text == "Another varlatch command is handling the request")
        // An exit status without words: the CLI's last line, never a dump.
        let crash = await renew("crash")
        #expect(crash.outcome == nil && crash.text == "Failed: panic: at line 3")
    }

    @Test func emptyOrMissingOutcomeFallsBackToExitCodeOrStderr() async {
        let emptyRefused = await renew("empty-outcome", extra: ["FAKE_RENEW_RC": "79"])
        #expect(emptyRefused.outcome == nil && emptyRefused.text == "Refused by the server")
        let emptyDenied = await renew("empty-outcome", extra: ["FAKE_RENEW_RC": "77"])
        #expect(emptyDenied.text == "Denied on another device")
        let emptyPending = await renew("empty-outcome", extra: ["FAKE_RENEW_RC": "75"])
        #expect(emptyPending.text == "Still waiting for approval")
        let emptyStderr = await renew("empty-outcome", extra: ["FAKE_RENEW_RC": "3", "FAKE_RENEW_STDERR": "varlatch: unexpected error"])
        #expect(emptyStderr.text == "Failed: varlatch: unexpected error")
        let missingExpired = await renew("missing-outcome", extra: ["FAKE_RENEW_RC": "80"])
        #expect(missingExpired.outcome == nil && missingExpired.text == "Expired before anyone approved it")
        let missingStderr = await renew("missing-outcome", extra: ["FAKE_RENEW_RC": "3", "FAKE_RENEW_STDERR": "varlatch: disk full"])
        #expect(missingStderr.text == "Failed: varlatch: disk full")
        let missingNoStderr = await renew("missing-outcome", extra: ["FAKE_RENEW_RC": "2"])
        #expect(missingNoStderr.text == "Failed: the CLI exited with status 2")
        // Never an empty string, even with blank detail.
        #expect(RemoteRenewalWords.outcome("", rule: nil, exitCode: 1, detail: "   ") == "Failed: the CLI exited with status 1")
    }

    @Test func statusOutcomesAndExitCodes() {
        func words(_ outcome: String?, _ code: Int32 = -1) -> String {
            RemoteRenewalWords.outcome(outcome, rule: nil, exitCode: code, detail: nil)
        }
        #expect(words("lapsed") == "Chain ended: sign in again")
        #expect(words("sign-in-again") == "Chain ended: sign in again")
        #expect(words("capped") == "Renewal limit reached: sign in again")
        #expect(words("refused") == "Refused by the server")
        #expect(words("not-enrolled") == "Remote renewal is off for this session")
        // Without a document, by exit status (CLI source: 77 denied, 79 refused).
        #expect(words(nil, 77) == "Denied on another device")
        #expect(words(nil, 79) == "Refused by the server")
        #expect(words(nil, 81) == "Request cancelled")
        #expect(words(nil, 2) == "Failed: the CLI exited with status 2")
    }

    @Test func retryText() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = ServerStatus.date("2026-12-05T12:00:00Z")!
        let later = ServerStatus.date("2026-12-05T14:05:00Z")!
        #expect(RemoteRenewalWords.retryText(later, now: now, calendar: calendar, locale: Locale(identifier: "en_GB"))
                == "Ask again after 14:05")
        let tomorrow = ServerStatus.date("2026-12-06T09:30:00Z")!
        let text = RemoteRenewalWords.retryText(tomorrow, now: now, calendar: calendar, locale: Locale(identifier: "en_GB"))
        #expect(text.hasPrefix("Ask again after 06/12/2026") && text.hasSuffix("09:30"))
    }
}

@MainActor
struct RemoteRenewalControllerTests {
    let fake = FakeCLI()

    /// A store and the controller, wired as the app wires them.
    func setUp() async -> (SessionStore, RemoteRenewalController) {
        let store = SessionStore(preferences: Preferences(cliPath: FakeCLI.path), baseEnvironment: fake.environment,
                                 home: fake.dir.path)
        let remote = RemoteRenewalController { store.resolveCLI() }
        remote.pageReadDelay = 0.05
        remote.refreshStatus = { await store.refresh() }
        store.onStatusRead = { remote.statusRead($0, readStartedAt: $1) }
        await remote.checkCapability(version: Version(0, 58, 0))
        return (store, remote)
    }

    var renewCalls: [String] { fake.sessionCalls.filter { $0.contains(" renew ") && !$0.contains("--cancel") } }

    /// Waits for what the controller does after a run (it reads the status
    /// again, which can start another run): true once `condition` holds,
    /// false after `seconds`. For slow machines; never a fixed delay.
    func eventually(_ seconds: Double = 20, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return condition()
    }

    @Test func startsOncePerSourceAndNotAfterAnOutcome() async {
        fake.set(["FAKE_RENEW": "deny"])
        fake.setStatus(FakeCLI.status(FakeCLI.server(a, expiresIn: 1, expiring: true, remote: Remote.enrolled)))
        let (store, remote) = await setUp()
        await store.refresh()
        #expect(remote.waiting == [a])
        await remote.waitUntilIdle()
        #expect(renewCalls == ["cli session renew --remote --server \(a) --wait --json"])
        #expect(remote.row(for: store.servers[0]).line == "Denied on another device")
        // The same credential is not asked for again, whatever the status
        // says next.
        await store.refresh()
        fake.setStatus(FakeCLI.status(FakeCLI.server(a, expiresIn: 1, expiring: true, remote: Remote.outcome("denied"))))
        await store.refresh()
        await remote.waitUntilIdle()
        #expect(renewCalls.count == 1)
        let row = remote.row(for: store.servers[0])
        #expect(row.line == "Denied on another device" && row.isError)
        #expect(row.ask == .available && row.askShown)
        // A new credential (signed in again meanwhile) is a new source.
        fake.setStatus(FakeCLI.status(FakeCLI.server(a, expiresIn: 1, expiring: true, credentialId: "crd_2", remote: Remote.enrolled)))
        await store.refresh()
        #expect(await eventually { renewCalls.count == 2 })
        await remote.waitUntilIdle()
        #expect(renewCalls.count == 2)
    }

    @Test func onlyWhenItShould() async {
        let (store, remote) = await setUp()
        // Not expiring; expired over a day ago; not enrolled; an outcome
        // recorded; a chain still being ended.
        fake.setStatus(FakeCLI.status(
            FakeCLI.server("https://ok.example.com", remote: Remote.enrolled),
            FakeCLI.server("https://old.example.com", expiresIn: -30, expired: true, remote: Remote.enrolled),
            FakeCLI.server("https://none.example.com", expiresIn: 1, expiring: true),
            FakeCLI.server("https://denied.example.com", expiresIn: 1, expiring: true, remote: Remote.outcome("denied")),
            FakeCLI.server("https://ending.example.com", expiresIn: 1, expiring: true, remote: Remote.chainEnd)))
        await store.refresh()
        await remote.waitUntilIdle()
        #expect(renewCalls.isEmpty)
        // Expired within the grace window: asked.
        fake.setStatus(FakeCLI.status(FakeCLI.server(a, expiresIn: -2, expired: true, remote: Remote.enrolled)))
        await store.refresh()
        await remote.waitUntilIdle()
        #expect(renewCalls == ["cli session renew --remote --server \(a) --wait --json"])
    }

    @Test func resumesAPendingRequestAtStartUpOnly() async {
        fake.set(["FAKE_RENEW": "approve"])
        fake.setStatus(FakeCLI.status(FakeCLI.server(a, remote: Remote.pending)))
        let (store, remote) = await setUp()
        await store.refresh()
        await remote.waitUntilIdle()
        #expect(renewCalls == ["cli session renew --remote --server \(a) --wait --json"])

        // A request that shows up later (made elsewhere) is not taken over.
        let other = FakeCLI()
        other.setStatus(FakeCLI.status(FakeCLI.server(a, remote: Remote.enrolled)))
        let store2 = SessionStore(preferences: Preferences(cliPath: FakeCLI.path), baseEnvironment: other.environment,
                                  home: other.dir.path)
        let remote2 = RemoteRenewalController { store2.resolveCLI() }
        remote2.refreshStatus = { await store2.refresh() }
        store2.onStatusRead = { remote2.statusRead($0, readStartedAt: $1) }
        await remote2.checkCapability(version: Version(0, 58, 0))
        await store2.refresh()
        other.setStatus(FakeCLI.status(FakeCLI.server(a, remote: Remote.pending)))
        await store2.refresh()
        await remote2.waitUntilIdle()
        #expect(other.sessionCalls.isEmpty)
        // Its row still shows it, with Cancel and the page.
        let row = remote2.row(for: store2.servers[0])
        #expect(row.line == RemoteRenewalWords.waiting && row.link == page && row.cancel)
        remote2.stopAll()
    }

    @Test func statusBeforeCapabilityStillResumes() async {
        fake.setStatus(FakeCLI.status(FakeCLI.server(a, remote: Remote.pending)))
        let store = SessionStore(preferences: Preferences(cliPath: FakeCLI.path), baseEnvironment: fake.environment,
                                 home: fake.dir.path)
        let remote = RemoteRenewalController { store.resolveCLI() }
        remote.refreshStatus = { await store.refresh() }
        store.onStatusRead = { remote.statusRead($0, readStartedAt: $1) }
        await store.refresh()
        #expect(fake.sessionCalls.isEmpty)
        await remote.checkCapability(version: Version(0, 58, 0))
        await remote.waitUntilIdle()
        #expect(renewCalls.count == 1)
    }

    @Test func oneRunAtATimeAndCancel() async {
        fake.set(["FAKE_RENEW": "hang"])
        fake.setStatus(FakeCLI.status(FakeCLI.server(a, expiresIn: 1, expiring: true, remote: Remote.enrolled)))
        let (store, remote) = await setUp()
        await store.refresh()
        #expect(remote.waiting == [a])
        var row = remote.row(for: store.servers[0])
        #expect(row.line == RemoteRenewalWords.waiting && row.cancel && row.working && row.ask == nil)
        // The request was sent: the status names its page.
        fake.setStatus(FakeCLI.status(FakeCLI.server(a, expiresIn: 1, expiring: true, remote: Remote.pending)))
        await store.refresh()
        row = remote.row(for: store.servers[0])
        #expect(row.link == page)
        // No second run, asked for or not.
        remote.askOnPhone(a)
        await store.refresh()
        #expect(renewCalls.count == 1)

        fake.set(["FAKE_RENEW": "hang", "FAKE_CANCEL": "cancelled"])
        fake.setStatus(FakeCLI.status(FakeCLI.server(a, expiresIn: 1, expiring: true, remote: Remote.outcome("cancelled"))))
        await remote.cancel(a)
        #expect(remote.waiting.isEmpty)
        #expect(fake.sessionCalls.last == "cli session renew --remote --cancel --server \(a) --json")
        row = remote.row(for: store.servers[0])
        #expect(row.line == "Request cancelled" && !row.cancel)
        #expect(row.ask == .available && row.askShown)
        await remote.waitUntilIdle()
        #expect(renewCalls.count == 1)
    }

    @Test func cancelWithNothingWaiting() async {
        fake.set(["FAKE_RENEW": "hang"])
        fake.setStatus(FakeCLI.status(FakeCLI.server(a, expiresIn: 1, expiring: true, remote: Remote.pending)))
        let (store, remote) = await setUp()
        await store.refresh()
        #expect(remote.waiting == [a])
        // `--cancel` with no request waiting exits 0 with outcome `none`:
        // clears the waiting row and never shows as an error.
        fake.set(["FAKE_RENEW": "hang", "FAKE_CANCEL": "none"])
        fake.setStatus(FakeCLI.status(FakeCLI.server(a, expiresIn: 1, expiring: true, remote: Remote.enrolled)))
        await remote.cancel(a)
        await remote.waitUntilIdle()
        #expect(remote.waiting.isEmpty && remote.reports[a] == nil)
        let row = remote.row(for: store.servers[0])
        #expect(row.line == nil && !row.isError && !row.cancel && row.notice == nil)
    }

    @Test func cancelAlreadyDeniedOrExpired() async {
        for (variant, expectedLine) in [("denied", "Denied on another device"),
                                        ("expired", "Expired before anyone approved it")] {
            let cli = FakeCLI()
            cli.set(["FAKE_RENEW": "hang"])
            cli.setStatus(FakeCLI.status(FakeCLI.server(a, expiresIn: 1, expiring: true, remote: Remote.pending)))
            let store = SessionStore(preferences: Preferences(cliPath: FakeCLI.path), baseEnvironment: cli.environment,
                                     home: cli.dir.path)
            let remote = RemoteRenewalController { store.resolveCLI() }
            remote.pageReadDelay = 0.05
            remote.refreshStatus = { await store.refresh() }
            store.onStatusRead = { remote.statusRead($0, readStartedAt: $1) }
            await remote.checkCapability(version: Version(0, 58, 0))
            await store.refresh()
            #expect(remote.waiting == [a], "\(variant)")
            cli.set(["FAKE_RENEW": "hang", "FAKE_CANCEL": variant])
            cli.setStatus(FakeCLI.status(FakeCLI.server(a, expiresIn: 1, expiring: true, remote: Remote.outcome(variant))))
            await remote.cancel(a)
            await remote.waitUntilIdle()
            let row = remote.row(for: store.servers[0])
            #expect(row.line == expectedLine && row.isError && !row.cancel, "\(variant)")
            #expect(row.ask == .available && row.askShown && row.notice == nil, "\(variant)")
        }
    }

    @Test func askOnPhoneHonoursRetryAfter() async {
        let soon = Date().addingTimeInterval(3600)
        fake.set(["FAKE_RENEW": "refuse", "FAKE_RETRY_AFTER": iso(soon)])
        fake.setStatus(FakeCLI.status(FakeCLI.server(a, remote: Remote.outcome("refused", retryAfter: iso(soon)))))
        let (store, remote) = await setUp()
        await store.refresh()
        var row = remote.row(for: store.servers[0])
        #expect(row.line == "Refused by the server")
        #expect(row.askShown)
        guard case .notBefore(let date)? = row.ask else {
            Issue.record("Ask on Phone should wait")
            return
        }
        #expect(abs(date.timeIntervalSince(soon)) < 1)
        remote.askOnPhone(a)
        await remote.waitUntilIdle()
        #expect(renewCalls.isEmpty)
        // Once the time has passed it asks; the server's new retryAfter
        // holds it back again.
        fake.setStatus(FakeCLI.status(FakeCLI.server(a, remote: Remote.outcome("refused", retryAfter: iso(Date().addingTimeInterval(-60))))))
        await store.refresh()
        #expect(remote.row(for: store.servers[0]).ask == .available)
        remote.askOnPhone(a)
        await remote.waitUntilIdle()
        #expect(renewCalls.count == 1)
        row = remote.row(for: store.servers[0])
        #expect(row.line == "Refused by the server: asked again too soon after a denial")
        if case .notBefore? = row.ask {} else { Issue.record("the report's retryAfter should hold Ask on Phone back") }
    }

    @Test func askOnPhoneShowsWhileTheMachineCanStillAsk() async {
        fake.setStatus(FakeCLI.status())
        let (_, remote) = await setUp()
        let now = Date()
        func row(_ hours: Double, _ state: RemoteRenewalStatus) -> RemoteRenewalController.Row {
            remote.row(for: ServerStatus(server: a, issuedAt: now.addingTimeInterval((hours - 12) * 3600),
                                         expiresAt: now.addingTimeInterval(hours * 3600), expired: hours <= 0,
                                         expiring: hours > 0 && hours < 2, remoteRenewal: state), now: now)
        }
        // Never asked before: about to end, or off for a month.
        #expect(row(1, .init(enrolled: true)).askShown)
        #expect(row(-720, .init(enrolled: true)).askShown)
        #expect(row(-720, .init(enrolled: true, canAsk: true)).askShown)
        #expect(!row(10, .init(enrolled: true)).askShown)
        // The server said it can no longer ask, also after an earlier answer.
        #expect(row(-720, .init(enrolled: true, canAsk: false)).ask == nil)
        let denied = row(-1, .init(enrolled: true, lastOutcome: "denied", canAsk: false))
        #expect(denied.ask == nil && !denied.askShown && denied.line != nil)
    }

    @Test func manualAskAndApproval() async {
        fake.set(["FAKE_RENEW": "approve"])
        fake.setStatus(FakeCLI.status(FakeCLI.server(a, remote: Remote.enrolled)))
        let (store, remote) = await setUp()
        await store.refresh()
        var row = remote.row(for: store.servers[0])
        // Enrolled and idle: in the menu, not on the row.
        #expect(row.ask == .available && !row.askShown && row.line == nil && row.toggle == .on)
        // Approved: the CLI stores a new credential.
        fake.setStatus(FakeCLI.status(FakeCLI.server(a, credentialId: "crd_2", remote: Remote.enrolled)))
        remote.askOnPhone(a)
        await remote.waitUntilIdle()
        #expect(renewCalls.count == 1)
        // The report goes once the new credential is read.
        #expect(await eventually { remote.reports.isEmpty && store.servers.first?.credentialId == "crd_2" })
        row = remote.row(for: store.servers[0])
        #expect(row.line == nil && remote.reports.isEmpty)
    }

    @Test func resumesWithWhoamiAfterUnreachableOrPending() async {
        // After --wait ends 69 (unreachable) or 75 (still pending) while
        // `pending` stays set, the row keeps link, Cancel and notice, never
        // runs a second `session renew --remote`, and runs bounded `whoami`
        // until the request settles (approved, denied, or expired).
        let cases: [(String, String, String, String, String?)] = [
            ("unreachable", "Server unreachable: the request is kept", "approved",
             FakeCLI.status(FakeCLI.server(a, credentialId: "crd_2", remote: Remote.enrolled)), nil),
            ("pending", "Still waiting for approval", "denied",
             FakeCLI.status(FakeCLI.server(a, remote: Remote.outcome("denied"))), "Denied on another device"),
            ("unreachable", "Server unreachable: the request is kept", "expired",
             FakeCLI.status(FakeCLI.server(a, remote: Remote.outcome("expired"))), "Expired before anyone approved it"),
        ]
        for (variant, expectedNotice, settled, settledStatus, expectedLine) in cases {
            let cli = FakeCLI()
            cli.set(["FAKE_RENEW": variant, "FAKE_WHOAMI_AFTER": "2"])
            cli.setStatus(FakeCLI.status(FakeCLI.server(a, remote: Remote.pending)))
            cli.setWhoamiStatus(settledStatus)
            let store = SessionStore(preferences: Preferences(cliPath: FakeCLI.path), baseEnvironment: cli.environment,
                                     home: cli.dir.path)
            let remote = RemoteRenewalController { store.resolveCLI() }
            remote.pageReadDelay = 0.05
            remote.resumeBaseDelay = 0.05
            remote.resumeMaxDelay = 0.1
            remote.refreshStatus = { await store.refresh() }
            store.onStatusRead = { remote.statusRead($0, readStartedAt: $1) }
            await remote.checkCapability(version: Version(0, 58, 0))
            await store.refresh()
            await remote.waitUntilIdle()
            // Immediately after 69/75: not stuck working, keeps link/Cancel/notice/Ask.
            var row = remote.row(for: store.servers[0])
            #expect(!row.working && remote.waiting.isEmpty, "\(variant)/\(settled)")
            #expect(row.line == RemoteRenewalWords.waiting && row.link == page && row.cancel, "\(variant)/\(settled)")
            #expect(row.notice == expectedNotice, "\(variant)/\(settled)")
            #expect(row.ask == .available && row.askShown, "\(variant)/\(settled)")
            // Wait for bounded `whoami` to run twice (retry + settle) and clear pending.
            #expect(await eventually {
                store.servers.first?.remoteRenewal.pending == nil
            }, "\(variant)/\(settled)")
            await remote.waitUntilIdle()
            let renews = cli.sessionCalls.filter { $0.contains(" renew ") && !$0.contains("--cancel") }
            #expect(renews.count == 1, "\(variant)/\(settled)")
            #expect(cli.whoamiCalls == [
                "cli whoami --server \(a) --json",
                "cli whoami --server \(a) --json",
            ], "\(variant)/\(settled)")
            row = remote.row(for: store.servers[0])
            #expect(row.line == expectedLine && !row.cancel && row.notice == nil, "\(variant)/\(settled)")
            if expectedLine == nil {
                #expect(store.servers.first?.credentialId == "crd_2" && remote.reports.isEmpty, "\(variant)/\(settled)")
            } else {
                #expect(row.isError && row.ask == .available && row.askShown, "\(variant)/\(settled)")
            }
            remote.stopAll()
        }
    }

    @Test func resumeStopsOnExpiryOrRemoval() async {
        // 1) Expired pending request: `whoami` does not keep polling.
        let expiredPending = #"{"enrolled":true,"pending":{"requestedAt":"2020-01-01T00:00:00.000Z","expiresAt":"2020-01-01T00:10:00.000Z","url":"\#(page)"},"lastOutcome":null,"retryAfter":null,"chainEndPending":false}"#
        let cli1 = FakeCLI()
        cli1.set(["FAKE_RENEW": "unreachable"])
        cli1.setStatus(FakeCLI.status(FakeCLI.server(a, remote: expiredPending)))
        let store1 = SessionStore(preferences: Preferences(cliPath: FakeCLI.path), baseEnvironment: cli1.environment,
                                  home: cli1.dir.path)
        let remote1 = RemoteRenewalController { store1.resolveCLI() }
        remote1.pageReadDelay = 0.05
        remote1.resumeBaseDelay = 0.03
        remote1.resumeMaxDelay = 0.05
        remote1.refreshStatus = { await store1.refresh() }
        store1.onStatusRead = { remote1.statusRead($0, readStartedAt: $1) }
        await remote1.checkCapability(version: Version(0, 58, 0))
        await store1.refresh()
        await remote1.waitUntilIdle()
        try? await Task.sleep(nanoseconds: 120_000_000)
        #expect(cli1.whoamiCalls.isEmpty)
        remote1.stopAll()

        // 2) Server removed while resuming: `whoami` stops.
        let cli2 = FakeCLI()
        cli2.set(["FAKE_RENEW": "unreachable", "FAKE_WHOAMI": "unreachable"])
        cli2.setStatus(FakeCLI.status(FakeCLI.server(a, remote: Remote.pending)))
        let store2 = SessionStore(preferences: Preferences(cliPath: FakeCLI.path), baseEnvironment: cli2.environment,
                                  home: cli2.dir.path)
        let remote2 = RemoteRenewalController { store2.resolveCLI() }
        remote2.pageReadDelay = 0.05
        remote2.resumeBaseDelay = 0.03
        remote2.resumeMaxDelay = 0.05
        remote2.refreshStatus = { await store2.refresh() }
        store2.onStatusRead = { remote2.statusRead($0, readStartedAt: $1) }
        await remote2.checkCapability(version: Version(0, 58, 0))
        await store2.refresh()
        await remote2.waitUntilIdle()
        #expect(await eventually { cli2.whoamiCalls.count >= 1 })
        cli2.setStatus(FakeCLI.status())
        await store2.refresh()
        await remote2.waitUntilIdle()
        let countAfterRemoval = cli2.whoamiCalls.count
        try? await Task.sleep(nanoseconds: 150_000_000)
        #expect(cli2.whoamiCalls.count == countAfterRemoval)
        remote2.stopAll()
    }

    @Test func delayedStatusReadDoesNotPruneOrLoseResume() async throws {
        // (a) A status read started BEFORE a manual retry finishes AFTER the
        // retry ends 69 (unreachable): that stale read must NOT prune the
        // newer transient report or lose the background resume, and ONLY
        // `whoami` settles the request (no manual write of the outcome).
        fake.setStatus(FakeCLI.status(FakeCLI.server(a, remote: Remote.outcome("denied"))))
        let (store, remote) = await setUp()
        remote.resumeBaseDelay = 0.05
        remote.resumeMaxDelay = 0.1
        await store.refresh()
        #expect(remote.row(for: store.servers[0]).line == "Denied on another device")

        let gate = fake.dir.appendingPathComponent("gate")
        let started = fake.dir.appendingPathComponent("status-started")
        try "".write(to: gate, atomically: true, encoding: .utf8)
        fake.set(["FAKE_STATUS_GATE": "gate", "FAKE_RENEW": "unreachable"])
        fake.setWhoamiStatus(FakeCLI.status(FakeCLI.server(a, remote: Remote.outcome("expired"))))

        var observedAfterStaleRead: RemoteRenewalReport?
        var readsSeen = 0
        store.onStatusRead = { servers, readStartedAt in
            readsSeen += 1
            remote.statusRead(servers, readStartedAt: readStartedAt)
            if readsSeen == 1 {
                observedAfterStaleRead = remote.reports[a]
            }
        }

        let slowRefresh = Task { await store.refresh() }
        #expect(await eventually { FileManager.default.fileExists(atPath: started.path) })

        // While the older status read is still in flight, start a manual retry
        // that completes with 69 (unreachable).
        remote.askOnPhone(a)
        #expect(await eventually { remote.reports[a]?.outcome == "unreachable" })

        // Release the older status read (which snapshotted `denied`, pending=nil)
        // and let the queued post-retry status read see `pending` in the journal.
        fake.set(["FAKE_RENEW": "unreachable"])
        fake.setStatus(FakeCLI.status(FakeCLI.server(a, remote: Remote.pending)))
        try? FileManager.default.removeItem(at: gate)
        await slowRefresh.value

        #expect(observedAfterStaleRead?.outcome == "unreachable")
        // Without any manual write of the outcome, `whoami` resumes and settles
        // the pending request to `expired`, pruning the stale 69 report.
        #expect(await eventually {
            store.servers.first?.remoteRenewal.pending == nil
                && store.servers.first?.remoteRenewal.lastOutcome == "expired"
        })
        await remote.waitUntilIdle()
        #expect(renewCalls.count == 1)
        #expect(fake.whoamiCalls == ["cli whoami --server \(a) --json"])
        #expect(remote.reports[a] == nil)
        #expect(remote.row(for: store.servers[0]).line == "Expired before anyone approved it")
        remote.stopAll()
    }

    @Test func cancelReturningUnreachableStillResumesWithWhoami() async {
        // (b) Cancel returning 69 with the journal still pending keeps the
        // waiting row and resumes via `whoami` on the next read until settled.
        fake.set(["FAKE_RENEW": "hang"])
        fake.setStatus(FakeCLI.status(FakeCLI.server(a, remote: Remote.pending)))
        fake.setWhoamiStatus(FakeCLI.status(FakeCLI.server(a, remote: Remote.outcome("denied"))))
        let (store, remote) = await setUp()
        remote.resumeBaseDelay = 0.05
        remote.resumeMaxDelay = 0.1
        await store.refresh()
        #expect(remote.waiting == [a])
        #expect(await eventually { renewCalls.count == 1 })

        fake.set(["FAKE_RENEW": "hang", "FAKE_CANCEL": "unreachable"])
        await remote.cancel(a)
        var row = remote.row(for: store.servers[0])
        #expect(!row.working && remote.waiting.isEmpty)
        #expect(row.line == RemoteRenewalWords.waiting && row.link == page && row.cancel)
        #expect(row.notice == "Server unreachable: the request is kept")

        #expect(await eventually {
            store.servers.first?.remoteRenewal.pending == nil
                && store.servers.first?.remoteRenewal.lastOutcome == "denied"
        })
        await remote.waitUntilIdle()
        #expect(renewCalls.count == 1)
        #expect(fake.whoamiCalls == ["cli whoami --server \(a) --json"])
        row = remote.row(for: store.servers[0])
        #expect(row.line == "Denied on another device" && row.isError && !row.cancel && row.notice == nil)
        remote.stopAll()
    }

    @Test func disableFailingWhileResumeTickFiresStillContinuesResume() async {
        // (c) Disable failing while a resume tick fires skips that tick
        // without tearing down the schedule, then resume continues via `whoami`.
        fake.set(["FAKE_RENEW": "unreachable", "FAKE_DISABLE": "unreachable", "FAKE_DISABLE_SLEEP": "0.45"])
        fake.setStatus(FakeCLI.status(FakeCLI.server(a, remote: Remote.pending)))
        fake.setWhoamiStatus(FakeCLI.status(FakeCLI.server(a, credentialId: "crd_2", remote: Remote.enrolled)))
        let (store, remote) = await setUp()
        remote.resumeBaseDelay = 0.15
        remote.resumeMaxDelay = 0.25
        await store.refresh()
        await remote.waitUntilIdle()
        #expect(fake.whoamiCalls.isEmpty)

        // Start disable right away; the 150ms resume tick fires during the 450ms
        // disable call, skips without calling `whoami`, and then continues once
        // disable finishes (failed).
        await remote.disable(a)
        #expect(fake.whoamiCalls.isEmpty)
        #expect(remote.notices[a] == "Server unreachable: remote renewal is unchanged")

        #expect(await eventually {
            store.servers.first?.credentialId == "crd_2"
                && store.servers.first?.remoteRenewal.pending == nil
        })
        await remote.waitUntilIdle()
        #expect(renewCalls.count == 1)
        #expect(fake.whoamiCalls == ["cli whoami --server \(a) --json"])
        let row = remote.row(for: store.servers[0])
        #expect(row.line == nil && !row.cancel && row.notice == nil)
        remote.stopAll()
    }

    @Test func unreachableWithNullURLAfterPageReadRemembersLinkAndSettlesToDenied() async throws {
        // (d) `--wait` ends 69 with null URL after the page read observed a
        // pending request: the row still keeps its link and resumes, and a
        // denial recorded by another contact shows as denied, not unreachable.
        // Gated so `--wait` cannot finish before the page read runs on slow CI.
        let gate = fake.dir.appendingPathComponent("renew-gate")
        try "".write(to: gate, atomically: true, encoding: .utf8)
        fake.set(["FAKE_RENEW": "unreachable-no-url", "FAKE_RENEW_GATE": "renew-gate"])
        fake.setStatus(FakeCLI.status(FakeCLI.server(a, expiresIn: 1, expiring: true, remote: Remote.enrolled)))
        fake.setRenewPendingStatus(FakeCLI.status(FakeCLI.server(a, expiresIn: 1, expiring: true, remote: Remote.pending)))
        let (store, remote) = await setUp()
        remote.pageReadDelay = 0.05
        remote.resumeBaseDelay = 60
        await store.refresh()
        #expect(remote.waiting == [a])

        // Wait until the page read observes the pending request while `--wait`
        // is still gated and running.
        #expect(await eventually { store.servers.first?.remoteRenewal.pending?.url == page })
        #expect(remote.waiting == [a])

        // Release `--wait` to exit 69 with null URL.
        try? FileManager.default.removeItem(at: gate)
        await remote.waitUntilIdle()
        #expect(remote.reports[a]?.outcome == "unreachable")
        #expect(remote.reports[a]?.url == page)
        var row = remote.row(for: store.servers[0])
        #expect(row.line == RemoteRenewalWords.waiting && row.link == page && row.cancel)
        #expect(row.notice == "Server unreachable: the request is kept")

        // Another contact records a denial: the next status read prunes the
        // unreachable report and shows denied.
        fake.setStatus(FakeCLI.status(FakeCLI.server(a, expiresIn: 1, expiring: true, remote: Remote.outcome("denied"))))
        await store.refresh()
        #expect(remote.reports[a] == nil)
        row = remote.row(for: store.servers[0])
        #expect(row.line == "Denied on another device" && row.isError && !row.cancel && row.notice == nil)
        remote.stopAll()
    }

    @Test func resumeClampsBeforeExpiryForStillPendingAndFailedCancel() async {
        // 1) Exit 75 (still pending) with ~10s left and the real 60s backoff
        // clamps to `expiresAt - now - 5s`, so `whoami` runs before expiry
        // instead of sleeping 60s past it.
        let cli1 = FakeCLI()
        let expiresSoon = Date().addingTimeInterval(10)
        cli1.set(["FAKE_RENEW": "pending"])
        cli1.setStatus(FakeCLI.status(FakeCLI.server(a, remote: Remote.pending(expiresAt: expiresSoon))))
        cli1.setWhoamiStatus(FakeCLI.status(FakeCLI.server(a, remote: Remote.outcome("expired"))))
        let store1 = SessionStore(preferences: Preferences(cliPath: FakeCLI.path), baseEnvironment: cli1.environment,
                                  home: cli1.dir.path)
        let remote1 = RemoteRenewalController { store1.resolveCLI() }
        remote1.pageReadDelay = 0.05
        remote1.resumeBaseDelay = 60
        remote1.resumeMaxDelay = 600
        remote1.refreshStatus = { await store1.refresh() }
        store1.onStatusRead = { remote1.statusRead($0, readStartedAt: $1) }
        await remote1.checkCapability(version: Version(0, 58, 0))
        await store1.refresh()
        await remote1.waitUntilIdle()
        // Should settle well before `expiresSoon` (at ~5s, not 60s).
        #expect(await eventually(9) {
            store1.servers.first?.remoteRenewal.pending == nil
                && store1.servers.first?.remoteRenewal.lastOutcome == "expired"
        })
        #expect(Date() < expiresSoon)
        #expect(cli1.whoamiCalls == ["cli whoami --server \(a) --json"])
        #expect(remote1.row(for: store1.servers[0]).line == "Expired before anyone approved it")
        remote1.stopAll()

        // 2) Failed Cancel (69) near expiry (~5.2s left) with 60s backoff does
        // not push `whoami` past expiry; it runs before expiry and settles.
        let cli2 = FakeCLI()
        let expiresNear = Date().addingTimeInterval(5.2)
        cli2.set(["FAKE_RENEW": "hang"])
        cli2.setStatus(FakeCLI.status(FakeCLI.server(a, remote: Remote.pending(expiresAt: expiresNear))))
        cli2.setWhoamiStatus(FakeCLI.status(FakeCLI.server(a, credentialId: "crd_2", remote: Remote.enrolled)))
        let store2 = SessionStore(preferences: Preferences(cliPath: FakeCLI.path), baseEnvironment: cli2.environment,
                                  home: cli2.dir.path)
        let remote2 = RemoteRenewalController { store2.resolveCLI() }
        remote2.pageReadDelay = 0.05
        remote2.resumeBaseDelay = 60
        remote2.resumeMaxDelay = 600
        remote2.refreshStatus = { await store2.refresh() }
        store2.onStatusRead = { remote2.statusRead($0, readStartedAt: $1) }
        await remote2.checkCapability(version: Version(0, 58, 0))
        await store2.refresh()
        #expect(await eventually { cli2.sessionCalls.count == 1 })
        cli2.set(["FAKE_RENEW": "hang", "FAKE_CANCEL": "unreachable"])
        await remote2.cancel(a)
        #expect(await eventually(4) {
            store2.servers.first?.credentialId == "crd_2"
                && store2.servers.first?.remoteRenewal.pending == nil
        })
        #expect(Date() < expiresNear)
        #expect(cli2.whoamiCalls == ["cli whoami --server \(a) --json"])
        remote2.stopAll()
    }

    @Test func transientExplanationIsTiedToItsRequestId() async {
        // A 69/75 explanation belongs to its request id and must never show on
        // a row whose pending request id differs (e.g. a replacement request
        // created elsewhere).
        let page2 = "https://a.example.com/me/renewals/rnw_2"
        for (variant, expectedNotice) in [("unreachable", "Server unreachable: the request is kept"),
                                          ("pending", "Still waiting for approval")] {
            let cli = FakeCLI()
            cli.set(["FAKE_RENEW": variant, "FAKE_REQUEST_ID": "rnw_1"])
            cli.setStatus(FakeCLI.status(FakeCLI.server(a, remote: Remote.pending)))
            let store = SessionStore(preferences: Preferences(cliPath: FakeCLI.path), baseEnvironment: cli.environment,
                                     home: cli.dir.path)
            let remote = RemoteRenewalController { store.resolveCLI() }
            remote.pageReadDelay = 0.05
            remote.resumeBaseDelay = 60
            remote.refreshStatus = { await store.refresh() }
            store.onStatusRead = { remote.statusRead($0, readStartedAt: $1) }
            await remote.checkCapability(version: Version(0, 58, 0))
            await store.refresh()
            await remote.waitUntilIdle()
            var row = remote.row(for: store.servers[0])
            #expect(row.link == page && row.notice == expectedNotice, "\(variant)")

            // Even before statusRead prunes it, row(for:) hides the old
            // request's explanation on a different pending request id.
            let replacement = ServerStatus(
                server: a, credentialId: "crd_x",
                remoteRenewal: RemoteRenewalStatus(
                    enrolled: true,
                    pending: .init(expiresAt: Date().addingTimeInterval(600), url: page2)))
            row = remote.row(for: replacement)
            #expect(row.line == RemoteRenewalWords.waiting && row.link == page2 && row.notice == nil, "\(variant)")

            // Once statusRead sees the replacement pending request, the old
            // transient report is pruned as well.
            cli.setStatus(FakeCLI.status(FakeCLI.server(
                a, remote: Remote.pending(url: page2, expiresAt: Date().addingTimeInterval(600)))))
            await store.refresh()
            #expect(remote.reports[a] == nil, "\(variant)")
            row = remote.row(for: store.servers[0])
            #expect(row.line == RemoteRenewalWords.waiting && row.link == page2 && row.notice == nil, "\(variant)")
            remote.stopAll()
        }
    }

    @Test func disabledSessionBehaviour() async {
        fake.setStatus(FakeCLI.status(FakeCLI.server(a, expiresIn: 1, expiring: true, remote: Remote.disabled)))
        let (store, remote) = await setUp()
        await store.refresh()
        await remote.waitUntilIdle()
        // Never starts an automatic renew for a disabled server.
        #expect(renewCalls.isEmpty)
        var row = remote.row(for: store.servers[0])
        #expect(row.toggle == .disabled)
        #expect(row.line == RemoteRenewalWords.disabled && !row.isError)
        #expect(row.ask == nil && !row.askShown && row.notice == nil)
        // Neither Ask on Phone nor turning the switch on runs the CLI.
        remote.askOnPhone(a)
        await remote.setRemoteRenewal(true, for: a)
        await remote.waitUntilIdle()
        #expect(fake.sessionCalls.isEmpty)
        // Signing in again (new credential without disabled) restores normal state.
        fake.setStatus(FakeCLI.status(FakeCLI.server(a, credentialId: "crd_2")))
        await store.refresh()
        row = remote.row(for: store.servers[0])
        #expect(row.toggle == .off && row.line == nil)
    }

    @Test func disabledWithWaitingRequestStillShowsAndSettles() async {
        // At start-up, a disabled server with `pending` set shows the Waiting
        // row (toggle disabled, Ask on Phone hidden) and settles via bounded
        // `whoami`, NEVER running `session renew --remote`.
        fake.set(["FAKE_RENEW": "hang"])
        fake.setStatus(FakeCLI.status(FakeCLI.server(a, remote: Remote.disabledPending)))
        fake.setWhoamiStatus(FakeCLI.status(FakeCLI.server(a, remote: Remote.disabledCancelled)))
        let (store, remote) = await setUp()
        remote.resumeBaseDelay = 0.05
        remote.resumeMaxDelay = 0.1
        await store.refresh()
        // Never runs `session renew --remote` on a disabled server.
        #expect(remote.waiting.isEmpty && fake.sessionCalls.isEmpty)
        var row = remote.row(for: store.servers[0])
        #expect(row.toggle == .disabled)
        #expect(row.line == RemoteRenewalWords.waiting && row.link == page && row.cancel)
        #expect(row.ask == nil && !row.askShown)
        // Bounded `whoami` resumes and settles the pending request into the
        // disabled state, with zero `session renew` calls.
        #expect(await eventually { store.servers.first?.remoteRenewal.pending == nil })
        await remote.waitUntilIdle()
        #expect(fake.sessionCalls.isEmpty)
        #expect(fake.whoamiCalls == ["cli whoami --server \(a) --json"])
        row = remote.row(for: store.servers[0])
        #expect(row.toggle == .disabled && row.line == RemoteRenewalWords.disabled && !row.cancel && row.ask == nil && row.notice == nil)
        remote.stopAll()
    }

    @Test func disableStopsRunningWhoamiFirstAndKeepsFailureNotice() async {
        // One CLI child per server: a slow background `whoami` running when
        // Disable starts is terminated and awaited BEFORE `disable` runs, and
        // a failing disable keeps its notice even if the credential changed
        // during that same action (while a later fresh sign-in still drops it).
        fake.set(["FAKE_RENEW": "unreachable", "FAKE_WHOAMI_SLEEP": "30", "FAKE_DISABLE": "not-accepted"])
        fake.setStatus(FakeCLI.status(FakeCLI.server(a, remote: Remote.pending)))
        let (store, remote) = await setUp()
        remote.resumeBaseDelay = 0.05
        remote.resumeMaxDelay = 0.1
        await store.refresh()
        await remote.waitUntilIdle()

        // Wait until the slow background `whoami` child is actively running.
        let whoamiStarted = fake.dir.appendingPathComponent("whoami-started")
        #expect(await eventually { FileManager.default.fileExists(atPath: whoamiStarted.path) })
        #expect(remote.hasRunningWhoami(for: a))

        // Even if the credential on disk changes during the failing disable,
        // the failure notice is kept (not pruned by disable's own refresh).
        fake.setStatus(FakeCLI.status(FakeCLI.server(a, credentialId: "crd_2", remote: Remote.enrolled)))
        await remote.disable(a)

        let calls = fake.calls
        let whoamiIdx = calls.firstIndex(of: "cli whoami --server \(a) --json")
        let termIdx = calls.firstIndex(of: "whoami-terminated")
        let disableIdx = calls.firstIndex(of: "cli session remote-renewal disable --server \(a)")
        #expect(whoamiIdx != nil && termIdx != nil && disableIdx != nil)
        if let whoamiIdx, let termIdx, let disableIdx {
            #expect(whoamiIdx < termIdx && termIdx < disableIdx)
        }
        #expect(!calls.contains("whoami-finished"))
        #expect(remote.notices[a] == "The stored session was not accepted: sign in again")
        #expect(remote.row(for: store.servers[0]).notice == "The stored session was not accepted: sign in again")

        // A later fresh sign-in still drops the old failure notice.
        fake.setStatus(FakeCLI.status(FakeCLI.server(a, credentialId: "crd_3")))
        await store.refresh()
        #expect(remote.notices[a] == nil && remote.row(for: store.servers[0]).notice == nil)
        remote.stopAll()
    }

    @Test func enableConfirmOnPhone() async {
        fake.set(["FAKE_ENABLE": "pending", "FAKE_ENABLE_WAIT": "hang"])
        fake.setStatus(FakeCLI.status(FakeCLI.server(a)))
        let (store, remote) = await setUp()
        await store.refresh()
        #expect(remote.row(for: store.servers[0]).toggle == .off)
        await remote.setRemoteRenewal(true, for: a)
        var row = remote.row(for: store.servers[0])
        #expect(row.toggle == .confirming)
        #expect(row.line == RemoteRenewalWords.confirming)
        #expect(row.link == "\(a)/me/renewal-enrollments/enr_test")
        // The waiting run has started by now; give it a moment to log.
        for _ in 0..<100 where fake.sessionCalls.count < 2 { try? await Task.sleep(nanoseconds: 20_000_000) }
        #expect(fake.sessionCalls == [
            "cli session remote-renewal enable --server \(a) --no-wait --json",
            "cli session remote-renewal enable --server \(a) --json",
        ])
        // Off while confirming: stops waiting, then disables.
        await remote.setRemoteRenewal(false, for: a)
        await remote.waitUntilIdle()
        #expect(fake.sessionCalls.last == "cli session remote-renewal disable --server \(a)")
        row = remote.row(for: store.servers[0])
        #expect(row.toggle == .off && row.line == nil && row.notice == nil)
    }

    @Test func enableConfirmedAndExpired() async {
        fake.set(["FAKE_ENABLE": "pending", "FAKE_ENABLE_WAIT": "confirmed"])
        fake.setStatus(FakeCLI.status(FakeCLI.server(a)))
        let (store, remote) = await setUp()
        await store.refresh()
        fake.setStatus(FakeCLI.status(FakeCLI.server(a, remote: Remote.enrolled)))
        await remote.enable(a)
        await remote.waitUntilIdle()
        var row = remote.row(for: store.servers[0])
        #expect(row.toggle == .on && row.notice == nil && remote.enrollments.isEmpty)

        fake.set(["FAKE_ENABLE": "pending", "FAKE_ENABLE_WAIT": "expired"])
        fake.setStatus(FakeCLI.status(FakeCLI.server(a)))
        await remote.enable(a)
        await remote.waitUntilIdle()
        row = remote.row(for: store.servers[0])
        #expect(row.toggle == .off && row.notice == "Remote renewal was not confirmed in time")
    }

    @Test func enableRefusals() async {
        fake.setStatus(FakeCLI.status(FakeCLI.server(a)))
        let (store, remote) = await setUp()
        await store.refresh()
        let cases: [([String: String], String)] = [
            (["FAKE_ENABLE": "token-entry"], "This session came from a token: sign in at this Mac to use remote renewal"),
            (["FAKE_ENABLE": "oidc-entry"], "This session came from an OIDC sign-in: sign in at this Mac to use remote renewal"),
            (["FAKE_ENABLE": "no-sign-in-method"],
             "This session has no sign-in method recorded (a token, or an older CLI): sign in again at this Mac first"),
            (["FAKE_ENABLE": "chain-end-pending"], "An earlier sign-out is still finishing: clean up first"),
            (["FAKE_ENABLE": "blocked"], "Remote renewal is blocked by an admin on this server"),
            (["FAKE_ENABLE": "disabled"], RemoteRenewalWords.disabled),
            (["FAKE_ENABLE": "too-old"], "This server is too old for remote renewal"),
            (["FAKE_AGENT_RUN": "1"], "Not available inside an agent-safe run"),
        ]
        for (variables, words) in cases {
            fake.set(variables)
            await remote.enable(a)
            await remote.waitUntilIdle()
            #expect(remote.row(for: store.servers[0]).notice == words, "\(variables)")
            #expect(remote.enrollments.isEmpty)
        }
        // Already enrolled reads as on, without a notice.
        fake.set(["FAKE_ENABLE": "already-enrolled"])
        await remote.enable(a)
        #expect(remote.notices[a] == nil)
        // When enable refuses with disabled and status now marks it disabled,
        // the note shows once (on line, not duplicated in notice); a fresh
        // sign-in drops the old notice instead of letting it reappear.
        fake.set(["FAKE_ENABLE": "disabled"])
        fake.setStatus(FakeCLI.status(FakeCLI.server(a, remote: Remote.disabled)))
        await remote.enable(a)
        var row = remote.row(for: store.servers[0])
        #expect(row.toggle == .disabled && row.line == RemoteRenewalWords.disabled && row.notice == nil)
        fake.setStatus(FakeCLI.status(FakeCLI.server(a, credentialId: "crd_2")))
        await store.refresh()
        row = remote.row(for: store.servers[0])
        #expect(remote.notices[a] == nil && row.toggle == .off && row.line == nil && row.notice == nil)
    }

    @Test func disableFailures() async {
        fake.setStatus(FakeCLI.status(FakeCLI.server(a, remote: Remote.enrolled)))
        let (store, remote) = await setUp()
        await store.refresh()
        let cases: [([String: String], String?)] = [
            ([:], nil),
            (["FAKE_DISABLE": "unreachable"], "Server unreachable: remote renewal is unchanged"),
            (["FAKE_DISABLE": "too-old"], "This server is too old for remote renewal"),
            (["FAKE_DISABLE": "not-accepted"], "The stored session was not accepted: sign in again"),
            (["FAKE_AGENT_RUN": "1"], "Not available inside an agent-safe run"),
        ]
        for (variables, words) in cases {
            fake.set(variables)
            await remote.disable(a)
            #expect(remote.notices[a] == words, "\(variables)")
        }
        #expect(fake.sessionCalls.allSatisfy { $0 == "cli session remote-renewal disable --server \(a)" })
    }

    @Test func chainEndPendingAndCleanUp() async {
        fake.setStatus(FakeCLI.status(FakeCLI.server(a, expiresIn: 1, expiring: true, remote: Remote.chainEnd)))
        let (store, remote) = await setUp()
        await store.refresh()
        var row = remote.row(for: store.servers[0])
        #expect(row.line == "Finishing sign-out when the server is reachable")
        #expect(row.cleanUp && !row.isError && row.ask == nil)
        fake.set(["FAKE_CLEANUP": "unreachable"])
        await remote.cleanUp(a)
        #expect(fake.sessionCalls == ["cli session cleanup --json"])
        row = remote.row(for: store.servers[0])
        #expect(row.notice == "Not finished yet: the server is still unreachable" && row.cleanUp)
        fake.set(["FAKE_CLEANUP": "ok"])
        fake.setStatus(FakeCLI.status(FakeCLI.server(a, expiresIn: 1, expiring: true)))
        await remote.cleanUp(a)
        row = remote.row(for: store.servers[0])
        #expect(row.notice == nil && row.line == nil && !row.cleanUp)
    }

    @Test func olderCLIHidesEverything() async {
        fake.set(["FAKE_NO_REMOTE": "1"])
        fake.setStatus(FakeCLI.status(FakeCLI.server(a, expiresIn: 1, expiring: true, remote: Remote.pending)))
        let (store, remote) = await setUp()
        await store.refresh()
        #expect(remote.capability == .none)
        #expect(remote.row(for: store.servers[0]) == .hidden)
        remote.askOnPhone(a)
        await remote.enable(a)
        await remote.cancel(a)
        await remote.cleanUp(a)
        await remote.waitUntilIdle()
        #expect(fake.sessionCalls.isEmpty)
        #expect(fake.calls.contains("cli help session"))
        // Asked once per CLI version.
        await remote.checkCapability(version: Version(0, 58, 0))
        #expect(fake.calls.filter { $0 == "cli help session" }.count == 1)
        // No version (the CLI did not answer): hidden too.
        await remote.checkCapability(version: nil)
        #expect(remote.capability == .none)
    }

    @Test func quittingStopsTheRunQuietly() async {
        fake.set(["FAKE_RENEW": "hang"])
        fake.setStatus(FakeCLI.status(FakeCLI.server(a, expiresIn: 1, expiring: true, remote: Remote.enrolled)))
        let (store, remote) = await setUp()
        await store.refresh()
        #expect(remote.waiting == [a])
        remote.stopAll()
        await remote.waitUntilIdle()
        #expect(remote.waiting.isEmpty && remote.reports.isEmpty)
    }
}
