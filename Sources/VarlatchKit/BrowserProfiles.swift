import Foundation

// Which browser profile opens links (Varlatch ADR-0073). The choice lives in
// the CLI (`varlatch browser`); the app shows it, changes it with `browser
// set` and `unset`, and opens links with `browser open`. A profile is the
// pair of installation ID and directory key, never a name or a path. Local
// names and accounts are identifying data: shown as plain text in the panel
// only, never logged.

/// A profile's identity: an installation ID and a directory key
/// (`Default` or `Profile N`), exactly as `browser list --json` gives them
/// and `browser set` stores them. An empty directory is an installation
/// chosen without a profile (its last used profile).
public struct ProfilePair: Hashable, Codable, Sendable {
    public var install: String
    public var directory: String

    public init(install: String, directory: String) {
        self.install = install
        self.directory = directory
    }
}

public enum BrowserNames {
    // `\A` and `\z`: ICU's `$` would also match before a final newline.

    /// How the CLI names an installation: lowercase letters only.
    public static func isInstall(_ id: String) -> Bool {
        id.range(of: #"\A[a-z]{1,32}\z"#, options: .regularExpression) != nil
    }

    /// `Default` or `Profile 1` to `Profile 9999`, as Chromium names the
    /// profiles people create.
    public static func isDirectory(_ key: String) -> Bool {
        key.range(of: #"\A(Default|Profile [1-9][0-9]{0,3})\z"#, options: .regularExpression) != nil
    }

    public static func displayName(_ install: String) -> String {
        ["chrome": "Chrome", "chromium": "Chromium", "edge": "Edge", "brave": "Brave"][install] ?? install
    }
}

/// One profile from `browser list --json`.
public struct BrowserProfile: Equatable, Sendable {
    public var directory: String
    public var localName: String
    public var account: String
    /// The path of its account picture, as the CLI checked it; loaded only
    /// after `AvatarFile.load`'s own check.
    public var avatar: String?
    /// `#rrggbb`.
    public var color: String?

    public init(directory: String, localName: String = "", account: String = "", avatar: String? = nil, color: String? = nil) {
        self.directory = directory
        self.localName = localName
        self.account = account
        self.avatar = avatar
        self.color = color
    }
}

public struct BrowserInstallation: Equatable, Sendable {
    public var install: String
    public var profiles: [BrowserProfile]

    public init(install: String, profiles: [BrowserProfile]) {
        self.install = install
        self.profiles = profiles
    }
}

/// `varlatch browser list --json`, keeping only the fields the app shows
/// and only installation IDs and directory keys of the forms the CLI
/// allows. Nil when the output is not one JSON object.
public enum BrowserList {
    public static func parse(_ text: String) -> [BrowserInstallation]? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return nil }
        let raw = object["installations"] as? [Any] ?? []
        return raw.compactMap { item -> BrowserInstallation? in
            guard let item = item as? [String: Any], let install = item["install"] as? String,
                  BrowserNames.isInstall(install) else { return nil }
            let profiles = (item["profiles"] as? [Any] ?? []).compactMap { p -> BrowserProfile? in
                guard let p = p as? [String: Any], let directory = p["directory"] as? String,
                      BrowserNames.isDirectory(directory) else { return nil }
                return BrowserProfile(directory: directory,
                                      localName: p["localName"] as? String ?? "",
                                      account: p["account"] as? String ?? "",
                                      avatar: (p["avatar"] as? String).flatMap(AvatarFile.plausiblePath),
                                      color: (p["color"] as? String).flatMap(Avatar.normalizedColor))
            }
            return BrowserInstallation(install: install, profiles: profiles)
        }
    }
}

/// The choice that applies, from `browser show --json`.
public struct BrowserChoice: Equatable, Sendable {
    public enum Source: String, Sendable {
        /// The server's own choice.
        case server
        /// The default choice.
        case `default`
        /// Nothing chosen: the system's default browser.
        case system
    }

    public var source: Source
    /// An installation ID, or `system`.
    public var install: String
    /// A directory key; nil for the last used profile.
    public var profile: String?
    public var app: Bool

    public init(source: Source, install: String, profile: String? = nil, app: Bool = false) {
        self.source = source
        self.install = install
        self.profile = profile
        self.app = app
    }

    public static let system = BrowserChoice(source: .system, install: "system")

    public var isSystem: Bool { install == "system" }

    /// The profile it opens in, for the picker and the hidden-profile
    /// rules; nil for the system's default browser.
    public var pair: ProfilePair? {
        isSystem ? nil : ProfilePair(install: install, directory: profile ?? "")
    }

