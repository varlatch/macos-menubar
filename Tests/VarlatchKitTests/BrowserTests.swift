import Foundation
import Testing
@testable import VarlatchKit

/// `browser list --json` as the CLI prints it, with avatars and colours.
private let listJSON = """
{
  "version": 1,
  "installations": [
    {
      "install": "chrome",
      "profiles": [
        {"directory": "Default", "localName": "Personal", "account": "", "color": "#1A73E8"},
        {"directory": "Profile 1", "localName": "example.com", "account": "you@example.com",
         "avatar": "/Users/u/Library/Application Support/Google/Chrome/Profile 1/Google Profile Picture.png"},
        {"directory": "Profile 2", "localName": "example.com", "account": "ops@example.com"}
      ]
    },
    {"install": "brave", "profiles": []}
  ]
}
"""

struct BrowserParsingTests {
    @Test func list() throws {
        let list = try #require(BrowserList.parse(listJSON))
        #expect(list.map(\.install) == ["chrome", "brave"])
        #expect(list[0].profiles.map(\.directory) == ["Default", "Profile 1", "Profile 2"])
        #expect(list[0].profiles[0].color == "#1a73e8")
        #expect(list[0].profiles[0].avatar == nil)
        #expect(list[0].profiles[1].avatar?.hasSuffix("/Profile 1/Google Profile Picture.png") == true)
        #expect(list[0].profiles[1].account == "you@example.com")
        #expect(list[1].profiles.isEmpty)
    }

    @Test func listKeepsOnlyWhatTheCLIAllows() throws {
        let json = """
        {"version":1,"installations":[
          {"install":"Chrome","profiles":[{"directory":"Default"}]},
          {"install":"../x","profiles":[]},
          {"install":"edge","profiles":[
            {"directory":"Guest Profile"},{"directory":"System Profile"},{"directory":"../Default"},
            {"directory":"Profile 0"},{"directory":"Profile 10000"},{"directory":"Profile 1\\n"},
            {"directory":"Profile 3","localName":"Work","avatar":"relative/Google Profile Picture.png","color":"red"},
            {"directory":"Profile 4","avatar":"/a/other.png","color":"#12345"},
            {"directory":"Profile 5","avatar":"/a/b\\u0007/Google Profile Picture.png"}
          ]}
        ]}
        """
        let list = try #require(BrowserList.parse(json))
        #expect(list.map(\.install) == ["edge"])
        #expect(list[0].profiles.map(\.directory) == ["Profile 3", "Profile 4", "Profile 5"])
        #expect(list[0].profiles.allSatisfy { $0.avatar == nil && $0.color == nil })
        #expect(BrowserList.parse("not json") == nil)
        #expect(!BrowserNames.isDirectory("Default\n"))
        #expect(!BrowserNames.isInstall("chrome\n"))
        #expect(Avatar.normalizedColor("#123456\n") == nil)
        #expect(BrowserList.parse("[]") == nil)
    }

    @Test func show() {
        #expect(BrowserChoice.parse(#"{"version":1,"source":"server","install":"chrome","profile":"Profile 1","app":true}"#)
                == BrowserChoice(source: .server, install: "chrome", profile: "Profile 1", app: true))
        #expect(BrowserChoice.parse(#"{"version":1,"source":"default","install":"edge","app":false}"#)
                == BrowserChoice(source: .default, install: "edge"))
        #expect(BrowserChoice.parse(#"{"version":1,"source":"system","install":"system"}"#) == .system)
        #expect(BrowserChoice.parse(#"{"version":1,"source":"server","install":"system"}"#)?.isSystem == true)
        #expect(BrowserChoice.parse(#"{"version":1,"source":"server","install":"chrome","profile":"../x"}"#)?.profile == nil)
        #expect(BrowserChoice.parse(#"{"version":1,"source":"elsewhere","install":"chrome"}"#) == nil)
        #expect(BrowserChoice.parse(#"{"version":1,"source":"server","install":"--app"}"#) == nil)
    }

    @Test func openResult() {
        #expect(BrowserOpenResult.parse(#"{"version":1,"opened":"chosen","install":"chrome","app":true}"#)?.opened == .chosen)
        #expect(BrowserOpenResult.parse("{\n  \"version\": 1,\n  \"opened\": \"fallback\",\n  \"reason\": \"profile-missing\"\n}\n")
                == BrowserOpenResult(opened: .fallback, reason: "profile-missing"))
        #expect(BrowserOpenResult.parse(#"{"version":1,"opened":"maybe"}"#) == nil)
        #expect(BrowserOpenResult.parse("") == nil)
        #expect(BrowserOpenResult.describe(reason: "profile-missing") == "the chosen profile is not there any more")
    }

    @Test func helpDetection() {
        #expect(BrowserController.helpHasBrowserOpen(
            "Usage:\n  varlatch browser open (--server <url> | --default | --system) (<url> | --url-stdin) [--json]\n"))
        #expect(!BrowserController.helpHasBrowserOpen("Usage: varlatch <command> [options]\n  varlatch login --url-stdin\n"))
        #expect(!BrowserController.helpHasBrowserOpen("varlatch: browser: not a command\n"))
    }
}

