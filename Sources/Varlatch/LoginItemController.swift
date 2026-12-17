import AppKit
import ServiceManagement
import VarlatchKit

/// Launch at login: the app in an Applications folder is a login item
/// (`SMAppService`).
@MainActor
final class LoginItemController {
    private(set) var lastError = ""

    let install = AppInstall.kind(ofBundlePath: Bundle.main.bundlePath)

    /// At launch, make the system match the setting (on by default), but
    /// leave a development build alone.
    func reconcileAtLaunch(wanted: Bool) {
        guard install.isInstalled else { return }
        set(wanted)
    }

    /// The signed app in an Applications folder takes over from a copy the
    /// Homebrew formula installed: quits it, and removes its LaunchAgent and
    /// its link in `~/Applications`. Returns what it did, for the debug
    /// state. Run before `reconcileAtLaunch`, which then registers this copy.
    func retireFormulaCopy() -> [String] {
        guard install == .homebrewCask || install == .download else { return [] }
        var done: [String] = []
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: "com.varlatch.menubar")
        where app.processIdentifier != getpid() && FormulaLeftovers.isFormulaCopy(app.bundleURL?.path ?? "") {
            app.terminate()
            done.append("quit \(app.bundleURL?.path ?? "")")
        }
        if let agent = FormulaLeftovers.agent(), (try? FileManager.default.removeItem(at: agent)) != nil {
            Self.bootout()
            done.append("removed \(agent.path)")
        }
        if let link = FormulaLeftovers.link(), (try? FileManager.default.removeItem(at: link)) != nil {
            done.append("removed \(link.path)")
        }
        return done
    }

    func set(_ wanted: Bool) {
        // A path on the disk image, or macOS's temporary copy, is gone at
        // the next login. The panel says to move the app first.
        guard install != .notMoved else { return }
        do {
            let service = SMAppService.mainApp
            if wanted, service.status == .notRegistered || service.status == .notFound {
                try service.register()
            } else if !wanted, service.status == .enabled || service.status == .requiresApproval {
                try service.unregister()
            }
            lastError = ""
        } catch {
            lastError = error.localizedDescription
        }
    }

    enum Status: String { case on, off, needsApproval }

    var status: Status {
        switch SMAppService.mainApp.status {
        case .enabled: return .on
        case .requiresApproval: return .needsApproval
        default: return .off
        }
    }

    /// Unloads the formula's agent if a login loaded it; nothing to do otherwise.
    private static func bootout() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = ["bootout", "gui/\(getuid())/\(FormulaLeftovers.agentLabel)"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }
}