    public static func parse(_ text: String) -> BrowserChoice? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let source = (object["source"] as? String).flatMap(Source.init(rawValue:)),
              let install = object["install"] as? String,
              install == "system" || BrowserNames.isInstall(install) else { return nil }
        let profile = (object["profile"] as? String).flatMap { BrowserNames.isDirectory($0) ? $0 : nil }
        return BrowserChoice(source: source, install: install, profile: install == "system" ? nil : profile,
                             app: install != "system" && (object["app"] as? Bool ?? false))
    }
}

/// What `browser open --json` did. It never contains the link.
public struct BrowserOpenResult: Equatable, Sendable {
    public enum Opened: String, Sendable { case chosen, system, fallback, none }
    public var opened: Opened
    public var reason: String?

    public init(opened: Opened, reason: String? = nil) {
        self.opened = opened
        self.reason = reason
    }

    public static func parse(_ text: String) -> BrowserOpenResult? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let object = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8)) as? [String: Any],
              let opened = (object["opened"] as? String).flatMap(Opened.init(rawValue:)) else { return nil }
        return BrowserOpenResult(opened: opened, reason: object["reason"] as? String)
    }

    /// Why the chosen browser was not used, for a notification.
    public static func describe(reason: String?) -> String {
        switch reason {
        case "install-unknown": return "the chosen browser is not one Varlatch knows"
        case "install-missing": return "the chosen browser is not installed here"
        case "install-managed": return "the chosen browser's data directory is set by a managed policy"
        case "policy-unreadable": return "the chosen browser's managed policy could not be read"
        case "profile-missing": return "the chosen profile is not there any more"
        case "launch-failed": return "the chosen browser did not start"
        default: return "the chosen browser could not be used"
        }
    }
}

/// Which choice `browser open` and `browser set` act on.
public enum BrowserTarget: Hashable, Sendable {
    case server(String)
    /// The default choice: release notes, and servers without a choice of
    /// their own.
    case `default`

    public var selector: [String] {
        switch self {
        case .server(let url): return ["--server", url]
        case .default: return ["--default"]
        }
    }
}

/// A row picked in the picker.
public enum BrowserPick: Hashable, Sendable {
    /// A server follows the default again.
    case inherit
    /// The system's default browser.
    case system
    /// An installation, with a profile directory or (empty) its last used
    /// profile.
    case profile(ProfilePair)
}

/// The `browser` arguments that store a pick, per ADR-0073 Amendment 2's
/// "Storing" rules. Nil for a pick that does not apply to the target.
public enum BrowserStoring {
    /// `own`: the edited choice's own setting (a server's own choice, or the
    /// stored default), nil when it has none. Picking another row keeps its
    /// `app` flag; one with no choice of its own stores no `--app`.
    public static func arguments(for pick: BrowserPick, target: BrowserTarget, own: BrowserChoice?) -> [String]? {
        let keepApp = own.map { !$0.isSystem && $0.app } ?? false
        switch (pick, target) {
        case (.inherit, .server):
            return ["browser", "unset"] + target.selector
        case (.inherit, .default):
            return nil
        case (.system, .server):
            return ["browser", "set"] + target.selector + ["system"]
        case (.system, .default):
            // No default choice is the system's default browser.
            return ["browser", "unset", "--default"]
        case (.profile(let pair), _):
            return setArguments(pair: pair, target: target, app: keepApp)
        }
    }

    /// The app-window switch: the same installation and profile, with or
    /// without `--app`. Nil when the edited choice has no installation.
    public static func appArguments(_ on: Bool, target: BrowserTarget, own: BrowserChoice?) -> [String]? {
        guard let own, let pair = own.pair else { return nil }
        return setArguments(pair: pair, target: target, app: on)
    }

    static func setArguments(pair: ProfilePair, target: BrowserTarget, app: Bool) -> [String]? {
        guard BrowserNames.isInstall(pair.install),
              pair.directory.isEmpty || BrowserNames.isDirectory(pair.directory) else { return nil }
        var args = ["browser", "set"] + target.selector + [pair.install]
        if !pair.directory.isEmpty { args += ["--profile", pair.directory] }
        if app { args.append("--app") }
        return args
    }
}