struct BrowserStoringTests {
    let server = BrowserTarget.server("https://vl.example.com")
    let chrome1 = ProfilePair(install: "chrome", directory: "Profile 1")

    @Test func serverChoice() {
        let own = BrowserChoice(source: .server, install: "chrome", profile: "Profile 2", app: true)
        #expect(BrowserStoring.arguments(for: .inherit, target: server, own: own)
                == ["browser", "unset", "--server", "https://vl.example.com"])
        #expect(BrowserStoring.arguments(for: .system, target: server, own: own)
                == ["browser", "set", "--server", "https://vl.example.com", "system"])
        // Another profile keeps the server's own app window setting.
        #expect(BrowserStoring.arguments(for: .profile(chrome1), target: server, own: own)
                == ["browser", "set", "--server", "https://vl.example.com", "chrome", "--profile", "Profile 1", "--app"])
        // An installation without a profile: no --profile at all.
        #expect(BrowserStoring.arguments(for: .profile(ProfilePair(install: "brave", directory: "")), target: server, own: own)
                == ["browser", "set", "--server", "https://vl.example.com", "brave", "--app"])
        // A server that was inheriting has no flag of its own.
        #expect(BrowserStoring.arguments(for: .profile(chrome1), target: server, own: nil)
                == ["browser", "set", "--server", "https://vl.example.com", "chrome", "--profile", "Profile 1"])
        // From "system" (which has no app window) to a profile: no --app.
        let system = BrowserChoice(source: .server, install: "system")
        #expect(BrowserStoring.arguments(for: .profile(chrome1), target: server, own: system)?.contains("--app") == false)
    }

    @Test func defaultChoice() {
        #expect(BrowserStoring.arguments(for: .inherit, target: .default, own: nil) == nil)
        // No default choice is the system's default browser.
        #expect(BrowserStoring.arguments(for: .system, target: .default, own: nil) == ["browser", "unset", "--default"])
        #expect(BrowserStoring.arguments(for: .profile(chrome1), target: .default,
                                         own: BrowserChoice(source: .default, install: "edge", app: true))
                == ["browser", "set", "--default", "chrome", "--profile", "Profile 1", "--app"])
    }

    @Test func appWindowSwitch() {
        let own = BrowserChoice(source: .server, install: "chrome", profile: "Profile 1")
        #expect(BrowserStoring.appArguments(true, target: server, own: own)
                == ["browser", "set", "--server", "https://vl.example.com", "chrome", "--profile", "Profile 1", "--app"])
        #expect(BrowserStoring.appArguments(false, target: .default, own: BrowserChoice(source: .default, install: "brave", app: true))
                == ["browser", "set", "--default", "brave"])
        // Not for "Inherit default" or "System default".
        #expect(BrowserStoring.appArguments(true, target: server, own: nil) == nil)
        #expect(BrowserStoring.appArguments(true, target: server, own: BrowserChoice(source: .server, install: "system")) == nil)
    }

    @Test func refusesValuesTheCLIWouldNotStore() {
        #expect(BrowserStoring.arguments(for: .profile(ProfilePair(install: "--app", directory: "")), target: server, own: nil) == nil)
        #expect(BrowserStoring.arguments(for: .profile(ProfilePair(install: "chrome", directory: "../Default")), target: server,
                                         own: nil) == nil)
    }
}

