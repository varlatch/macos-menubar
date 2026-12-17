import Foundation
import Testing
@testable import VarlatchKit

struct AppInstallTests {
    private func kind(_ path: String, existing: Set<String> = []) -> AppInstall {
        AppInstall.kind(ofBundlePath: path, home: "/Users/me") { existing.contains($0) }
    }

    @Test func whereTheAppRunsFrom() {
        #expect(kind("/Applications/Varlatch.app") == .download)
        #expect(kind("/Users/me/Applications/Varlatch.app") == .download)
        // Homebrew's record of the cask, on Apple Silicon and on Intel.
        #expect(kind("/Applications/Varlatch.app", existing: ["/opt/homebrew/Caskroom/varlatch-menubar"]) == .homebrewCask)
        #expect(kind("/Applications/Varlatch.app", existing: ["/usr/local/Caskroom/varlatch-menubar"]) == .homebrewCask)
        #expect(kind("/Volumes/Varlatch/Varlatch.app") == .notMoved)
        #expect(kind("/private/var/folders/ab/cd/T/AppTranslocation/1B2C/d/Varlatch.app") == .notMoved)
        #expect(kind("/Users/me/src/macos-menubar/build/Varlatch.app") == .other)
        // Another account's folder is not this one's.
        #expect(kind("/Users/me/src/Applications/Varlatch.app") == .other)
    }

    /// The LaunchAgent as 0.5.0 wrote it.
    private func plist(opening app: String) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: [
            "Label": "com.varlatch.menubar.login",
            "ProgramArguments": ["/usr/bin/open", "-a", app],
            "RunAtLoad": true,
        ] as [String: Any], format: .xml, options: 0)
    }

    @Test func formulaLeftoversAreFoundAndNothingElse() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("vl-home-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let agent = home.appendingPathComponent("Library/LaunchAgents/com.varlatch.menubar.login.plist")
        let link = home.appendingPathComponent("Applications/Varlatch.app")
        for url in [agent, link] {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        #expect(FormulaLeftovers.agent(home: home.path) == nil)
        #expect(FormulaLeftovers.link(home: home.path) == nil)

        // A real app there, an agent or a link that leads elsewhere: not ours to remove.
        try FileManager.default.createDirectory(at: link, withIntermediateDirectories: true)
        try plist(opening: "/Applications/Other.app").write(to: agent)
        #expect(FormulaLeftovers.agent(home: home.path) == nil)
        #expect(FormulaLeftovers.link(home: home.path) == nil)
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "/Applications/Varlatch.app")
        #expect(FormulaLeftovers.link(home: home.path) == nil)
        try FileManager.default.removeItem(at: link)

        // What the formula's instructions made, also once the formula is gone and the link dangles.
        let copy = "/nowhere/opt/varlatch-menubar/Varlatch.app"
        try plist(opening: copy).write(to: agent)
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: copy)
        #expect(FormulaLeftovers.agent(home: home.path) == agent)
        #expect(FormulaLeftovers.link(home: home.path) == link)
        #expect(FormulaLeftovers.isFormulaCopy(copy))
        #expect(FormulaLeftovers.isFormulaCopy("/opt/homebrew/Cellar/varlatch-menubar/0.5.0/Varlatch.app"))
        #expect(!FormulaLeftovers.isFormulaCopy("/Applications/Varlatch.app"))
    }
}