/// Which browsers macOS keeps this app from reading. Since macOS 27, the
/// data folders of Chrome, Edge and Brave are closed to other apps until
/// someone allows it in System Settings; macOS does not ask. The CLI runs
/// as part of this app, is refused the same way, and then lists no such
/// browser. Only whether the file opens is checked, nothing is read.
public enum BrowserAccess {
    /// Each installation's `Local State`, under the home directory, where
    /// the CLI looks for it.
    static let localState: [(install: String, path: String)] = [
        ("chrome", "Google/Chrome"), ("chromium", "Chromium"), ("edge", "Microsoft Edge"),
        ("brave", "BraveSoftware/Brave-Browser"),
    ].map { ($0.0, "Library/Application Support/\($0.1)/Local State") }

    /// The Files & Folders list in System Settings.
    public static let settingsURL =
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")!

    /// The installations not in `listed` whose `Local State` macOS refuses.
    public static func blocked(home: String, listed: [String],
                               openError: (String) -> Int32) -> [String] {
        localState.filter { !listed.contains($0.install) && openError(home + "/" + $0.path) == EPERM }.map(\.install)
    }

    /// `errno` of opening the file for reading, 0 when it opens. macOS's
    /// privacy refusal is EPERM; plain file permissions give EACCES.
    public static func openError(_ path: String) -> Int32 {
        let fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd < 0 else { close(fd); return 0 }
        return errno
    }

    public static func text(blocked: [String]) -> String {
        // The apps' own names, as System Settings lists them.
        let apps = ["chrome": "Google Chrome", "edge": "Microsoft Edge", "brave": "Brave Browser"]
        let names = blocked.map { apps[$0] ?? BrowserNames.displayName($0) }.joined(separator: ", ")
        return "macOS blocks Varlatch from reading the profiles of \(names). "
            + "In System Settings, under Privacy & Security, Files & Folders, open Varlatch and turn on \(names)."
    }
}

/// What the app knows about browser choices: the installations here, the
/// default choice, and each listed server's resolved choice.
public struct BrowserState: Equatable, Sendable {
    public var installations: [BrowserInstallation]
    /// `browser show --default`; nil when unknown.
    public var defaultShown: BrowserChoice?
    /// `browser show --server <url>` per listed server.
    public var servers: [String: BrowserChoice]
    /// Installations macOS keeps the app from reading (`BrowserAccess`).
    public var blocked: [String]

    public init(installations: [BrowserInstallation] = [], defaultShown: BrowserChoice? = nil,
                servers: [String: BrowserChoice] = [:], blocked: [String] = []) {
        self.installations = installations
        self.defaultShown = defaultShown
        self.servers = servers
        self.blocked = blocked
    }

    /// The stored default, or nil when there is none.
    public var defaultChoice: BrowserChoice? {
        guard let d = defaultShown, d.source == .default else { return nil }
        return d
    }

    /// A server's own choice, or nil when it inherits.
    public func ownChoice(_ server: String) -> BrowserChoice? {
        guard let c = servers[server], c.source == .server else { return nil }
        return c
    }

    /// The edited choice's own setting.
    public func own(_ target: BrowserTarget) -> BrowserChoice? {
        switch target {
        case .server(let s): return ownChoice(s)
        case .default: return defaultChoice
        }
    }

    /// What a target's links open in: its own choice, else the default,
    /// else the system's default browser.
    public func resolved(_ target: BrowserTarget) -> BrowserChoice {
        switch target {
        case .default: return defaultChoice ?? .system
        case .server(let s):
            if let c = servers[s] { return c }
            return defaultChoice ?? .system
        }
    }

    public func profile(_ pair: ProfilePair) -> BrowserProfile? {
        guard !pair.directory.isEmpty else { return nil }
        return installations.first { $0.install == pair.install }?.profiles.first { $0.directory == pair.directory }
    }

    /// The choices in use: the default and every listed server's own
    /// choice, once per pair. Never hidden.
    public func inUse(servers listed: [String]) -> [ProfilePair] {
        var out: [ProfilePair] = []
        for choice in [defaultChoice] + listed.map(ownChoice) {
            guard let pair = choice?.pair, !out.contains(pair) else { continue }
            out.append(pair)
        }
        return out
    }