struct BrowserStateTests {
    let list = BrowserList.parse(listJSON)!
    let a = "https://a.example.com"
    let b = "https://b.example.com"
    let c = "https://c.example.com"

    var state: BrowserState {
        BrowserState(installations: list,
                     defaultShown: BrowserChoice(source: .default, install: "chrome", profile: "Profile 1", app: true),
                     servers: [
                         a: BrowserChoice(source: .server, install: "chrome", profile: "Profile 2"),
                         b: BrowserChoice(source: .default, install: "chrome", profile: "Profile 1", app: true),
                         c: BrowserChoice(source: .server, install: "brave"),
                     ])
    }

    @Test func resolvedAndOwn() {
        #expect(state.ownChoice(a)?.profile == "Profile 2")
        #expect(state.ownChoice(b) == nil)
        #expect(state.resolved(.server(b)).app)
        #expect(state.resolved(.server("https://unknown.example.com")) == state.defaultChoice)
        #expect(BrowserState().resolved(.default) == .system)
        #expect(state.tooltip(.server(b)) == "Opens in Chrome · example.com · you@example.com, in an app window (the default). Click to change.")
        #expect(state.tooltip(.server(c)) == "Opens in Brave · last used profile. Click to change.")
    }

    @Test func inUseIsDeduplicatedOnThePair() {
        let more = BrowserState(installations: list, defaultShown: state.defaultShown,
                                servers: state.servers.merging(["https://d.example.com": BrowserChoice(source: .server, install: "chrome",
                                                                                                         profile: "Profile 1")]) { $1 })
        #expect(more.inUse(servers: [a, b, c, "https://d.example.com"]) == [
            ProfilePair(install: "chrome", directory: "Profile 1"),
            ProfilePair(install: "chrome", directory: "Profile 2"),
            ProfilePair(install: "brave", directory: ""),
        ])
    }

    @Test func rows() {
        #expect(state.row(ProfilePair(install: "chrome", directory: "Profile 1")).title == "example.com")
        #expect(state.row(ProfilePair(install: "chrome", directory: "Profile 1")).detail == "Chrome · you@example.com · Profile 1")
        #expect(state.row(ProfilePair(install: "chrome", directory: "Default")).detail == "Chrome · Default")
        #expect(state.row(ProfilePair(install: "brave", directory: "")).detail == "brave · last used profile")
        #expect(state.row(ProfilePair(install: "chrome", directory: "Profile 9")).detail == "Chrome · Profile 9 (not found here)")
    }

    @Test func fullListFilterAndHidden() {
        let hidden: Set = [ProfilePair(install: "chrome", directory: "Profile 2")]
        let all = state.fullRows(filter: "", hidden: hidden, showHidden: false)
        #expect(all.map(\.pair.directory) == ["Default", "Profile 1", "", ""])
        #expect(state.fullRows(filter: "", hidden: hidden, showHidden: true).first { $0.pair.directory == "Profile 2" }?.hidden == true)
        // Case-insensitive substring of the row's text or the ID.
        #expect(state.fullRows(filter: "OPS@", hidden: [], showHidden: false).map(\.pair.directory) == ["Profile 2"])
        #expect(state.fullRows(filter: "ops@", hidden: hidden, showHidden: false).isEmpty)
        #expect(state.fullRows(filter: "brave", hidden: [], showHidden: false).map(\.pair) == [ProfilePair(install: "brave", directory: "")])
        #expect(state.fullRows(filter: "last used", hidden: [], showHidden: false).count == 2)
        #expect(state.hiddenCount(hidden) == 1)
    }

    @Test func avatars() {
        #expect(state.avatar(for: nil) == .system)
        #expect(state.avatar(for: BrowserChoice.system) == .system)
        #expect(state.avatar(for: state.servers[c]) == .installation("B"))
        #expect(state.avatar(for: ProfilePair(install: "chrome", directory: "Default"))
                == .profile(picture: nil, letter: "P", color: "#1a73e8"))
        if case .profile(let picture, let letter, let color) = state.avatar(for: ProfilePair(install: "chrome", directory: "Profile 1")) {
            #expect(picture?.hasSuffix("Google Profile Picture.png") == true)
            #expect(letter == "E")
            #expect(color == Avatar.neutral)
        } else {
            Issue.record("not a profile avatar")
        }
        // The account's letter when the local name is empty.
        let unnamed = BrowserState(installations: [BrowserInstallation(install: "edge", profiles: [
            BrowserProfile(directory: "Default", localName: "", account: "zed@example.com"),
        ])])
        #expect(unnamed.avatar(for: ProfilePair(install: "edge", directory: "Default")) == .profile(picture: nil, letter: "Z", color: Avatar.neutral))
    }

    @Test func letterContrast() {
        #expect(Avatar.letterIsWhite(on: "#000000"))
        #expect(!Avatar.letterIsWhite(on: "#ffffff"))
        #expect(Avatar.letterIsWhite(on: "#202124"))
        // Contrast 4.5 with white, 4.7 with black.
        #expect(!Avatar.letterIsWhite(on: "#1a73e8"))
        #expect(!Avatar.letterIsWhite(on: "#ffeb3b"))
        #expect(!Avatar.letterIsWhite(on: Avatar.neutral))
        #expect(Avatar.letter(of: "émile") == "É")
        #expect(Avatar.letter(of: "") == "?")
    }
}

