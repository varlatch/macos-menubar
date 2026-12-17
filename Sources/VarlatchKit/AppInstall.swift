import Foundation

/// How this copy of the app is installed, which decides how it opens at
/// login, how it is updated, and whether it looks for its own new releases.
public enum AppInstall: Equatable, Sendable {
    /// The signed app, put in an Applications folder by Homebrew's cask.
    case homebrewCask
    /// The signed app, downloaded and put in an Applications folder by hand.
    case download
    /// Still on the disk image, or run by macOS from a temporary read-only
    /// copy because it was opened where it was downloaded. Neither path
    /// lasts, so nothing may be registered for it.
    case notMoved
    /// Anything else, such as a build in a checkout.
    case other

    public static let caskToken = "varlatch-menubar"
    static let brewPrefixes = ["/opt/homebrew", "/usr/local"]

    /// - Parameter exists: whether a path exists (Homebrew's cask record is checked).
    public static func kind(ofBundlePath path: String, home: String = NSHomeDirectory(),
                            exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> AppInstall {
        if path.hasPrefix("/Volumes/") || path.contains("/AppTranslocation/") { return .notMoved }
        guard path.hasPrefix("/Applications/") || path.hasPrefix(home + "/Applications/") else { return .other }
        return brewPrefixes.contains { exists("\($0)/Caskroom/\(caskToken)") } ? .homebrewCask : .download
    }

    /// Whether the app opens itself at login on its first start, rather than
    /// only when asked to.
    public var isInstalled: Bool {
        switch self {
        case .homebrewCask, .download: return true
        case .notMoved, .other: return false
        }
    }
}

/// What the `varlatch-menubar` formula (until 0.5.0, compiled on the user's
/// Mac) left in the home directory, which the signed app in an Applications
/// folder replaces: the LaunchAgent that opens Homebrew's copy at login, and
/// the link to that copy in `~/Applications`. Left alone, the old copy would
/// come back at the next login. Only what leads to Homebrew's `opt` link is
/// touched.
public enum FormulaLeftovers {
    static let formula = "varlatch-menubar"
    static let optSuffix = "/opt/\(formula)/Varlatch.app"
    public static let agentLabel = "com.varlatch.menubar.login"

    /// The LaunchAgent, if it is the one that opens the formula's copy.
    public static func agent(home: String = NSHomeDirectory()) -> URL? {
        let url = URL(fileURLWithPath: home).appendingPathComponent("Library/LaunchAgents/\(agentLabel).plist")
        guard let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let arguments = plist["ProgramArguments"] as? [String],
              arguments.last?.hasSuffix(optSuffix) == true else { return nil }
        return url
    }

    /// `~/Applications/Varlatch.app`, if it is a link to the formula's copy
    /// (whether or not that copy is still there).
    public static func link(home: String = NSHomeDirectory(), fileManager: FileManager = .default) -> URL? {
        let url = URL(fileURLWithPath: home).appendingPathComponent("Applications/Varlatch.app")
        guard let target = try? fileManager.destinationOfSymbolicLink(atPath: url.path),
              target.hasSuffix(optSuffix) else { return nil }
        return url
    }

    /// Whether a running copy of the app at `bundlePath` is the formula's.
    public static func isFormulaCopy(_ bundlePath: String) -> Bool {
        bundlePath.contains("/Cellar/\(formula)/") || bundlePath.hasSuffix(optSuffix)
    }
}
