import Foundation

/// A server's `remoteRenewal` in `status --json` (Varlatch ADR-0074), read
/// offline by the CLI. The CLI leaves it out when there is nothing to
/// report, which reads as `none`: not enrolled, nothing pending, no
/// outcome recorded, no chain being ended.
public struct RemoteRenewalStatus: Equatable, Sendable, Decodable {
    /// A request waiting for an answer on another device.
    public struct Pending: Equatable, Sendable, Decodable {
        public var requestedAt: Date?
        public var expiresAt: Date?
        /// The request's page on the dashboard. It holds no secret.
        public var url: String?

        public init(requestedAt: Date? = nil, expiresAt: Date? = nil, url: String? = nil) {
            self.requestedAt = requestedAt
            self.expiresAt = expiresAt
            self.url = url
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            requestedAt = ServerStatus.date(try? c.decodeIfPresent(String.self, forKey: .requestedAt))
            expiresAt = ServerStatus.date(try? c.decodeIfPresent(String.self, forKey: .expiresAt))
            url = try? c.decodeIfPresent(String.self, forKey: .url)
        }

        /// Stable identity for this waiting request: the request id from its
        /// `/me/renewals/<id>` page URL when present, else the URL or timestamps.
        public var requestKey: String {
            if let url = RemoteRenewalWords.nonEmpty(url) {
                if let id = RemoteRenewalStatus.Pending.requestId(from: url) { return id }
                return url
            }
            return "\(requestedAt?.timeIntervalSince1970 ?? 0)|\(expiresAt?.timeIntervalSince1970 ?? 0)"
        }

        static func requestId(from url: String) -> String? {
            guard let range = url.range(of: "/me/renewals/"), range.upperBound < url.endIndex else { return nil }
            let tail = String(url[range.upperBound...])
            return tail.isEmpty ? nil : tail
        }

        enum CodingKeys: String, CodingKey { case requestedAt, expiresAt, url }
    }

    public var enrolled: Bool
    /// Remote renewal was turned off for this session; signing in again is
    /// required before it can be turned on again.
    public var disabled: Bool
    public var pending: Pending?
    /// How the last request for the stored credential ended, such as
    /// `denied`; nil when none was made for it.
    public var lastOutcome: String?
    /// When the server takes a new request again.
    public var retryAfter: Date?
    /// A sign-out or sign-in still has to end an earlier chain on the
    /// server.
    public var chainEndPending: Bool
    /// What the server said when it last refused this session: whether it
    /// may still ask. Nil until then.
    public var canAsk: Bool?

    public static let none = RemoteRenewalStatus()

    public init(enrolled: Bool = false, disabled: Bool = false, pending: Pending? = nil, lastOutcome: String? = nil,
                retryAfter: Date? = nil, chainEndPending: Bool = false, canAsk: Bool? = nil) {
        self.enrolled = enrolled
        self.disabled = disabled
        self.pending = pending
        self.lastOutcome = lastOutcome
        self.retryAfter = retryAfter
        self.chainEndPending = chainEndPending
        self.canAsk = canAsk
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enrolled = (try? c.decodeIfPresent(Bool.self, forKey: .enrolled)) ?? false
        disabled = (try? c.decodeIfPresent(Bool.self, forKey: .disabled)) ?? false
        pending = try? c.decodeIfPresent(Pending.self, forKey: .pending)
        lastOutcome = RemoteRenewalWords.nonEmpty(try? c.decodeIfPresent(String.self, forKey: .lastOutcome))
        retryAfter = ServerStatus.date(try? c.decodeIfPresent(String.self, forKey: .retryAfter))
        chainEndPending = (try? c.decodeIfPresent(Bool.self, forKey: .chainEndPending)) ?? false
        canAsk = (try? c.decodeIfPresent(Bool.self, forKey: .canAsk)) ?? nil
    }

    enum CodingKeys: String, CodingKey { case enrolled, disabled, pending, lastOutcome, retryAfter, chainEndPending, canAsk }
}

public extension ServerStatus {
    /// How long after its expiry a session can still be renewed from
    /// another device (ADR-0074: the grace window).
    static let remoteRenewalGrace: TimeInterval = 24 * 3600

    /// Expiring, or expired less than 24 hours ago: when the app asks for a
    /// remote renewal on its own.
    func inRemoteRenewalWindow(now: Date = Date()) -> Bool {
        switch health(now: now) {
        case .ok: return false
        case .expiring: return true
        case .expired:
            guard let expiresAt else { return false }
            return now.timeIntervalSince(expiresAt) < Self.remoteRenewalGrace
        }
    }
}

