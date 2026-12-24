import AppKit
import Combine
import notify
import VarlatchKit

/// Checks without synthetic input. With the `debugHooks` default on
/// (`defaults write com.varlatch.menubar debugHooks -bool true`), the app
/// writes its state to `debug-state.json` in its Application Support
/// directory whenever it changes, and answers
/// `notifyutil -p com.varlatch.menubar.debug.<name>` for these names:
/// dump-state, open-panel, settings, refresh, and these actions on the
/// first server shown (or the one "Log In" would use): sign-in, device,
/// cancel, verify, logout, and for remote renewal ask-on-phone,
/// cancel-remote-renewal, open-remote-renewal-page, remote-renewal-on,
/// remote-renewal-off, clean-up; quit; and check-releases (when the once-an-hour
/// rule allows), check-app-releases (the same, for this app), install-cli (opens Terminal), check-app-update, and
/// restart (only with a newer copy installed).
@MainActor
enum DebugHooks {
    static let prefix = "com.varlatch.menubar.debug."
    private static var tokens: [Int32] = []
    private static var events: [String: [String]] = [:]
    private static var subscriptions: Set<AnyCancellable> = []

    static var enabled: Bool { UserDefaults.standard.bool(forKey: "debugHooks") }

    static var stateURL: URL {
        AppSupport.directory.appendingPathComponent("debug-state.json")
    }

    static func install() {
        guard enabled else { return }
        let actions: [String: @MainActor () -> Void] = [
            "dump-state": { writeState() },
            "open-panel": { StatusItem.openPanel() },
            "settings": { SettingsOpener.open() },
            "refresh": { Task { await AppController.shared.store.refresh() } },
            "sign-in": { firstServer.map(AppController.shared.signIn(to:)) },
            "cancel": { AppController.shared.cancelSignIn() },
            "device": { firstServer.map(AppController.shared.signInFromAnotherDevice(to:)) },
            "verify": { AppController.shared.verify() },
            "logout": { firstServer.map(AppController.shared.logout) },
            "quit": { NSApp.terminate(nil) },
            "check-releases": { AppController.shared.checkReleases(maxAge: 0) },
            "check-app-releases": { AppController.shared.checkAppReleases(maxAge: 0) },
            "install-cli": { AppController.shared.installCLI() },
            "check-app-update": { AppController.shared.checkInstalledUpdate() },
            "restart": { AppController.shared.restartToUpdate() },
            "ask-on-phone": { firstServer.map(AppController.shared.askOnPhone) },
            "cancel-remote-renewal": { firstServer.map(AppController.shared.cancelRemoteRenewal) },
            "open-remote-renewal-page": { firstServer.map(AppController.shared.openRemoteRenewalPage) },
            "remote-renewal-on": { firstServer.map { AppController.shared.setRemoteRenewal(true, for: $0) } },
            "remote-renewal-off": { firstServer.map { AppController.shared.setRemoteRenewal(false, for: $0) } },
            "clean-up": { firstServer.map(AppController.shared.cleanUpRemoteRenewal) },
        ]
        for (name, action) in actions {
            var token: Int32 = 0
            notify_register_dispatch(prefix + name, &token, DispatchQueue.main) { _ in
                MainActor.assumeIsolated { action() }
            }
            tokens.append(token)
        }
        // After each change has been applied.
        for publisher in [AppController.shared.store.objectWillChange.eraseToAnyPublisher(),
                          AppController.shared.signIn.objectWillChange.eraseToAnyPublisher(),
                          AppController.shared.browser.objectWillChange.eraseToAnyPublisher(),
                          AppController.shared.remote.objectWillChange.eraseToAnyPublisher(),
                          AppController.shared.objectWillChange.eraseToAnyPublisher()] {
            publisher
                .receive(on: RunLoop.main)
                .sink { _ in writeState() }
                .store(in: &subscriptions)
        }
        writeState()
    }

    private static var firstServer: String? {
        let store = AppController.shared.store
        return store.servers.first?.server ?? store.knownServer
    }

    static func redacted(_ state: SignInController.State) -> String {
        switch state {
        case .browser(let server, let link):
            return "browser(server: \(server), link: \(link == nil ? "none yet" : "held"))"
        default:
            return "\(state)"
        }
    }