    /// The browser, local name and account: tooltips and the inherited row.
    public func text(for choice: BrowserChoice?) -> String {
        guard let choice, let pair = choice.pair else { return "System default" }
        let browser = BrowserNames.displayName(pair.install)
        if pair.directory.isEmpty { return browser + " · last used profile" }
        guard let p = profile(pair) else { return browser + " · " + pair.directory + " (not found here)" }
        return [browser, p.localName, p.account].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// The row's tooltip.
    public func tooltip(_ target: BrowserTarget) -> String {
        let c = resolved(target)
        var text: String
        switch target {
        case .default:
            text = "Default browser: " + self.text(for: defaultChoice)
            if c.app { text += ", in an app window" }
            return text + ". For release notes and servers without a choice of their own. Click to change."
        case .server:
            text = "Opens in " + self.text(for: c)
            if c.app { text += ", in an app window" }
            if c.source == .default { text += " (the default)" }
            return text + ". Click to change."
        }
    }

    // MARK: The picker

    public struct Row: Equatable, Identifiable, Sendable {
        public var pair: ProfilePair
        public var title: String
        public var detail: String
        public var hidden: Bool
        public var id: ProfilePair { pair }
    }

    /// A picker row's text: the local name (else the account, else the
    /// directory), then the browser, the account and the directory key; for
    /// an installation without a profile, its name, ID and "last used
    /// profile".
    public func row(_ pair: ProfilePair, hidden: Bool = false) -> Row {
        let browser = BrowserNames.displayName(pair.install)
        if pair.directory.isEmpty {
            return Row(pair: pair, title: browser, detail: pair.install + " · last used profile", hidden: hidden)
        }
        let p = profile(pair)
        let name = p.map { $0.localName.isEmpty ? $0.account : $0.localName } ?? ""
        var detail = [browser]
        if let p, !p.localName.isEmpty, !p.account.isEmpty { detail.append(p.account) }
        detail.append(p == nil ? pair.directory + " (not found here)" : pair.directory)
        return Row(pair: pair, title: name.isEmpty ? pair.directory : name, detail: detail.joined(separator: " · "),
                   hidden: hidden)
    }

    /// The full list: each installation's profiles, then its last used
    /// profile; hidden profiles only with `showHidden`. The filter is a
    /// case-insensitive substring of the row's text or installation ID.
    public func fullRows(filter: String, hidden: Set<ProfilePair>, showHidden: Bool) -> [Row] {
        let f = filter.trimmingCharacters(in: .whitespaces).lowercased()
        var out: [Row] = []
        func add(_ row: Row) {
            let text = (row.title + " " + row.detail + " " + row.pair.install).lowercased()
            if f.isEmpty || text.contains(f) { out.append(row) }
        }
        for installation in installations {
            for p in installation.profiles {
                let pair = ProfilePair(install: installation.install, directory: p.directory)
                let isHidden = hidden.contains(pair)
                if isHidden && !showHidden { continue }
                add(row(pair, hidden: isHidden))
            }
            add(row(ProfilePair(install: installation.install, directory: "")))
        }
        return out
    }

    /// How many listed profiles are hidden.
    public func hiddenCount(_ hidden: Set<ProfilePair>) -> Int {
        installations.reduce(0) { n, i in
            n + i.profiles.filter { hidden.contains(ProfilePair(install: i.install, directory: $0.directory)) }.count
        }
    }

    // MARK: Avatars

    /// The avatar for a choice: the system glyph, an installation's glyph
    /// with its first letter, or the profile's picture or coloured letter.
    public func avatar(for choice: BrowserChoice?) -> Avatar {
        guard let pair = choice?.pair else { return .system }
        return avatar(for: pair)
    }

    public func avatar(for pair: ProfilePair) -> Avatar {
        if pair.directory.isEmpty { return .installation(Avatar.letter(of: pair.install)) }
        let p = profile(pair)
        let letter = Avatar.letter(of: p.map { $0.localName.isEmpty ? $0.account : $0.localName } ?? "")
        return .profile(picture: p?.avatar, letter: letter, color: p?.color ?? Avatar.neutral)
    }
}

/// How a choice is drawn. The app loads `picture` only through
/// `AvatarFile.load`, and draws the letter when that fails.
public enum Avatar: Equatable, Sendable {
    /// The system's default browser: a plain browser glyph.
    case system
    /// An installation without a profile: the glyph with its first letter.
    case installation(String)
    case profile(picture: String?, letter: String, color: String)

    public static let neutral = "#8a8a8a"

    /// The first letter, upper case; "?" for an empty name.
    public static func letter(of name: String) -> String {
        guard let first = name.trimmingCharacters(in: .whitespacesAndNewlines).first else { return "?" }
        return String(first).uppercased()
    }