/// The exit statuses of the CLI's `session` commands.
public enum RemoteRenewalExit {
    public static let ok: Int32 = 0
    public static let failure: Int32 = 1
    public static let unreachable: Int32 = 69
    public static let stillPending: Int32 = 75
    /// `session renew`: denied. `remote-renewal disable`: the stored
    /// session was not accepted.
    public static let denied: Int32 = 77
    /// Refused inside an agent-safe run.
    public static let config: Int32 = 78
    public static let refused: Int32 = 79
    public static let expired: Int32 = 80
    public static let cancelled: Int32 = 81
}

/// How a `session renew --remote [--wait | --cancel] --json` run ended.
public struct RemoteRenewalReport: Equatable, Sendable {
    /// The JSON document's `outcome`; nil without a document.
    public var outcome: String?
    public var rule: String?
    public var retryAfter: Date?
    /// The request's id, when the CLI named one.
    public var requestId: String?
    /// The request's page, when the CLI named one.
    public var url: String?
    public var exitCode: Int32
    /// The CLI's own short summary, for an ending the app has no words for.
    public var detail: String?
    /// The stored credential the request was for: the report goes with it.
    public var credentialId: String?

    public init(outcome: String? = nil, rule: String? = nil, retryAfter: Date? = nil, requestId: String? = nil,
                url: String? = nil, exitCode: Int32, detail: String? = nil, credentialId: String? = nil) {
        self.outcome = outcome
        self.rule = rule
        self.retryAfter = retryAfter
        self.requestId = requestId
        self.url = url
        self.exitCode = exitCode
        self.detail = detail
        self.credentialId = credentialId
    }

    private struct Document: Decodable {
        var outcome: String?
        var rule: String?
        var retryAfter: String?
        var requestId: String?
        var url: String?
        var message: String?
    }

    /// The report of a finished run. Its standard output is one JSON
    /// document; the app keeps only the fields it shows.
    public static func from(_ result: CLIResult, credentialId: String?) -> RemoteRenewalReport {
        let document = try? JSONDecoder().decode(Document.self, from: Data(result.stdout.utf8))
        return RemoteRenewalReport(outcome: RemoteRenewalWords.nonEmpty(document?.outcome),
                                   rule: RemoteRenewalWords.nonEmpty(document?.rule),
                                   retryAfter: ServerStatus.date(document?.retryAfter),
                                   requestId: RemoteRenewalWords.nonEmpty(document?.requestId),
                                   url: RemoteRenewalWords.nonEmpty(document?.url),
                                   exitCode: result.exitCode,
                                   detail: RemoteRenewalWords.summary(result) ?? RemoteRenewalWords.nonEmpty(document?.message),
                                   credentialId: credentialId)
    }

    /// Request identity matching `RemoteRenewalStatus.Pending.requestKey`.
    public var requestKey: String? {
        if let id = RemoteRenewalWords.nonEmpty(requestId) { return id }
        if let url = RemoteRenewalWords.nonEmpty(url) {
            return RemoteRenewalStatus.Pending.requestId(from: url) ?? url
        }
        return nil
    }

    /// The outcome in plain words.
    public var text: String {
        RemoteRenewalWords.outcome(outcome, rule: rule, exitCode: exitCode, detail: detail)
    }

    /// Renewed: nothing to show once the new session is read.
    public var approved: Bool {
        let normalized = RemoteRenewalWords.nonEmpty(outcome)
        return normalized == "approved" || (normalized == nil && exitCode == 0)
    }

    /// `--cancel` with no request waiting: nothing to do, never an error.
    public var isNone: Bool { RemoteRenewalWords.nonEmpty(outcome) == "none" }

    /// The run ended without settling the request (server unreachable or
    /// `--wait` timed out while still pending).
    public var isTransient: Bool {
        let normalized = RemoteRenewalWords.nonEmpty(outcome)
        if normalized == "pending" || normalized == "unreachable" { return true }
        return normalized == nil && (exitCode == RemoteRenewalExit.stillPending || exitCode == RemoteRenewalExit.unreachable)
    }
}

/// How a `session remote-renewal enable --json` run ended.
public struct EnrollmentReport: Equatable, Sendable {
    /// `pending`, `confirmed`, `cancelled`, `expired`, `refused`, a refusal
    /// reason such as `token-entry`, or `already-enrolled`.
    public var status: String?
    /// The page to confirm on, while pending.
    public var url: String?
    public var expiresAt: Date?
    public var rule: String?
    public var message: String?
    public var exitCode: Int32
    public var detail: String?