    /// Keeps the last values of something that happened, such as the
    /// notifications posted, for the state file.
    static func record(_ key: String, _ values: [String]) {
        guard enabled else { return }
        events[key, default: []].append(contentsOf: values)
        writeState()
    }

    static func writeState() {
        guard enabled else { return }
        let controller = AppController.shared
        let store = controller.store
        let now = Date()
        var state: [String: Any] = [
            "bundlePath": Bundle.main.bundlePath,
            "environmentPATH": ProcessInfo.processInfo.environment["PATH"] ?? "",
            "cliPath": store.cliPath ?? "",
            "cliState": "\(store.cliState)",
            "cliVersion": store.cliVersion?.description ?? "",
            "overall": store.overall(now: now).rawValue,
            "servers": store.servers.map { server -> String in
                let probe = store.probe(for: server).map { " · " + Sessions.probeText($0) } ?? ""
                return "\(server.server) \(server.health(now: now).rawValue): \(Sessions.detail(for: server, now: now))\(probe)"
            },
            "knownServer": store.knownServer ?? "",
            "rememberedServers": store.memory.servers,
            // Never the sign-in link: it holds the callback's nonce.
            "signIn": redacted(controller.signIn.state),
            // Whether `browser` is there, and how much it lists; never a
            // profile's name, account or picture.
            "browserCapable": controller.browser.capable,
            "browserInstallations": controller.browser.state.installations.map {
                "\($0.install): \($0.profiles.count) profiles"
            },
            "browserBlocked": controller.browser.state.blocked,
            "browserHiddenProfiles": controller.browser.hidden.pairs.count,
            "deviceSignIn": controller.deviceSignIn,
            // Remote renewal: what each row shows; a page link only as
            // "held".
            "remoteRenewalCapability": "\(controller.remote.capability)",
            "remoteRenewal": store.servers.map { server -> String in
                let row = controller.remote.row(for: server, now: now)
                return "\(server.server): line=\(row.line ?? "none") link=\(row.link == nil ? "none" : "held") "
                    + "cancel=\(row.cancel) ask=\(row.ask.map { "\($0)" } ?? "none") askShown=\(row.askShown) "
                    + "cleanUp=\(row.cleanUp) toggle=\(row.toggle.map { "\($0)" } ?? "none") "
                    + "working=\(row.working) notice=\(row.notice ?? "none")"
            },
            "cliInstall": controller.cliInstall.map { "\($0)" } ?? "",
            "availableRelease": controller.availableRelease?.description ?? "",
            "runningApp": controller.runningApp.map { "\($0.displayVersion) at \($0.path)" } ?? "",
            "installedUpdate": controller.installedUpdate.map { "\($0.displayVersion) at \($0.path)" } ?? "",
            "appInstall": "\(controller.loginItem.install)",
            "availableAppRelease": controller.availableAppRelease?.description ?? "",
            "processIdentifier": Int(ProcessInfo.processInfo.processIdentifier),
            "releaseCache": "\(controller.releases.cache)",
            "verifying": store.verifying,
            "verifyError": store.verifyError ?? "",
            "loggingOut": Array(controller.loggingOut),
            "hiddenServers": store.allServers.count - store.servers.count,
            "menuBarItemShown": controller.menuBarItemShown,
            "toolTip": StatusItem.button?.toolTip ?? "",
            "panelOpen": StatusItem.isPanelOpen,
            "notificationAuthorization": controller.notifier.authorization,
            "loginItemStatus": controller.loginItem.status.rawValue,
            "loginItemError": controller.loginItem.lastError,
            "preferences": "\(store.preferences)",
            "windows": NSApp.windows.filter(\.isVisible).map {
                "\($0.className) frame=\(NSStringFromRect($0.frame))"
            },
            "writtenAt": ISO8601DateFormatter().string(from: now),
        ]
        for (key, values) in events { state[key] = Array(values.suffix(20)) }
        do {
            try FileManager.default.createDirectory(at: stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONSerialization.data(withJSONObject: state, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: stateURL, options: .atomic)
        } catch {
            NSLog("Varlatch: cannot write debug state: \(error)")
        }
    }
}

/// `~/Library/Application Support/com.varlatch.menubar/`.
enum AppSupport {
    static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.varlatch.menubar")
    }
}
