import AppKit
import SwiftUI
import VarlatchKit

// Which browser profile opens links (Varlatch ADR-0073, Amendment 2): an
// avatar on each server row and in the header (the default), and a picker
// under it. Local names and accounts are plain text; nothing here is logged.

/// A choice's avatar: the profile's picture when it passes the load check,
/// else a circle in its colour with its first letter; a browser glyph for
/// the system's default browser, with the installation's first letter for
/// an installation without a profile. `appMark`: opens in an app window.
@MainActor
struct AvatarView: View {
    let avatar: Avatar
    var size: CGFloat = 20
    var appMark = false
    @State private var picture: NSImage?

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            base
                .frame(width: size, height: size)
            if appMark {
                Image(systemName: "macwindow")
                    .font(.system(size: size * 0.36, weight: .bold))
                    .foregroundStyle(.primary)
                    .padding(1.5)
                    .background(Circle().fill(Color(nsColor: .windowBackgroundColor)))
                    .offset(x: size * 0.18, y: size * 0.18)
                    .accessibilityHidden(true)
            }
        }
        .frame(width: size, height: size)
        .task(id: picturePath) { await loadPicture() }
    }

    private var picturePath: String? {
        if case .profile(let path?, _, _) = avatar { return path }
        return nil
    }

    @ViewBuilder
    private var base: some View {
        switch avatar {
        case .system:
            ZStack {
                Circle().fill(Color.secondary.opacity(0.18))
                Image(systemName: "globe")
                    .font(.system(size: size * 0.6))
                    .foregroundStyle(.secondary)
            }
        case .installation(let letter):
            ZStack {
                Circle().fill(Color.secondary.opacity(0.18))
                Image(systemName: "globe")
                    .font(.system(size: size * 0.8))
                    .foregroundStyle(.secondary.opacity(0.35))
                Text(verbatim: letter)
                    .font(.system(size: size * 0.5, weight: .bold))
                    .foregroundStyle(.primary)
            }
        case .profile(_, let letter, let color):
            if let picture {
                Image(nsImage: picture)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
                    .clipShape(Circle())
            } else {
                ZStack {
                    Circle().fill(Self.color(color))
                    Text(verbatim: letter)
                        .font(.system(size: size * 0.5, weight: .semibold))
                        .foregroundColor(Avatar.letterIsWhite(on: color) ? .white : .black)
                }
            }
        }
    }

    /// The load check runs right before each load; the bytes are decoded in
    /// memory only, and nothing about them is logged.
    private func loadPicture() async {
        guard let path = picturePath else {
            picture = nil
            return
        }
        let data = await Task.detached(priority: .utility) { AvatarFile.load(path) }.value
        guard !Task.isCancelled else { return }
        if let data, let image = NSImage(data: data), image.isValid, image.size.width > 0 {
            picture = image
        } else {
            picture = nil
        }
    }

    static func color(_ hex: String) -> Color {
        guard let c = Avatar.rgb(hex) else { return Color.gray }
        return Color(.sRGB, red: c.r, green: c.g, blue: c.b, opacity: 1)
    }
}

/// The avatar of the choice a server's links open in (or the default's),
/// which opens the picker.
@MainActor
struct BrowserChoiceButton: View {
    let target: BrowserTarget
    @Binding var picker: BrowserTarget?
    @EnvironmentObject private var browser: BrowserController

    var body: some View {
        let state = browser.state
        let choice: BrowserChoice? = target == .default ? state.defaultChoice : state.resolved(target)
        Button {
            picker = picker == target ? nil : target
        } label: {
            AvatarView(avatar: state.avatar(for: choice), size: 18, appMark: choice?.app == true)
                .padding(2)
                .background(Circle().strokeBorder(Color.accentColor, lineWidth: picker == target ? 1.5 : 0))
        }
        .buttonStyle(.plain)
        .help(state.tooltip(target))
        .accessibilityLabel(state.tooltip(target))
    }
}

/// The picker for a server or the default: "Inherit default" (a server
/// only), "System default", the choices in use, then "All profiles…" with
/// a filter, Hide, and Show hidden; the app window switch at the bottom
/// when the edited choice has an installation.
@MainActor
struct BrowserPickerView: View {
    let target: BrowserTarget
    /// Every server listed in the panel, for the choices in use.
    let servers: [String]
    let close: () -> Void
    @EnvironmentObject private var browser: BrowserController
    /// Whether "All profiles…" is open, once clicked. Until then it is open
    /// when no profile is in use yet: there is nothing else to pick from.
    @State private var showAllClicked: Bool?
    @State private var filter = ""
    @State private var showHidden = false