    public init(status: String? = nil, url: String? = nil, expiresAt: Date? = nil, rule: String? = nil,
                message: String? = nil, exitCode: Int32, detail: String? = nil) {
        self.status = status
        self.url = url
        self.expiresAt = expiresAt
        self.rule = rule
        self.message = message
        self.exitCode = exitCode
        self.detail = detail
    }

    private struct Document: Decodable {
        var status: String?
        var url: String?
        var expiresAt: String?
        var rule: String?
        var message: String?
    }

    public static func from(_ result: CLIResult) -> EnrollmentReport {
        let document = try? JSONDecoder().decode(Document.self, from: Data(result.stdout.utf8))
        return EnrollmentReport(status: RemoteRenewalWords.nonEmpty(document?.status), url: document?.url,
                                expiresAt: ServerStatus.date(document?.expiresAt),
                                rule: RemoteRenewalWords.nonEmpty(document?.rule),
                                message: RemoteRenewalWords.nonEmpty(document?.message), exitCode: result.exitCode,
                                detail: RemoteRenewalWords.summary(result) ?? RemoteRenewalWords.nonEmpty(document?.message))
    }

    /// Waiting for the person to confirm on the page.
    public var isPending: Bool { status == "pending" && url != nil && exitCode == 0 }

    /// Remote renewal is on.
    public var isOn: Bool {
        exitCode == 0 && (status == "confirmed" || status == "already-enrolled")
    }

    /// Why remote renewal is not on, in plain words; nil when it is on or
    /// waiting for the confirmation.
    public var text: String? {
        if isOn || isPending { return nil }
        return RemoteRenewalWords.enrollment(self)
    }
}

/// What the app says about remote renewal. The same words in every
/// Varlatch desktop app.
public enum RemoteRenewalWords {
    public static let waiting = "Waiting for approval on another device"
    public static let confirming = "Confirm remote renewal on your phone"
    public static let chainEndPending = "Finishing sign-out when the server is reachable"
    public static let disabled = "Turned off for this session. Sign in again to turn it on."
    static let agentSafeRun = "Not available inside an agent-safe run"
    static let tooOld = "This server is too old for remote renewal"

    /// A request's outcome, from the CLI's JSON and exit status.
    public static func outcome(_ outcome: String?, rule: String?, exitCode: Int32, detail: String?) -> String {
        let effective = nonEmpty(outcome)
        let effectiveRule = nonEmpty(rule)
        if effectiveRule == "disabled", effective != "approved" { return disabled }
        switch effective {
        case "approved": return "Renewed from another device"
        case "pending": return "Still waiting for approval"
        case "denied": return "Denied on another device"
        case "expired": return "Expired before anyone approved it"
        case "cancelled": return "Request cancelled"
        case "capped": return "Renewal limit reached: sign in again"
        case "refused": return "Refused by the server" + (refusalRule(effectiveRule).map { ": " + $0 } ?? "")
        case "chain-ended", "sign-in-again", "lapsed", "replaced": return "Chain ended: sign in again"
        case "not-enrolled": return "Remote renewal is off for this session"
        case "enrollment-unconfirmed": return "Remote renewal is not confirmed yet"
        case "chain-end-pending": return chainEndPending
        case "not-signed-in": return "Not signed in: sign in again"
        case "unreachable": return "Server unreachable: the request is kept"
        case "bad-proof": return "The server did not accept this Mac's proof: check the clock"
        case "none": return "No request was waiting"
        default: break
        }
        if exitCode == RemoteRenewalExit.stillPending, detail?.lowercased().contains("another varlatch") == true {
            return "Another varlatch command is handling the request"
        }
        switch exitCode {
        case RemoteRenewalExit.ok: return "Renewed from another device"
        case RemoteRenewalExit.unreachable: return "Server unreachable: the request is kept"
        case RemoteRenewalExit.stillPending: return "Still waiting for approval"
        case RemoteRenewalExit.denied: return "Denied on another device"
        case RemoteRenewalExit.refused: return "Refused by the server"
        case RemoteRenewalExit.expired: return "Expired before anyone approved it"
        case RemoteRenewalExit.cancelled: return "Request cancelled"
        default: return failure(exitCode: exitCode, detail: detail)
        }
    }

    /// A refused request's rule, when it says something a person can act on.
    static func refusalRule(_ rule: String?) -> String? {
        switch rule {
        case "cooldown": return "asked again too soon after a denial"
        case "pending-quota": return "too many requests waiting"
        case "daily-quota": return "too many requests today"
        case "chain-cap": return "renewal limit reached, sign in again"
        case "blocked": return "blocked by an admin"
        case "not-enrolled": return "remote renewal is off for this session"
        case "pending": return "a request is already waiting"
        case "already-renewed": return "this session was already renewed"
        case "sign-in-again", "superseded", "not-activated", "not-renewable": return "sign in again"
        case "identity-disabled": return "this account is disabled"
        default: return nil
        }
    }