struct HiddenProfilesTests {
    let p1 = ProfilePair(install: "chrome", directory: "Profile 1")
    let p2 = ProfilePair(install: "chrome", directory: "Profile 2")
    let e1 = ProfilePair(install: "edge", directory: "Default")

    @Test func dropsOnlyAfterAListThatHasTheInstallationWithOtherProfiles() {
        var hidden = HiddenProfiles([p1, p2, e1])
        // Chrome lists Profile 1 only: Profile 2 is gone. Edge is not listed: kept.
        hidden.prune(after: [BrowserInstallation(install: "chrome", profiles: [BrowserProfile(directory: "Profile 1")])])
        #expect(hidden.pairs == [p1, e1])
        // An empty profile list changes nothing.
        hidden.prune(after: [BrowserInstallation(install: "chrome", profiles: []),
                             BrowserInstallation(install: "edge", profiles: [])])
        #expect(hidden.pairs == [p1, e1])
        hidden.prune(after: [])
        #expect(hidden.pairs == [p1, e1])
    }

    @Test func storedAsPairsOnly() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vl-hidden-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("hidden-profiles.json")
        var hidden = HiddenProfiles()
        hidden.hide(p2)
        hidden.hide(p1)
        hidden.hide(ProfilePair(install: "chrome", directory: ""))
        hidden.hide(ProfilePair(install: "chrome", directory: "/etc"))
        hidden.save(to: url)
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text == #"[{"directory":"Profile 1","install":"chrome"},{"directory":"Profile 2","install":"chrome"}]"#)
        #expect(HiddenProfiles.load(from: url) == hidden)
        try #"[{"install":"chrome","directory":"Profile 1"},{"install":"X","directory":"Default"},{"install":"edge"}]"#
            .write(to: url, atomically: true, encoding: .utf8)
        #expect(HiddenProfiles.load(from: url).pairs.isEmpty)  // not a list of pairs: nothing hidden
        try #"[{"install":"chrome","directory":"Profile 1"},{"install":"X","directory":"Default"}]"#
            .write(to: url, atomically: true, encoding: .utf8)
        #expect(HiddenProfiles.load(from: url).pairs == [p1])
    }
}

struct AvatarFileTests {
    let dir: URL

    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("vl-avatar-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("Profile 1"), withIntermediateDirectories: true)
    }

    func path(_ name: String = AvatarFile.name, in profile: String = "Profile 1") -> String {
        dir.appendingPathComponent(profile).appendingPathComponent(name).path
    }

