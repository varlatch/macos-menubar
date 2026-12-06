import Foundation

/// `Tests/fake-varlatch` in a throwaway directory: the status it reports,
/// how its sign-ins end, and what it was asked.
struct FakeCLI {
    static let path = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Tests/fake-varlatch").path

    let dir: URL

    init() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("vl-fake-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    var environment: [String: String] {
        ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": dir.path, "FAKE_VARLATCH_DIR": dir.path]
    }

    func setStatus(_ json: String) {
        try! json.write(to: dir.appendingPathComponent("status.json"), atomically: true, encoding: .utf8)
    }

    /// What `whoami` writes into `status.json` when it settles a pending
    /// renewal (simulating the CLI's `beforeContact -> Resume`).
    func setWhoamiStatus(_ json: String) {
        try! json.write(to: dir.appendingPathComponent("whoami-status.json"), atomically: true, encoding: .utf8)
    }

    /// What `session renew --remote --wait` writes into `status.json` right
    /// after starting (simulating the CLI recording the pending request).
    func setRenewPendingStatus(_ json: String) {
        try! json.write(to: dir.appendingPathComponent("renew-pending-status.json"), atomically: true, encoding: .utf8)
    }

    func setProbe(_ json: String) {
        try! json.write(to: dir.appendingPathComponent("probe.json"), atomically: true, encoding: .utf8)
    }

    /// Variables the fake reads on every call, such as FAKE_LOGIN_RC.
    func set(_ variables: [String: String]) {
        let text = variables.map { "export \($0.key)=\"\($0.value)\"" }.joined(separator: "\n") + "\n"
        try! text.write(to: dir.appendingPathComponent("fake.env"), atomically: true, encoding: .utf8)
    }

    /// What `browser list --json` prints.
    func setBrowserList(_ json: String) {
        try! json.write(to: dir.appendingPathComponent("browser-list.json"), atomically: true, encoding: .utf8)
    }

    /// What `browser open --json` prints.
    func setOpenResult(_ json: String) {
        try! json.write(to: dir.appendingPathComponent("open.json"), atomically: true, encoding: .utf8)
    }

    /// What the last `browser open --url-stdin` read on its standard input.
    var openedStdin: String? {
        try? String(contentsOf: dir.appendingPathComponent("opened-stdin"), encoding: .utf8)
    }

    /// The browser sign-in link the fake printed last.
    var enrollLink: String? {
        try? String(contentsOf: dir.appendingPathComponent("enroll-link"), encoding: .utf8)
    }

    /// The `session` commands run, without `help session`.
    var sessionCalls: [String] {
        calls.filter { $0.hasPrefix("cli session ") }
    }

    /// The `whoami` commands run.
    var whoamiCalls: [String] {
        calls.filter { $0.hasPrefix("cli whoami ") }
    }

    var calls: [String] {
        let text = (try? String(contentsOf: dir.appendingPathComponent("calls.log"), encoding: .utf8)) ?? ""
        return text.split(separator: "\n").map(String.init)
    }

    static func status(_ servers: String...) -> String {
        #"{"version":1,"servers":["# + servers.joined(separator: ",") + #"],"repo":null}"#
    }

    /// A server entry; `remote` is its `remoteRenewal` object, left out
    /// when nil, as the CLI leaves it out.
    static func server(_ url: String, expiresIn hours: Double = 10, lifetime: Double = 12,
                       expiring: Bool? = false, expired: Bool = false, credentialId: String = "crd_x",
                       remote: String? = nil) -> String {
        let now = Date()
        let expires = now.addingTimeInterval(hours * 3600)
        let issued = expires.addingTimeInterval(-lifetime * 3600)
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let expiringField = expiring.map { #","expiring":\#($0)"# } ?? ""
        let remoteField = remote.map { #","remoteRenewal":\#($0)"# } ?? ""
        return #"{"server":"\#(url)","name":null,"issuedAt":"\#(f.string(from: issued))","expiresAt":"\#(f.string(from: expires))","credentialId":"\#(credentialId)","expired":\#(expired)\#(expiringField)\#(remoteField)}"#
    }
}