    /// `#rrggbb` in lower case, or nil.
    public static func normalizedColor(_ text: String) -> String? {
        guard text.range(of: #"\A#[0-9a-fA-F]{6}\z"#, options: .regularExpression) != nil else { return nil }
        return text.lowercased()
    }

    public static func rgb(_ hex: String) -> (r: Double, g: Double, b: Double)? {
        guard let hex = normalizedColor(hex), let v = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        return (Double((v >> 16) & 0xff) / 255, Double((v >> 8) & 0xff) / 255, Double(v & 0xff) / 255)
    }

    /// WCAG relative luminance.
    public static func luminance(_ hex: String) -> Double {
        guard let c = rgb(hex) else { return 0 }
        func lin(_ v: Double) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(c.r) + 0.7152 * lin(c.g) + 0.0722 * lin(c.b)
    }

    /// The letter is black or white, whichever contrasts more with the
    /// circle (WCAG contrast ratio); white on a tie.
    public static func letterIsWhite(on hex: String) -> Bool {
        let l = luminance(hex)
        return (1.05 / (l + 0.05)) >= ((l + 0.05) / 0.05)
    }
}

/// The avatar load check (ADR-0073 Amendment 2): just before loading, the
/// path is checked again with `lstat`: its file name is exactly
/// `Google Profile Picture.png` or Edge's `Edge Profile Picture.png`, and
/// it is a regular file (not a symlink) of at most 1 MiB. The bytes are read into memory only; neither they nor
/// the path go to a log, a temporary file or a disk cache, including in an
/// error.
public enum AvatarFile {
    public static let name = "Google Profile Picture.png"
    private static let names: Set<String> = [name, "Edge Profile Picture.png"]
    public static let maxBytes = 1 << 20

    /// A path worth keeping from `list --json`: absolute, ending in the
    /// picture's name, without control characters.
    public static func plausiblePath(_ path: String) -> String? {
        guard path.hasPrefix("/"), names.contains((path as NSString).lastPathComponent), path.utf8.count <= 4096,
              !path.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else { return nil }
        return path
    }

    /// The picture's bytes, or nil when the check fails or it cannot be read.
    public static func load(_ path: String) -> Data? {
        guard plausiblePath(path) != nil else { return nil }
        var st = stat()
        guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_size > 0,
              st.st_size <= off_t(maxBytes) else { return nil }
        // Opened without following a symlink, and checked again on the open
        // file: a file swapped after the lstat is not read.
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var fst = stat()
        guard fstat(fd, &fst) == 0, (fst.st_mode & S_IFMT) == S_IFREG, fst.st_dev == st.st_dev, fst.st_ino == st.st_ino,
              fst.st_size <= off_t(maxBytes) else { return nil }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 << 10)
        while data.count <= maxBytes {
            let n = read(fd, &buffer, buffer.count)
            if n < 0 { return nil }
            if n == 0 { break }
            data.append(buffer, count: n)
        }
        return data.isEmpty || data.count > maxBytes ? nil : data
    }
}

/// The profiles hidden from the picker's full list: a display preference of
/// this app only, kept as installation and directory pairs (never a path)
/// in `hidden-profiles.json` in its Application Support directory. The
/// CLI's settings are not touched.
public struct HiddenProfiles: Equatable, Sendable {
    public private(set) var pairs: Set<ProfilePair>

    public init(_ pairs: Set<ProfilePair> = []) {
        self.pairs = pairs.filter { BrowserNames.isInstall($0.install) && BrowserNames.isDirectory($0.directory) }
    }

    public mutating func hide(_ pair: ProfilePair) {
        guard BrowserNames.isInstall(pair.install), BrowserNames.isDirectory(pair.directory) else { return }
        pairs.insert(pair)
    }

    public mutating func unhide(_ pair: ProfilePair) {
        pairs.remove(pair)
    }

    /// Drops the pairs whose profile is gone, only after a `list` that
    /// succeeded: when it has that installation with a non-empty profile
    /// list that does not contain the directory. A missing installation or
    /// an empty profile list changes nothing.
    public mutating func prune(after list: [BrowserInstallation]) {
        pairs = pairs.filter { pair in
            let gone = list.contains { i in
                i.install == pair.install && !i.profiles.isEmpty && !i.profiles.contains { $0.directory == pair.directory }
            }
            return !gone
        }
    }

    public static func load(from url: URL) -> HiddenProfiles {
        guard let data = try? Data(contentsOf: url),
              let list = try? JSONDecoder().decode([ProfilePair].self, from: data) else { return HiddenProfiles() }
        return HiddenProfiles(Set(list))
    }

    public func save(to url: URL) {
        let list = pairs.sorted { ($0.install, $0.directory) < ($1.install, $1.directory) }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(list) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