    var body: some View {
        let state = browser.state
        let own = state.own(target)
        let inUse = state.inUse(servers: servers)
        let showAll = showAllClicked ?? inUse.isEmpty
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(target == .default
                     ? "Release notes, and servers without a choice of their own, open in:"
                     : "This server's links open in:")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if browser.storing { ProgressView().controlSize(.mini) }
                Button("Done", action: close)
                    .buttonStyle(.borderless)
                    .controlSize(.small)
            }
            .padding(.bottom, 4)
            if case .server = target {
                PickerRow(avatar: state.avatar(for: state.defaultChoice), title: "Inherit default",
                          detail: state.text(for: state.defaultChoice), current: own == nil) {
                    pick(.inherit)
                }
            }
            PickerRow(avatar: .system, title: "System default", detail: "The system's default browser",
                      current: target == .default ? own == nil : own?.isSystem == true) {
                pick(.system)
            }
            ForEach(inUse, id: \.self) { pair in
                let row = state.row(pair)
                PickerRow(avatar: state.avatar(for: pair), title: row.title, detail: row.detail,
                          current: own?.pair == pair) {
                    pick(.profile(pair))
                }
            }
            if !state.installations.isEmpty {
                Button {
                    showAllClicked = !showAll
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: showAll ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .frame(width: 18)
                        Text("All profiles…").font(.system(size: 12))
                        Spacer()
                    }
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if showAll { allProfiles(state: state, own: own) }
            }
            if !state.blocked.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(BrowserAccess.text(blocked: state.blocked))
                        .font(.system(size: 11))
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Open System Settings") { NSWorkspace.shared.open(BrowserAccess.settingsURL) }
                        .controlSize(.small)
                }
                .padding(.vertical, 6)
            }
            if let own, !own.isSystem {
                Divider().padding(.vertical, 4)
                Toggle("Open in an app window", isOn: Binding(
                    get: { own.app },
                    set: { on in Task { await browser.setApp(on, for: target) } }))
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .font(.system(size: 12))
                    .disabled(browser.storing)
                    .help(target == .default
                          ? "The pages of servers that follow the default open in a window without tabs. Release notes still open as a tab."
                          : "This server's own pages (the dashboard and the sign-in page) open in a window without tabs")
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))
        .disabled(browser.storing)
        .onExitCommand(perform: close)
    }

    @ViewBuilder
    private func allProfiles(state: BrowserState, own: BrowserChoice?) -> some View {
        let rows = state.fullRows(filter: filter, hidden: browser.hidden.pairs, showHidden: showHidden)
        let hiddenCount = state.hiddenCount(browser.hidden.pairs)
        VStack(alignment: .leading, spacing: 4) {
            TextField("Filter by browser, name, account or directory", text: $filter)
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
                .disableAutocorrection(true)
            if rows.isEmpty {
                Text("No profile matches.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            } else {
                GrowingScrollView(maxHeight: 264) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(rows) { row in
                            PickerRow(avatar: state.avatar(for: row.pair), title: row.title, detail: row.detail,
                                      current: own?.pair == row.pair, dimmed: row.hidden,
                                      action: row.pair.directory.isEmpty ? nil : (row.hidden ? "Unhide" : "Hide"),
                                      onAction: {
                                          if row.hidden { browser.unhide(row.pair) } else { browser.hide(row.pair) }
                                      }) {
                                pick(.profile(row.pair))
                            }
                        }
                    }
                }
            }
            if hiddenCount > 0 {
                Toggle("Show hidden (\(hiddenCount))", isOn: $showHidden)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .font(.system(size: 11))
            }
        }
        .padding(.leading, 4)
    }

    private func pick(_ pick: BrowserPick) {
        let browser = self.browser
        let target = self.target
        Task {
            await browser.choose(pick, for: target)
            close()
        }
    }
}

/// One row of the picker: an avatar, a title and a detail line (plain
/// text), a mark on the current choice, and an optional Hide or Unhide.
@MainActor
private struct PickerRow: View {
    let avatar: Avatar
    let title: String
    let detail: String
    var current = false
    var dimmed = false
    var action: String?
    var onAction: () -> Void = {}
    let picked: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: picked) {
                HStack(spacing: 8) {
                    AvatarView(avatar: avatar, size: 18)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: title)
                            .font(.system(size: 12, weight: current ? .semibold : .regular))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if !detail.isEmpty {
                            Text(verbatim: detail)
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    Spacer(minLength: 4)
                    if current {
                        Image(systemName: "checkmark")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                            .accessibilityLabel("Current choice")
                    }
                }
                .padding(.vertical, 3)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if let action {
                Button(action, action: onAction)
                    .buttonStyle(.borderless)
                    .controlSize(.mini)
                    .font(.system(size: 10))
            }
        }
        .opacity(dimmed ? 0.55 : 1)
        .help(detail.isEmpty ? title : title + " · " + detail)
    }
}
