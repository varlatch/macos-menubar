import Combine
import Foundation

/// Opens links in the browser profile chosen in the CLI, and changes that
/// choice (Varlatch ADR-0073). With a CLI that has no `browser` command (an
/// older release, or none installed yet), the choice is hidden and links
/// open with the system's opener, as before.
///
/// A link goes to `varlatch browser open --url-stdin` on its standard input,
/// never as an argument: a sign-in link holds its callback's nonce. The app
/// keeps it in memory only, and never logs it.
@MainActor
public final class BrowserController: ObservableObject {
    /// Which choice a link opens in.
    public enum OpenTarget: Equatable, Sendable {
        /// The server's choice: its dashboard, sign-in links, retries.
        case server(String)
        /// The default choice: release notes.
        case `default`
        /// The system's default browser, once ("Open in Default Browser").
        case system

        var selector: [String] {
            switch self {
            case .server(let s): return ["--server", s]
            case .default: return ["--default"]
            case .system: return ["--system"]
            }
        }
    }

    /// What became of a link.
    public enum OpenOutcome: Equatable, Sendable {
        /// Opened by the CLI in the chosen browser or the system's.
        case opened
        /// Opened by the CLI in the system's browser, because the chosen
        /// one could not be used.
        case fallback(reason: String?)
        /// Nothing opened it.
        case failed
        /// Opened with the system's opener, without the CLI: a CLI without
        /// `browser`, or one that gave no answer.
        case systemOpener
        /// Not an http: or https: link.
        case refused
    }

    /// The CLI has `browser open --url-stdin`.
    @Published public private(set) var capable = false
    @Published public private(set) var state = BrowserState()
    @Published public private(set) var hidden: HiddenProfiles
    /// A `browser set` or `unset` under way.
    @Published public private(set) var storing = false

    /// A message to show, such as a fallback or a refused change. Never
    /// holds a link.
    public var onNotice: ((String, _ isError: Bool) -> Void)?
    /// The system's opener, for a CLI without `browser`.
    public var systemOpener: (URL) -> Void

    public let timeout: TimeInterval = 20
    private let cli: @MainActor () -> CLIInvocation?
    private let hiddenURL: URL?
    private let openError: @Sendable (String) -> Int32
    /// Whether `browser` is there, per CLI path and version: asked once each.
    private var capabilities: [String: Bool] = [:]
    /// A question already asked and not answered yet, per key.
    private var asking: [String: Task<Bool?, Never>] = [:]
    private var capabilityKey: String?
    private var listedServers: [String] = []
    private var reading = false
    private var readQueued = false

    /// - Parameter stateDirectory: where the hidden profiles are kept; nil
    ///   keeps them in memory only.
    /// - Parameter openError: `BrowserAccess.openError`, or a test's.
    public init(stateDirectory: URL? = nil, cli: @escaping @MainActor () -> CLIInvocation?,
                openError: @escaping @Sendable (String) -> Int32 = { BrowserAccess.openError($0) },
                systemOpener: @escaping (URL) -> Void) {
        self.cli = cli
        self.openError = openError
        self.systemOpener = systemOpener
        hiddenURL = stateDirectory?.appendingPathComponent("hidden-profiles.json")
        hidden = hiddenURL.map(HiddenProfiles.load(from:)) ?? HiddenProfiles()
    }

    // MARK: Whether the CLI has `browser`

    /// Asks the CLI whether it has `browser open --url-stdin`, once per CLI
    /// path and version. Its help says so, even where the command itself is
    /// refused. Without a version (no CLI, or one that did not answer), the
    /// choice is hidden.
    public func checkCapability(version: Version?) async {
        guard let version, let cli = cli() else {
            capabilityKey = nil
            setCapable(false)
            return
        }
        let key = cli.path + "\n" + version.description
        capabilityKey = key
        if let known = capabilities[key] {
            setCapable(known)
            return
        }
        let task: Task<Bool?, Never>
        if let running = asking[key] {
            task = running
        } else {
            let timeout = self.timeout
            task = Task {
                let result = await CLIProcess.run(cli.path, ["help", "browser"], environment: cli.environment, timeout: timeout)
                // A timeout or a failed start is not an answer: asked again next time.
                guard result.launchError == nil, !result.timedOut else { return nil }
                return Self.helpHasBrowserOpen(result.stdout + "\n" + result.stderr)
            }
            asking[key] = task
        }
        let answer = await task.value
        asking[key] = nil
        if let answer { capabilities[key] = answer }
        guard capabilityKey == key else { return }
        setCapable(answer ?? false)
    }

    nonisolated static func helpHasBrowserOpen(_ help: String) -> Bool {
        help.split(whereSeparator: \.isNewline).contains { $0.contains("varlatch browser open") && $0.contains("--url-stdin") }
    }

    private func setCapable(_ value: Bool) {
        if capable != value { capable = value }
        if !value, state != BrowserState() { state = BrowserState() }
    }

    // MARK: Reading the choices

    /// Reads the installations, the default choice and each listed server's
    /// choice again. Never two at once: one asked for while another runs
    /// happens right after it.
    public func refresh(servers: [String]) async {
        listedServers = servers
        guard capable else { return }
        if reading {
            readQueued = true
            return
        }
        reading = true
        repeat {
            readQueued = false
            await read()
        } while readQueued
        reading = false
    }