    @Test func loadsARegularFile() throws {
        let bytes = Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 1, 2, 3])
        try bytes.write(to: URL(fileURLWithPath: path()))
        #expect(AvatarFile.load(path()) == bytes)
        try? FileManager.default.removeItem(at: dir)
    }

    @Test func loadsEdgesPicture() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let bytes = Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 4, 5])
        try bytes.write(to: URL(fileURLWithPath: path("Edge Profile Picture.png")))
        #expect(AvatarFile.load(path("Edge Profile Picture.png")) == bytes)
    }

    @Test func refusesEverythingElse() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        // Another name.
        try Data([1]).write(to: URL(fileURLWithPath: path("other.png")))
        #expect(AvatarFile.load(path("other.png")) == nil)
        // A symlink with the right name.
        let target = path("other.png")
        try FileManager.default.createSymbolicLink(atPath: path(), withDestinationPath: target)
        #expect(AvatarFile.load(path()) == nil)
        try FileManager.default.removeItem(atPath: path())
        // Over 1 MiB.
        try Data(count: AvatarFile.maxBytes + 1).write(to: URL(fileURLWithPath: path()))
        #expect(AvatarFile.load(path()) == nil)
        try FileManager.default.removeItem(atPath: path())
        // Exactly 1 MiB is fine; empty is not.
        try Data(count: AvatarFile.maxBytes).write(to: URL(fileURLWithPath: path()))
        #expect(AvatarFile.load(path())?.count == AvatarFile.maxBytes)
        try Data().write(to: URL(fileURLWithPath: path()))
        #expect(AvatarFile.load(path()) == nil)
        try FileManager.default.removeItem(atPath: path())
        // A directory with that name; a missing file; a relative path.
        try FileManager.default.createDirectory(atPath: path(), withIntermediateDirectories: false)
        #expect(AvatarFile.load(path()) == nil)
        #expect(AvatarFile.load(path(in: "Profile 2")) == nil)
        #expect(AvatarFile.load("Profile 1/" + AvatarFile.name) == nil)
    }
}

@MainActor
struct BrowserControllerTests {
    let fake = FakeCLI()
    let a = "https://a.example.com"

    final class Box {
        var opened: [URL] = []
        var notices: [(String, Bool)] = []
    }

    func controller(state dir: URL? = nil,
                    openError: @escaping @Sendable (String) -> Int32 = { _ in ENOENT }) -> (BrowserController, Box) {
        let box = Box()
        let fake = self.fake
        let c = BrowserController(stateDirectory: dir, cli: { (FakeCLI.path, fake.environment) },
                                  openError: openError, systemOpener: { box.opened.append($0) })
        c.onNotice = { box.notices.append(($0, $1)) }
        return (c, box)
    }

    @Test func aCLIWithoutBrowserOpensAsBefore() async {
        fake.set(["FAKE_NO_BROWSER": "1"])
        let (c, box) = controller()
        await c.checkCapability(version: Version(0, 57, 0))
        #expect(!c.capable)
        await c.refresh(servers: [a])
        #expect(c.state == BrowserState())
        #expect(await c.open(a, in: .server(a)) == .systemOpener)
        #expect(box.opened == [URL(string: a)!])
        await c.choose(.system, for: .server(a))
        #expect(box.notices.map(\.0) == ["Choosing a browser needs a newer Varlatch CLI."])
        #expect(fake.calls == ["cli help browser"])
    }

    @Test func noCLIVersionHidesTheChoice() async {
        let (c, box) = controller()
        await c.checkCapability(version: nil)
        #expect(!c.capable)
        #expect(await c.open("https://github.com/varlatch/varlatch/releases/tag/v1.0.0", in: .default) == .systemOpener)
        #expect(box.opened.count == 1)
        #expect(fake.calls.isEmpty)
    }

    @Test func asksOncePerVersion() async {
        let (c, _) = controller()
        await c.checkCapability(version: Version(0, 58, 0))
        await c.checkCapability(version: Version(0, 58, 0))
        #expect(c.capable)
        #expect(fake.calls == ["cli help browser"])
        fake.set(["FAKE_NO_BROWSER": "1"])
        await c.checkCapability(version: Version(0, 57, 0))
        #expect(!c.capable)
        await c.checkCapability(version: Version(0, 58, 0))
        #expect(c.capable)
        #expect(fake.calls == ["cli help browser", "cli help browser"])
    }

    @Test func asksOnceEvenWhenAskedTwiceAtOnce() async {
        let (c, _) = controller()
        async let first: Void = c.checkCapability(version: Version(0, 58, 0))
        async let second: Void = c.checkCapability(version: Version(0, 58, 0))
        _ = await (first, second)
        #expect(c.capable)
        #expect(fake.calls == ["cli help browser"])
    }