    /// Why `remote-renewal enable` did not turn it on.
    static func enrollment(_ report: EnrollmentReport) -> String {
        if nonEmpty(report.rule) == "disabled" { return disabled }
        switch nonEmpty(report.status) {
        case "disabled": return disabled
        case "not-signed-in": return "Not signed in to this server"
        case "token-entry": return "This session came from a token: sign in at this Mac to use remote renewal"
        case "oidc-entry": return "This session came from an OIDC sign-in: sign in at this Mac to use remote renewal"
        case "no-sign-in-method":
            return "This session has no sign-in method recorded (a token, or an older CLI): sign in again at this Mac first"
        case "no-credential-id": return "This session has no credential id: sign in again first"
        case "chain-end-pending": return "An earlier sign-out is still finishing: clean up first"
        case "staged-for-another-session": return "An earlier session's enrollment is still open: log out and sign in again"
        case "cancelled": return "Remote renewal was not confirmed: cancelled"
        case "expired": return "Remote renewal was not confirmed in time"
        case "none": return "The enrollment is no longer open: try again"
        case "unreachable": return "Server unreachable: try again"
        case "bad-proof": return "The server did not accept this Mac's proof: check the clock"
        case "refused":
            switch nonEmpty(report.rule) {
            case "blocked": return "Remote renewal is blocked by an admin on this server"
            case "not-renewable": return "This session cannot use remote renewal"
            case "sign-in-again": return "This session is no longer valid: sign in again"
            case "identity-disabled": return "This account is disabled"
            case nil where mentionsTooOld(report.message ?? ""): return tooOld
            default: return "The server refused remote renewal"
            }
        default:
            break
        }
        switch report.exitCode {
        case RemoteRenewalExit.unreachable: return "Server unreachable: try again"
        case RemoteRenewalExit.expired: return "Remote renewal was not confirmed in time"
        case RemoteRenewalExit.cancelled: return "Remote renewal was not confirmed: cancelled"
        case RemoteRenewalExit.refused: return "The server refused remote renewal"
        default: return failure(exitCode: report.exitCode, detail: report.detail)
        }
    }

    /// Why `remote-renewal disable` did not turn it off; nil when it did.
    public static func disable(_ result: CLIResult) -> String? {
        if result.succeeded { return nil }
        let detail = summary(result)
        switch result.exitCode {
        case RemoteRenewalExit.unreachable: return "Server unreachable: remote renewal is unchanged"
        case RemoteRenewalExit.denied: return "The stored session was not accepted: sign in again"
        default:
            if mentionsTooOld(detail ?? "") { return tooOld }
            return failure(exitCode: result.exitCode, detail: detail)
        }
    }

    /// Why `session cleanup` did not finish; nil when it did.
    public static func cleanup(_ result: CLIResult) -> String? {
        if result.succeeded { return nil }
        if result.exitCode == RemoteRenewalExit.unreachable { return "Not finished yet: the server is still unreachable" }
        return failure(exitCode: result.exitCode, detail: summary(result))
    }

    /// "Ask again after 14:05", with the day when it is not today.
    public static func retryText(_ date: Date, now: Date = Date(), calendar: Calendar = .current,
                                 locale: Locale = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.timeStyle = .short
        formatter.dateStyle = calendar.isDate(date, inSameDayAs: now) ? .none : .short
        return "Ask again after " + formatter.string(from: date)
    }

    /// The CLI's last stderr line, never a whole dump; nil when it said
    /// nothing. Inside an agent-safe run, the plain words for it.
    static func summary(_ result: CLIResult) -> String? {
        if result.exitCode == RemoteRenewalExit.config, result.stderr.contains("agent-safe run") { return agentSafeRun }
        if let launchError = result.launchError { return launchError }
        if result.timedOut { return "the CLI did not finish in time" }
        // Standard error only: standard output is the JSON document.
        let line = result.stderr.split(whereSeparator: \.isNewline)
            .map(String.init)
            .last { !$0.hasPrefix(" ") && !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        return line
    }

    static func failure(exitCode: Int32, detail: String?) -> String {
        if detail == agentSafeRun { return agentSafeRun }
        if let detail = nonEmpty(detail) { return "Failed: " + detail }
        return "Failed: the CLI exited with status \(exitCode)"
    }

    static func nonEmpty(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    static func mentionsTooOld(_ text: String) -> Bool {
        let lower = text.lowercased()
        return lower.contains("too old") || lower.contains("older than this cli")
    }
}