    private func read() async {
        guard capable, let cli = cli() else { return }
        let servers = listedServers
        let env = cli.environment
        let path = cli.path
        let timeout = self.timeout
        async let listed = CLIProcess.run(path, ["browser", "list", "--json"], environment: env, timeout: timeout)
        async let shownDefault = CLIProcess.run(path, ["browser", "show", "--default", "--json"], environment: env, timeout: timeout)
        let shown = await withTaskGroup(of: (String, BrowserChoice?).self) { group -> [String: BrowserChoice] in
            for server in servers {
                group.addTask {
                    let r = await CLIProcess.run(path, ["browser", "show", "--server", server, "--json"], environment: env,
                                                 timeout: timeout)
                    return (server, r.succeeded ? BrowserChoice.parse(r.stdout) : nil)
                }
            }
            var out: [String: BrowserChoice] = [:]
            for await (server, choice) in group { if let choice { out[server] = choice } }
            return out
        }
        let list = await listed
        let def = await shownDefault
        var installations: [BrowserInstallation] = []
        var blocked: [String] = []
        // Only a list that succeeded may drop hidden pairs.
        if list.succeeded, let parsed = BrowserList.parse(list.stdout) {
            installations = parsed
            var next = hidden
            next.prune(after: parsed)
            setHidden(next)
            let home = env["HOME"] ?? NSHomeDirectory()
            let openError = self.openError
            blocked = await Task.detached {
                BrowserAccess.blocked(home: home, listed: parsed.map(\.install), openError: openError)
            }.value
        }
        let next = BrowserState(installations: installations,
                                defaultShown: def.succeeded ? BrowserChoice.parse(def.stdout) : nil,
                                servers: shown, blocked: blocked)
        if capable, next != state { state = next }
    }

    // MARK: Changing the choice

    /// Stores a pick from the picker with `browser set` or `unset`.
    public func choose(_ pick: BrowserPick, for target: BrowserTarget) async {
        guard let args = BrowserStoring.arguments(for: pick, target: target, own: state.own(target)) else { return }
        await store(args)
    }

    /// The app-window switch.
    public func setApp(_ on: Bool, for target: BrowserTarget) async {
        guard let args = BrowserStoring.appArguments(on, target: target, own: state.own(target)) else { return }
        await store(args)
    }

    private func store(_ args: [String]) async {
        guard capable, let cli = cli() else {
            onNotice?("Choosing a browser needs a newer Varlatch CLI.", true)
            return
        }
        storing = true
        let result = await CLIProcess.run(cli.path, args, environment: cli.environment, timeout: timeout)
        storing = false
        if !result.succeeded {
            let detail = result.lastErrorLines()
            onNotice?("Could not change the browser: " + (detail.isEmpty ? "the CLI refused." : detail), true)
        }
        await refresh(servers: listedServers)
    }

    // MARK: Hidden profiles

    public func hide(_ pair: ProfilePair) {
        var next = hidden
        next.hide(pair)
        setHidden(next)
    }

    public func unhide(_ pair: ProfilePair) {
        var next = hidden
        next.unhide(pair)
        setHidden(next)
    }

    private func setHidden(_ next: HiddenProfiles) {
        guard next != hidden else { return }
        hidden = next
        if let hiddenURL { next.save(to: hiddenURL) }
    }

    // MARK: Opening links

    private func chosenInstall(_ target: OpenTarget) -> String? {
        switch target {
        case .server(let s): return state.resolved(.server(s)).install
        case .default: return state.resolved(.default).install
        case .system: return nil
        }
    }

    /// Opens an http: or https: link in the target's choice. The link goes
    /// to the CLI on its standard input. A CLI without `browser`, or one
    /// that gives no answer, gets the system's opener, as before.
    @discardableResult
    public func open(_ link: String, in target: OpenTarget) async -> OpenOutcome {
        guard let url = URL(string: link), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else {
            return .refused
        }
        guard capable, let cli = cli() else {
            systemOpener(url)
            return .systemOpener
        }
        let result = await CLIProcess.run(cli.path, ["browser", "open"] + target.selector + ["--url-stdin", "--json"],
                                          environment: cli.environment, input: Data((link + "\n").utf8), timeout: timeout)
        switch BrowserOpenResult.parse(result.stdout) {
        case let r? where r.opened == .chosen || r.opened == .system:
            return .opened
        case let r? where r.opened == .fallback:
            if r.reason == "install-missing", let install = chosenInstall(target), state.blocked.contains(install) {
                onNotice?("Opened in the default browser instead. " + BrowserAccess.text(blocked: [install]), false)
                return .fallback(reason: r.reason)
            }
            let fix = target == .default ? "the header's picture" : "the server's picture"
            onNotice?("Opened in the default browser instead: \(BrowserOpenResult.describe(reason: r.reason)). "
                      + "Choose again from \(fix) in the Varlatch panel.", false)
            return .fallback(reason: r.reason)
        case let r? where r.opened == .none:
            onNotice?("The link could not be opened: the default browser did not start.", true)
            return .failed
        default:
            // No answer (a link the CLI does not open, say): as before.
            systemOpener(url)
            return .systemOpener
        }
    }
}