    @Test func readsTheChoices() async {
        fake.setBrowserList(listJSON)
        let (c, _) = controller()
        await c.checkCapability(version: Version(0, 58, 0))
        await c.choose(.profile(ProfilePair(install: "chrome", directory: "Profile 2")), for: .server(a))
        await c.refresh(servers: [a, "https://b.example.com"])
        #expect(c.state.installations.count == 2)
        #expect(c.state.ownChoice(a) == BrowserChoice(source: .server, install: "chrome", profile: "Profile 2"))
        #expect(c.state.resolved(.server("https://b.example.com")) == .system)
        #expect(c.state.defaultChoice == nil)
        #expect(fake.calls.contains("cli browser list --json"))
        #expect(fake.calls.contains("cli browser show --default --json"))
        #expect(fake.calls.contains("cli browser show --server https://b.example.com --json"))
    }

    @Test func storesWithSetAndUnset() async {
        fake.setBrowserList(listJSON)
        let (c, box) = controller()
        await c.checkCapability(version: Version(0, 58, 0))
        await c.refresh(servers: [a])
        let p1 = ProfilePair(install: "chrome", directory: "Profile 1")
        let p2 = ProfilePair(install: "chrome", directory: "Profile 2")
        await c.choose(.profile(p1), for: .server(a))
        await c.setApp(true, for: .server(a))
        await c.choose(.profile(p2), for: .server(a))  // keeps the app window
        await c.choose(.profile(ProfilePair(install: "brave", directory: "")), for: .server(a))
        await c.choose(.system, for: .server(a))
        await c.setApp(true, for: .server(a))  // nothing for "system"
        await c.choose(.inherit, for: .server(a))
        await c.choose(.profile(p1), for: .default)
        await c.choose(.system, for: .default)
        let stores = fake.calls.filter { $0.hasPrefix("cli browser set") || $0.hasPrefix("cli browser unset") }
        #expect(stores == [
            "cli browser set --server \(a) chrome --profile Profile 1",
            "cli browser set --server \(a) chrome --profile Profile 1 --app",
            "cli browser set --server \(a) chrome --profile Profile 2 --app",
            "cli browser set --server \(a) brave --app",
            "cli browser set --server \(a) system",
            "cli browser unset --server \(a)",
            "cli browser set --default chrome --profile Profile 1",
            "cli browser unset --default",
        ])
        #expect(box.notices.isEmpty)
        #expect(c.state.defaultChoice == nil)
    }

    @Test func aRefusedChangeIsReported() async {
        fake.set(["FAKE_SET_FAIL": "1"])
        let (c, box) = controller()
        await c.checkCapability(version: Version(0, 58, 0))
        await c.choose(.system, for: .server(a))
        #expect(box.notices.count == 1)
        #expect(box.notices[0].0.hasPrefix("Could not change the browser: varlatch browser set: not inside agent-safe run"))
        #expect(box.notices[0].1)
    }

    @Test func theLinkGoesOnStandardInputOnly() async throws {
        let (c, box) = controller()
        await c.checkCapability(version: Version(0, 58, 0))
        let nonce = "AbCdEfGhIjKlMnOpQrStUvWxYz012345"
        let link = "\(a)/enroll?callback=http%3A%2F%2F127.0.0.1%3A49152%2F\(nonce)#frag"
        #expect(await c.open(link, in: .server(a)) == .opened)
        #expect(await c.open(link, in: .system) == .opened)
        #expect(await c.open("https://github.com/varlatch/varlatch/releases/tag/v1.0.0", in: .default) == .opened)
        let opens = fake.calls.filter { $0.hasPrefix("cli browser open") }
        #expect(opens == [
            "cli browser open --server \(a) --url-stdin --json",
            "cli browser open --system --url-stdin --json",
            "cli browser open --default --url-stdin --json",
        ])
        #expect(!fake.calls.joined(separator: "\n").contains(nonce))
        #expect(box.opened.isEmpty)
        #expect(box.notices.isEmpty)
        #expect(fake.openedStdin == "https://github.com/varlatch/varlatch/releases/tag/v1.0.0\n")
        _ = await c.open(link, in: .server(a))
        #expect(fake.openedStdin == link + "\n")
    }

    /// macOS 27 refuses the data folders of Chrome, Edge and Brave: the CLI
    /// lists nothing, and the panel has to say why.
    @Test func browsersMacOSBlocks() async {
        fake.setBrowserList(#"{"version":1,"installations":[]}"#)
        let refused: @Sendable (String) -> Int32 = { $0.hasSuffix("/Google/Chrome/Local State") ? EPERM : ENOENT }
        let (c, box) = controller(openError: refused)
        await c.checkCapability(version: Version(0, 65, 0))
        await c.choose(.profile(ProfilePair(install: "chrome", directory: "Default")), for: .server(a))
        await c.refresh(servers: [a])
        #expect(c.state.blocked == ["chrome"])
        fake.setOpenResult(#"{"version":1,"opened":"fallback","reason":"install-missing"}"#)
        #expect(await c.open(a, in: .server(a)) == .fallback(reason: "install-missing"))
        #expect(box.notices.last?.0 == "Opened in the default browser instead. " + BrowserAccess.text(blocked: ["chrome"]))
        // Allowed since: listed again, so not blocked.
        fake.setBrowserList(listJSON)
        await c.refresh(servers: [a])
        #expect(c.state.blocked.isEmpty)
        #expect(c.state.installations.first?.profiles.count == 3)
    }

    @Test func onlyMacOSRefusalsCountAsBlocked() throws {
        let error: (String) -> Int32 = { path in
            if path == "/Users/u/Library/Application Support/Google/Chrome/Local State" { return EPERM }
            if path == "/Users/u/Library/Application Support/Microsoft Edge/Local State" { return EACCES }
            if path == "/Users/u/Library/Application Support/BraveSoftware/Brave-Browser/Local State" { return EPERM }
            return ENOENT
        }
        #expect(BrowserAccess.blocked(home: "/Users/u", listed: [], openError: error) == ["chrome", "brave"])
        #expect(BrowserAccess.blocked(home: "/Users/u", listed: ["chrome"], openError: error) == ["brave"])
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        #expect(BrowserAccess.openError(dir.path) == ENOENT)
        try Data("x".utf8).write(to: dir)
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(BrowserAccess.openError(dir.path) == 0)
    }

    @Test func fallbacks() async {
        let (c, box) = controller()
        await c.checkCapability(version: Version(0, 58, 0))
        fake.setOpenResult(#"{"version":1,"opened":"fallback","reason":"profile-missing"}"#)
        #expect(await c.open(a, in: .server(a)) == .fallback(reason: "profile-missing"))
        #expect(box.notices.last?.0 == "Opened in the default browser instead: the chosen profile is not there any more. "
                + "Choose again from the server's picture in the Varlatch panel.")
        #expect(box.notices.last?.1 == false)
        fake.setOpenResult(#"{"version":1,"opened":"none","reason":"system-opener-failed"}"#)
        #expect(await c.open(a, in: .server(a)) == .failed)
        #expect(box.notices.last?.1 == true)
        #expect(box.opened.isEmpty)
        // No answer: the system's opener, as before.
        fake.setOpenResult("varlatch: something else")
        #expect(await c.open(a, in: .server(a)) == .systemOpener)
        #expect(box.opened == [URL(string: a)!])
        // Not a web link: nothing at all.
        #expect(await c.open("file:///etc/passwd", in: .default) == .refused)
        #expect(box.opened.count == 1)
    }

    @Test func hiddenPairsFollowOnlyASucceededList() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vl-state-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        fake.setBrowserList(listJSON)
        let (c, _) = controller(state: dir)
        await c.checkCapability(version: Version(0, 58, 0))
        let gone = ProfilePair(install: "chrome", directory: "Profile 7")
        let edge = ProfilePair(install: "edge", directory: "Default")
        let p1 = ProfilePair(install: "chrome", directory: "Profile 1")
        c.hide(gone)
        c.hide(edge)
        c.hide(p1)
        // A failed list changes nothing, and shows no profiles.
        fake.set(["FAKE_LIST_RC": "1"])
        await c.refresh(servers: [])
        #expect(c.hidden.pairs == [gone, edge, p1])
        #expect(c.state.installations.isEmpty)
        fake.set([:])
        await c.refresh(servers: [])
        #expect(c.hidden.pairs == [edge, p1])
        // Kept in the app's own state, as pairs.
        let (again, _) = controller(state: dir)
        #expect(again.hidden.pairs == [edge, p1])
        c.unhide(p1)
        #expect(controller(state: dir).0.hidden.pairs == [edge])
    }
}
