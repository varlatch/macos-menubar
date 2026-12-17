import AppKit
import Combine
import VarlatchKit

/// Ties the session store to the rest of the app: settings, notifications,
/// launch at login, and the menu bar item.
@MainActor
final class AppController: ObservableObject {
    static let shared = AppController()

    /// Whether the menu bar item shows: always, except with no credentials
    /// stored and "show when logged out" off. Taking the item out of the
    /// menu bar by hand lasts until the next change of state.
    ///
    /// Not `@Published`: `MenuBarExtra` writes back the value it already
    /// has, and announcing every write would loop.
    var menuBarItemShown: Bool {
        get { shown }
        set {
            guard newValue != shown else { return }
            objectWillChange.send()
            shown = newValue
        }
    }
    private var shown = true

    let store: SessionStore
    let signIn: SignInController
    /// Which browser profile opens links (ADR-0073).
    let browser: BrowserController
    /// Renewing a session from another device (ADR-0074).
    let remote: RemoteRenewalController
    let releases = ReleaseChecker(cacheURL: AppSupport.directory.appendingPathComponent("update.json"))
    /// This app's own releases, for a downloaded copy.
    let appReleases = ReleaseChecker(cacheURL: AppSupport.directory.appendingPathComponent("app-update.json"),
                                     fetch: { await ReleaseChecker.latestTag(repository: ReleaseChecker.appRepository) })
    let notifier = Notifier()
    let loginItem = LoginItemController()
    /// Servers with a logout running.
    @Published private(set) var loggingOut: Set<String> = []
    /// A newer copy of the app, installed while this one runs.
    @Published private(set) var installedUpdate: BundleSnapshot?
    /// This app as it was on disk when it started; nil for a bare build
    /// without a bundle.
    let runningApp = BundleSnapshot.read(bundleAt: Bundle.main.bundlePath)
    private var notifiedUpdate: BundleSnapshot?
    private var subscriptions: Set<AnyCancellable> = []
    private var releaseTimer: Timer?
    private var installTimer: Timer?

    private init() {
        UserDefaults.standard.register(defaults: Preferences.registrationDefaults)
        let store = SessionStore(preferences: Preferences(UserDefaults.standard), stateDirectory: AppSupport.directory)
        self.store = store
        signIn = SignInController { store.resolveCLI() }
        browser = BrowserController(stateDirectory: AppSupport.directory, cli: { store.resolveCLI() },
                                    systemOpener: { NSWorkspace.shared.open($0) })
        remote = RemoteRenewalController { store.resolveCLI() }
    }

    func launch() {
        let firstLaunch = !UserDefaults.standard.bool(forKey: "hasLaunched")
        UserDefaults.standard.set(true, forKey: "hasLaunched")

        notifier.install()
        store.onExpiryEvents = { [weak self] events in
            guard let self, self.store.preferences.notifyExpiry else { return }
            self.notifier.post(events, device: self.deviceSignIn)
        }
        // A server that is fine again, or gone, takes its expiry
        // notification with it.
        store.$allServers
            .sink { [weak self] servers in self?.notifier.withdrawResolved(servers) }
            .store(in: &subscriptions)
        signIn.onOutcome = { [weak self] outcome in
            guard let self else { return }
            if case .signedIn(let server, _) = outcome { self.store.remember([server]) }
            self.notifier.post(outcome, device: self.deviceSignIn)
        }
        remote.refreshStatus = { [weak self] in await self?.store.refresh() }
        remote.isExternalActionActive = { [weak self] server in
            guard let self else { return false }
            return self.signIn.state.server == server || self.loggingOut.contains(server)
        }
        store.onStatusRead = { [weak self] servers, startedAt in
            self?.remote.statusRead(servers, readStartedAt: startedAt)
        }
        browser.onNotice = { [weak self] message, isError in
            self?.notifier.postBrowser(message, isError: isError)
        }
        // A new CLI may have `browser`, or lose it; asked once per version.
        store.$cliVersion
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refreshBrowser() }
            .store(in: &subscriptions)
        // A server signed in to, or gone, has its own choice to show.
        store.$allServers
            .map { $0.map(\.server) }
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refreshBrowser() }
            .store(in: &subscriptions)
        signIn.onFinished = { [weak self] in
            let store = self?.store
            Task { await store?.refresh() }
        }
        store.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] in
                self?.updateMenuBarItem()
                StatusItem.updateToolTip()
            }
            .store(in: &subscriptions)
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.preferencesChanged() }
            .store(in: &subscriptions)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
            .sink { [weak self] _ in
                let store = self?.store
                Task { await store?.refresh() }
                self?.checkInstalledUpdate()
            }
            .store(in: &subscriptions)

        releases.onNewRelease = { [weak self] version in
            guard let self else { return }
            self.notifier.postRelease(version, current: self.store.cliVersion, update: self.update(to: version))
        }
        appReleases.onNewRelease = { [weak self] version in
            self?.notifier.postAppRelease(version, current: self?.appVersion)
        }
        for checker in [releases, appReleases] {
            checker.objectWillChange
                .receive(on: RunLoop.main)
                .sink { [weak self] in self?.objectWillChange.send() }
                .store(in: &subscriptions)
        }
        // A newly installed CLI can make the cached release old news.
        store.$cliVersion
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in self?.checkReleases(maxAge: ReleaseRules.backgroundMaxAge) }
            .store(in: &subscriptions)

        store.start()
        DebugHooks.record("retiredFormulaCopy", loginItem.retireFormulaCopy())
        loginItem.reconcileAtLaunch(wanted: store.preferences.launchAtLogin)
        // Hourly; the rules decide whether that is a request.
        let timer = Timer(timeInterval: 3600, repeats: true) { [weak self] _ in
            let controller = self
            Task { @MainActor in
                controller?.checkReleases(maxAge: ReleaseRules.backgroundMaxAge)
                controller?.checkAppReleases(maxAge: ReleaseRules.backgroundMaxAge)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        releaseTimer = timer
        // A look at the installed copy is two file reads; once a minute.
        let installTimer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            let controller = self
            Task { @MainActor in controller?.checkInstalledUpdate() }
        }
        installTimer.tolerance = 10
        RunLoop.main.add(installTimer, forMode: .common)
        self.installTimer = installTimer
        Task {
            // After the first read of the CLI version.
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            checkReleases(maxAge: ReleaseRules.backgroundMaxAge)
            checkAppReleases(maxAge: ReleaseRules.backgroundMaxAge)
        }
        DebugHooks.install()

        if firstLaunch {
            // Asked once, up front: a notification posted at the moment
            // permission is granted is not shown.
            if store.preferences.notifyExpiry { notifier.requestPermission() }
            // Show where the app lives.
            Task {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                StatusItem.openPanel()
            }
        }
    }

    private func preferencesChanged() {
        let new = Preferences(UserDefaults.standard)
        let old = store.preferences
        guard new != old else { return }
        store.update(preferences: new)
        if new.launchAtLogin != old.launchAtLogin { loginItem.set(new.launchAtLogin) }
        if new.notifyExpiry && !old.notifyExpiry { notifier.requestPermission() }
        if new.checkUpdates && !old.checkUpdates { checkReleases(maxAge: ReleaseRules.backgroundMaxAge) }
        if new.checkAppUpdates && !old.checkAppUpdates { checkAppReleases(maxAge: ReleaseRules.backgroundMaxAge) }
        DebugHooks.writeState()
    }

    // MARK: Actions

    /// Signs in to `server` in the browser (renewing is the same). While a
    /// sign-in waits, opens its link again instead. Stops any running
    /// background `whoami` for that server first (one CLI child per server).
    func signIn(to server: String) {
        if signIn.state != .idle || !remote.hasRunningWhoami(for: server) {
            startBrowserSignIn(server)
            return
        }
        Task {
            await remote.stopRunningWhoami(for: server)
            startBrowserSignIn(server)
        }
    }

    private func startBrowserSignIn(_ server: String) {
        if let link = signIn.signIn(server: server, ttlArguments: store.preferences.ttlArguments),
           case .browser(let pending, _) = signIn.state {
            // In the browser chosen for the server that sign-in is for.
            openLink(link, in: .server(pending))
        }
    }

    /// The pending browser sign-in's link again: in its server's choice, or
    /// with `system`, in the system's default browser once.
    func openSignInLink(system: Bool = false) {
        guard case .browser(let server, let link?) = signIn.state else { return }
        openLink(link, in: system ? .system : .server(server))
    }

    /// Device sign-in (`login --start` / `--wait`) arrived in CLI 0.14.0.
    var deviceSignIn: Bool {
        store.cliVersion.map { $0 >= Version.deviceSignIn } ?? false
    }

    /// Signs in to `server` from another device: an address and a code to
    /// approve on any device, such as a phone. Takes over a browser sign-in
    /// still waiting.
    func signInFromAnotherDevice(to server: String) {
        guard deviceSignIn else { return }
        Task {
            await remote.stopRunningWhoami(for: server)
            await signIn.signInFromAnotherDevice(server: server, ttlArguments: store.preferences.ttlArguments)
        }
    }

    func cancelSignIn() {
        signIn.cancel()
    }

    func logout(_ server: String) {
        guard !loggingOut.contains(server) else { return }
        loggingOut.insert(server)
        Task {
            await remote.stopRunningWhoami(for: server)
            let result = await store.logout(server: server)
            loggingOut.remove(server)
            notifier.postLogout(server: server, message: result.message, succeeded: result.succeeded)
        }
    }

    func verify() {
        Task { await store.verify() }
    }

    /// The server's dashboard is the server's own address.
    func openDashboard(_ server: String? = nil) {
        guard let server = server ?? store.knownServer else { return }
        openLink(server, in: .server(server))
    }

    /// A dashboard, sign-in or release-notes link, through `varlatch browser
    /// open` (the link on its standard input), or the system's opener with a
    /// CLI without `browser`.
    func openLink(_ link: String, in target: BrowserController.OpenTarget) {
        let browser = self.browser
        Task { await browser.open(link, in: target) }
    }

    /// A release's notes, in the default choice.
    func openReleaseNotes(_ version: Version) {
        openLink(ReleaseChecker.releaseURL(version).absoluteString, in: .default)
    }

    /// Any other web page (not a server's, not release notes): the system's
    /// opener, as before.
    func openExternal(_ address: String) {
        guard let url = URL(string: address), url.scheme == "https" || url.scheme == "http" else { return }
        NSWorkspace.shared.open(url)
    }

    /// Whether the CLI has `browser`, then the choices again.
    func refreshBrowser() {
        let browser = self.browser
        let remote = self.remote
        let store = self.store
        Task {
            await browser.checkCapability(version: store.cliVersion)
            await browser.refresh(servers: store.servers.map(\.server))
        }
        // Whether the CLI has remote renewal: asked once per version too.
        Task { await remote.checkCapability(version: store.cliVersion) }
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// The app is quitting: a sign-in it started must not outlive it.
    func terminate() {
        signIn.cancel(quietly: true)
        remote.stopAll()
    }

    // MARK: Remote renewal (ADR-0074)

    /// A waiting request's page, or an enrollment's confirmation page, in
    /// the server's browser profile.
    func openRemoteRenewalPage(_ server: String) {
        guard let status = store.servers.first(where: { $0.server == server }),
              let link = remote.row(for: status).link else { return }
        openLink(link, in: .server(server))
    }

    func askOnPhone(_ server: String) {
        remote.askOnPhone(server)
    }

    func cancelRemoteRenewal(_ server: String) {
        let remote = self.remote
        Task { await remote.cancel(server) }
    }

    func setRemoteRenewal(_ on: Bool, for server: String) {
        let remote = self.remote
        Task { await remote.setRemoteRenewal(on, for: server) }
    }

    func cleanUpRemoteRenewal(_ server: String) {
        let remote = self.remote
        Task { await remote.cleanUp(server) }
    }

    /// The panel opened: read the CLI version and the sessions again, and
    /// with release checks on, check again when the last one is over an
    /// hour old.
    func panelOpened() {
        checkInstalledUpdate()
        Task {
            await store.refreshVersion()
            await store.refresh()
            await browser.checkCapability(version: store.cliVersion)
            await browser.refresh(servers: store.servers.map(\.server))
            await remote.checkCapability(version: store.cliVersion)
            checkReleases(maxAge: ReleaseRules.panelMaxAge)
            checkAppReleases(maxAge: ReleaseRules.panelMaxAge)
            DebugHooks.writeState()
        }
    }

    // MARK: The app's own updates

    var appVersion: Version? { (runningApp?.version).flatMap(Version.init) }

    /// Whether this copy looks for its own new releases: only a downloaded
    /// one, since `brew upgrade` takes care of the others.
    var checksAppReleases: Bool {
        loginItem.install == .download && store.preferences.checkAppUpdates
    }

    func checkAppReleases(maxAge: TimeInterval) {
        guard checksAppReleases else { return }
        Task { await appReleases.check(current: appVersion, maxAge: maxAge) }
    }

    /// A newer release of this app to download. Not while a newer copy is
    /// already installed and only waits for a restart.
    var availableAppRelease: Version? {
        checksAppReleases && installedUpdate == nil ? appReleases.available(current: appVersion) : nil
    }

    /// The release's page, with the download and its notes.
    func openAppRelease(_ version: Version) {
        openExternal(ReleaseChecker.releaseURL(version, repository: ReleaseChecker.appRepository).absoluteString)
    }

    /// Looks for a newer copy of the app put in this one's place while it
    /// runs, and notifies once per copy.
    func checkInstalledUpdate() {
        guard let runningApp else { return }
        let pending = AppUpdate.pending(running: runningApp, installed: BundleSnapshot.read(bundleAt: Bundle.main.bundlePath))
        if pending != installedUpdate { installedUpdate = pending }
        if let pending, pending != notifiedUpdate {
            notifiedUpdate = pending
            notifier.postAppUpdate(title: AppUpdate.title(running: runningApp, installed: pending))
        }
    }

    /// Quits, and opens the installed copy once this one is gone. With a
    /// sign-in under way, shows the panel instead.
    func restartToUpdate() {
        guard installedUpdate != nil else { return }
        guard signIn.isIdle else {
            StatusItem.openPanel()
            return
        }
        // A helper outlives the app: it waits (at most 10 seconds) for this
        // process to exit, then opens the installed copy.
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = [
            "-c",
            #"i=0; while kill -0 "$1" 2>/dev/null && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done; exec /usr/bin/open "$2""#,
            "varlatch-restart", String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundlePath,
        ]
        helper.standardInput = FileHandle.nullDevice
        helper.standardOutput = FileHandle.nullDevice
        helper.standardError = FileHandle.nullDevice
        do {
            try helper.run()
        } catch {
            NSLog("Varlatch: cannot restart: \(error)")
            return
        }
        NSApp.terminate(nil)
    }

    // MARK: The CLI and its updates

    /// The command that installs the CLI with Homebrew.
    static let installCommand = "brew install varlatch/tap/varlatch"

    /// How the CLI the app runs is installed.
    var cliInstall: CLIInstall? {
        store.cliPath.map { CLIInstall.kind(of: $0) }
    }

    /// Installs the CLI with Homebrew, in Terminal.
    func installCLI() {
        guard let brew = CLIInstall.brewPath() else { return }
        TerminalCommand.run(title: "Installing the Varlatch CLI with Homebrew",
                            command: "\(TerminalCommand.shellQuoted(brew)) install varlatch/tap/varlatch")
    }

    /// `brew upgrade varlatch`, in Terminal.
    func upgradeWithHomebrew() {
        guard let brew = CLIInstall.brewPath() else { return }
        TerminalCommand.run(title: "Updating the Varlatch CLI with Homebrew",
                            command: "\(TerminalCommand.shellQuoted(brew)) upgrade varlatch")
    }

    /// Checks for a newer CLI release, with "check for new CLI releases" on.
    func checkReleases(maxAge: TimeInterval) {
        guard store.preferences.checkUpdates else { return }
        Task { await releases.check(current: store.cliVersion, maxAge: maxAge) }
    }

    /// A newer CLI release, with release checks on.
    var availableRelease: Version? {
        store.preferences.checkUpdates ? releases.available(current: store.cliVersion) : nil
    }

    func update(to version: Version) -> CLIUpdateWay {
        CLIUpdate.way(kind: cliInstall, path: store.cliPath, version: store.cliVersion)
    }

    /// Updates the CLI in Terminal: Homebrew's, the native release CLI's own
    /// self-update, or a checked update script for a pre-0.50 release file.
    /// Each shows what it checked and asks before replacing anything.
    func updateCLI(to version: Version) {
        switch update(to: version) {
        case .homebrew:
            upgradeWithHomebrew()
        case .selfUpdate:
            guard let path = store.cliPath else { return }
            let command = CLIUpdate.selfUpdateCommand(path: path, version: version)
            TerminalCommand.run(title: "Updating the Varlatch CLI", command: command)
        case .installer:
            guard let path = store.cliPath else { return }
            let script = CLIUpdate.installerScript(path: path, version: version)
            TerminalCommand.run(title: "Updating the Varlatch CLI", command: script, displayCommand: "")
        case .manual:
            openReleaseNotes(version)
        }
    }

    private func updateMenuBarItem() {
        let shown = store.preferences.showWhenLoggedOut || store.overall() != .signedOut
        if shown != menuBarItemShown { menuBarItemShown = shown }
    }

    /// The tooltip on the menu bar item.
    func toolTip(now: Date = Date()) -> String {
        switch store.overall(now: now) {
        case .loading: return "Varlatch"
        case .cliMissing: return "Varlatch: the varlatch CLI was not found"
        case .unsupported: return "Varlatch: this varlatch CLI is too old"
        case .unavailable: return "Varlatch: the varlatch CLI did not answer"
        case .signedOut: return "Varlatch: not logged in"
        case .ok, .expiring, .expired:
            let lines = store.servers.map { server -> String in
                let host = Sessions.host(of: server.server)
                if server.health(now: now) == .expired { return "\(host): expired" }
                guard let expiresAt = server.expiresAt else { return "\(host): no expiry recorded" }
                return "\(host): " + Sessions.remaining(until: expiresAt, now: now)
            }
            return (["Varlatch"] + lines).joined(separator: "\n")
        }
    }
}
