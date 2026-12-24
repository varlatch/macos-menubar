import SwiftUI
import VarlatchKit

/// The panel under the menu bar icon: one row per session with a live
/// countdown and its actions, or what stands in the way. The only network
/// requests are the ones these buttons start.
@MainActor
struct PanelView: View {
    @EnvironmentObject private var store: SessionStore
    @EnvironmentObject private var signIn: SignInController
    @EnvironmentObject private var controller: AppController
    @EnvironmentObject private var browser: BrowserController
    /// The address form is open after choosing Add Server.
    @State private var connecting = false
    /// The browser picker shown: under a server's row, or the default's
    /// under the header.
    @State private var picker: BrowserTarget?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            GrowingScrollView(maxHeight: Self.maxContentHeight) {
                VStack(alignment: .leading, spacing: 0) {
                    if browser.capable, picker == .default {
                        BrowserPickerView(target: .default, servers: store.servers.map(\.server)) { picker = nil }
                            .padding(.horizontal, 10)
                            .padding(.top, 8)
                    }
                    // Countdowns move on their own between reads.
                    TimelineView(.periodic(from: .now, by: 10)) { context in
                        VStack(alignment: .leading, spacing: 0) {
                            if let error = store.verifyError {
                                Text(error)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.red)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .padding(.horizontal, 14)
                                    .padding(.top, 6)
                            }
                            if signIn.state != .idle {
                                PendingSignInView(now: context.date)
                                    .padding(.horizontal, 10)
                                    .padding(.top, 8)
                                    .padding(.bottom, 4)
                            }
                            content(now: context.date)
                            if let update = controller.installedUpdate, let running = controller.runningApp {
                                Divider().padding(.horizontal, 14).padding(.vertical, 4)
                                AppUpdateView(title: AppUpdate.title(running: running, installed: update))
                            }
                            if controller.loginItem.install == .notMoved {
                                Divider().padding(.horizontal, 14).padding(.vertical, 4)
                                MoveAppView()
                            }
                            if let version = controller.availableAppRelease {
                                Divider().padding(.horizontal, 14).padding(.vertical, 4)
                                AppReleaseView(version: version)
                            }
                            if let version = controller.availableRelease {
                                Divider().padding(.horizontal, 14).padding(.vertical, 4)
                                UpdateView(version: version)
                            }
                        }
                    }
                    .padding(.vertical, 6)
                }
            }
            Divider()
            footer
        }
        .frame(width: 340)
        .background(GeometryReader { ShrinkPanel(height: $0.size.height) })
        .onAppear {
            controller.panelOpened()
        }
        .onDisappear {
            connecting = false
            picker = nil
        }
        .onChange(of: browser.capable) { capable in
            if !capable { picker = nil }
        }
    }

    /// The room between the header and the footer on the screen the panel is
    /// on, with some to spare below it.
    private static var maxContentHeight: CGFloat {
        let screen = StatusItem.button?.window?.screen ?? NSScreen.main
        return max(240, (screen?.visibleFrame.height ?? 700) - 120)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(nsImage: MenuBarIcon.mark)
                .foregroundStyle(.secondary)
            Text("Varlatch")
                .font(.system(size: 13, weight: .semibold))
            Spacer()
            if browser.capable {
                // The default choice: release notes, and servers without a
                // choice of their own.
                BrowserChoiceButton(target: .default, picker: $picker)
            }
            if store.cliState == .ready, !store.servers.isEmpty {
                Button {
                    controller.verify()
                } label: {
                    if store.verifying {
                        HStack(spacing: 4) {
                            ProgressView().controlSize(.mini)
                            Text("Verifying")
                        }
                    } else {
                        Text("Verify")
                    }
                }
                .disabled(store.verifying)
                .help("Check each stored credential with its server")
                Button("Dashboard") { controller.openDashboard() }
                    .help("Open \(store.knownServer.map(Sessions.host(of:)) ?? "the server") in your browser")
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private func content(now: Date) -> some View {
        switch store.cliState {
        case .unknown:
            MessageView(symbol: "hourglass", title: "Reading sessions…")
        case .missing(let searched):
            InstallCLIView(searched: searched)
        case .pathUnusable(let path):
            MessageView(symbol: "terminal", title: "The CLI set in Settings cannot run",
                        detail: Self.abbreviated(path), isError: true)
        case .unsupported:
            if controller.cliInstall == .homebrew {
                MessageView(symbol: "exclamationmark.triangle", title: "This varlatch CLI is too old",
                            detail: "It has no status command. Update it: brew upgrade varlatch", isError: true) {
                    Button("Update in Terminal") { controller.upgradeWithHomebrew() }
                        .controlSize(.small)
                }
            } else {
                MessageView(symbol: "exclamationmark.triangle", title: "This varlatch CLI is too old",
                            detail: "It has no status command. Update the CLI to use it here.", isError: true)
            }
        case .unavailable(let detail):
            MessageView(symbol: "exclamationmark.triangle", title: "The varlatch CLI did not answer",
                        detail: detail, isError: true)
        case .ready:
            if store.knownServer != nil {
                serverRows(now: now)
            }
            if connectShown {
                ConnectView(cancellable: store.knownServer != nil) { connecting = false }
            } else if store.knownServer != nil, signIn.isIdle {
                HStack {
                    Spacer()
                    Button {
                        connecting = true
                    } label: {
                        Label("Add Server", systemImage: "plus")
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .help("Sign in to another Varlatch server")
                }
                .padding(.horizontal, 14)
                .padding(.top, 2)
            }
        }
    }

    /// The address form: no server known yet, or one more asked for.
    private var connectShown: Bool {
        store.cliState == .ready && signIn.isIdle && (connecting || store.knownServer == nil)
    }

    private func serverRows(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(store.servers) { server in
                SessionRow(server: server, probe: store.probe(for: server), now: now, picker: $picker)
                if browser.capable, picker == .server(server.server) {
                    BrowserPickerView(target: .server(server.server), servers: store.servers.map(\.server)) {
                        picker = nil
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 6)
                }
            }
            ForEach(store.loggedOutServers, id: \.self) { address in
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(Sessions.host(of: address)) · Logged out")
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(address)
                    HStack { loggedOutActions(address) }
                        .controlSize(.small)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
                .contextMenu { loggedOutActions(address) }
            }
        }
    }

    @ViewBuilder
    private func loggedOutActions(_ address: String) -> some View {
        if signIn.isIdle {
            Button("Log In") { controller.signIn(to: address) }
            if controller.deviceSignIn {
                Button("Other Device") { controller.signInFromAnotherDevice(to: address) }
            }
            Button("Forget") { store.forget(address) }
        }
    }

    /// "App 0.3.0 · CLI 0.54.1", either part left out when unknown.
    private var versions: String {
        let parts = [SettingsView.shortVersion.map { "App \($0)" }, store.cliVersion.map { "CLI \($0.description)" }]
        return parts.compactMap { $0 }.joined(separator: " · ")
    }

    private var footer: some View {
        HStack(spacing: 4) {
            Group {
                if store.cliVersion != nil, let newer = controller.availableRelease {
                    Text(verbatim: "\(versions) · ").foregroundColor(.secondary)
                        + Text(verbatim: "\(newer) available").foregroundColor(.orange)
                } else {
                    Text(verbatim: versions.isEmpty ? " " : versions)
                        .foregroundColor(.secondary)
                }
            }
            .font(.system(size: 11))
            Spacer()
            SettingsOpener.Button {
                Image(systemName: "gearshape")
            }
            .buttonStyle(.borderless)
            .help("Settings")
            Button {
                NSApp.terminate(nil)
            } label: {
                Image(systemName: "power")
            }
            .buttonStyle(.borderless)
            .help("Quit Varlatch")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    static func abbreviated(_ path: String) -> String {
        let home = NSHomeDirectory()
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    /// "a, b, and c".
    static func list(_ items: [String]) -> String {
        switch items.count {
        case 0: return ""
        case 1: return items[0]
        case 2: return "\(items[0]) and \(items[1])"
        default: return items.dropLast().joined(separator: ", ") + ", and " + items.last!
        }
    }
}

/// As tall as its content, and scrolling only past `maxHeight`. A plain
/// ScrollView also accepts less, and the menu bar panel's window keeps its
/// height for as long as its content accepts it: whatever opened inside
/// stayed out of sight. `fixedSize` insists on the content's height.
struct GrowingScrollView<Content: View>: View {
    let maxHeight: CGFloat
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollView(.vertical) { content() }
            .frame(maxHeight: maxHeight)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Takes the panel's window back to its content's height when something in
/// it closed. The window grows by itself, but on macOS 27 it stays that
/// tall, with the content in the middle.
struct ShrinkPanel: NSViewRepresentable {
    let height: CGFloat

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        // Before macOS 27 the window shrinks by itself too.
        guard #available(macOS 27, *) else { return }
        let height = self.height
        // After this layout pass; a newer height has its own turn.
        DispatchQueue.main.async { [weak view] in
            guard let view, let window = view.window, window.className.contains("MenuBarExtraWindow"),
                  abs(view.frame.height - height) < 1 else { return }
            var frame = window.frame
            let extra = frame.height - height
            guard height > 0, extra >= 1 else { return }
            frame.origin.y += extra
            frame.size.height = height
            window.setFrame(frame, display: true)
        }
    }
}

/// A sign-in under way. In the browser: the link, for when the page opened
/// in the wrong browser (or not at all), and another device instead. From
/// another device: the address, the code to type there, and a QR code of
/// the address for a phone's camera.
@MainActor
struct PendingSignInView: View {
    let now: Date
    @EnvironmentObject private var signIn: SignInController
    @EnvironmentObject private var controller: AppController
    @EnvironmentObject private var browser: BrowserController
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let server = signIn.state.server {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Signing in to \(Sessions.host(of: server))")
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            switch signIn.state {
            case .idle:
                EmptyView()
            case .browser(let server, let link):
                HStack(spacing: 4) {
                    Text("Finish in your browser.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    if browser.capable {
                        // Once, whatever is chosen for the server.
                        Button("Open in Default Browser") { controller.openSignInLink(system: true) }
                            .buttonStyle(.link)
                            .font(.system(size: 11))
                            .disabled(link == nil)
                            .help("Open the sign-in page in the system's default browser instead")
                    }
                }
                buttons {
                    Button("Open Link") { controller.openSignInLink() }
                        .disabled(link == nil)
                        .help("Open the sign-in page again, for when it opened in the wrong browser")
                    if controller.deviceSignIn {
                        Button("Other Device") { controller.signInFromAnotherDevice(to: server) }
                            .help("Approve with a passkey on another device, such as a phone")
                    }
                }
            case .device(_, nil):
                Text("Getting a sign-in code…")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                buttons {}
            case .device(let server, let code?):
                Text("On any device, such as a phone: open this address, sign in with your passkey, and enter the code.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .center, spacing: 12) {
                    if let qr = QRCode.image(for: code.verificationUri) {
                        Image(decorative: qr, scale: 1)
                            .interpolation(.none)
                            .resizable()
                            .aspectRatio(1, contentMode: .fit)
                            .frame(width: 96, height: 96)
                            // A white quiet zone, whatever the appearance.
                            .padding(8)
                            .background(Color.white)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .accessibilityLabel("QR code of \(code.verificationUri)")
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(Self.displayAddress(code.verificationUri))
                            .font(.system(size: 11))
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                        Text(code.userCode)
                            .font(.system(size: 22, weight: .semibold, design: .monospaced))
                            .tracking(1)
                            .textSelection(.enabled)
                        Text(code.expiryText(now: now))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
                buttons {
                    Button(copied ? "Copied" : "Copy Code") {
                        controller.copy(code.userCode)
                        copied = true
                        Task {
                            try? await Task.sleep(nanoseconds: 1_500_000_000)
                            copied = false
                        }
                    }
                    Button("Open Link") { controller.openLink(code.verificationUri, in: .server(server)) }
                        .help("Open the address here, to approve in this browser")
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))
    }

    /// The buttons, then Cancel, on the right.
    private func buttons<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack {
            Spacer()
            content()
            Button("Cancel") { controller.cancelSignIn() }
        }
        .controlSize(.small)
    }

    /// "vl.example.com/device": the address without its https://.
    static func displayAddress(_ address: String) -> String {
        address.hasPrefix("https://") ? String(address.dropFirst("https://".count)) : address
    }
}

/// One stored credential: its server, how long it has left, and what can
/// be done with it.
@MainActor
struct SessionRow: View {
    let server: ServerStatus
    let probe: ServerStatus.Probe?
    let now: Date
    @Binding var picker: BrowserTarget?
    @EnvironmentObject private var signIn: SignInController
    @EnvironmentObject private var controller: AppController
    @EnvironmentObject private var browser: BrowserController
    @EnvironmentObject private var remote: RemoteRenewalController

    var body: some View {
        let health = server.health(now: now)
        let renewal = remote.row(for: server, now: now)
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 10) {
                Circle()
                    .fill(color(for: health))
                    .frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text(Sessions.host(of: server.server))
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    detail(health)
                        .font(.system(size: 11))
                }
                Spacer(minLength: 8)
                if controller.loggingOut.contains(server.server) {
                    ProgressView().controlSize(.small)
                } else {
                    if renewal.askShown, let ask = renewal.ask {
                        // After an outcome: ask again from another device,
                        // next to renewing here.
                        Button("Ask on Phone") { controller.askOnPhone(server.server) }
                            .disabled(ask != .available)
                            .help("Ask for approval on another device, such as a phone")
                    }
                    if signIn.state == .idle {
                        // Renewing is signing in again: the CLI revokes the old
                        // credential only once the new one is saved.
                        if health == .expired {
                            Button("Log In") { controller.signIn(to: server.server) }
                        } else {
                            Button("Renew") { controller.signIn(to: server.server) }
                                .help("Sign in again for a fresh session")
                        }
                    }
                    if browser.capable {
                        BrowserChoiceButton(target: .server(server.server), picker: $picker)
                    }
                    Menu {
                        menuItems
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("More")
                }
            }
            RemoteRenewalLine(server: server.server, row: renewal, now: now)
        }
        .controlSize(.small)
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .contextMenu { menuItems }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var menuItems: some View {
        if controller.deviceSignIn, signIn.state == .idle {
            Button("Sign In from Another Device") { controller.signInFromAnotherDevice(to: server.server) }
            Divider()
        }
        let renewal = remote.row(for: server, now: now)
        if let ask = renewal.ask {
            Button("Ask on Phone") { controller.askOnPhone(server.server) }
                .disabled(ask != .available)
        }
        if let toggle = renewal.toggle {
            Toggle("Remote Renewal", isOn: Binding(
                get: { toggle == .on || toggle == .confirming },
                set: { controller.setRemoteRenewal($0, for: server.server) }
            ))
            .disabled(renewal.working || toggle == .disabled)
        }
        if renewal.ask != nil || renewal.toggle != nil {
            Divider()
        }
        Button("Open Dashboard") { controller.openDashboard(server.server) }
        Button("Copy Address") { controller.copy(server.server) }
        Divider()
        Button("Log Out") { controller.logout(server.server) }
    }

    private func detail(_ health: SessionHealth) -> Text {
        let base = Text(Sessions.detail(for: server, now: now))
            .foregroundColor(health == .ok ? .secondary : color(for: health))
        guard let probe else { return base }
        return base
            + Text(" · ").foregroundColor(.secondary)
            + Text(Sessions.probeText(probe)).foregroundColor(probe.state == .valid ? .secondary : .red)
    }

    private func color(for health: SessionHealth) -> Color {
        switch health {
        case .ok: return .green
        case .expiring: return .orange
        case .expired: return .red
        }
    }
}

/// A short explanation in place of the sessions, with room for buttons.
@MainActor
struct MessageView<Actions: View>: View {
    let symbol: String
    let title: String
    var detail: String?
    var isError = false
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 15))
                .foregroundStyle(.secondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 6) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 13, weight: .medium))
                    if let detail {
                        Text(detail)
                            .font(.system(size: 11))
                            .foregroundStyle(isError ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
                actions()
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}

extension MessageView where Actions == EmptyView {
    init(symbol: String, title: String, detail: String? = nil, isError: Bool = false) {
        self.init(symbol: symbol, title: title, detail: detail, isError: isError) { EmptyView() }
    }
}

/// A session's remote renewal (ADR-0074) under its row: waiting for an
/// approval, confirming the enrollment, finishing a sign-out, or how the
/// last request ended. Nothing with a CLI that cannot renew remotely.
@MainActor
struct RemoteRenewalLine: View {
    let server: String
    let row: RemoteRenewalController.Row
    let now: Date
    @EnvironmentObject private var controller: AppController

    var body: some View {
        if row.line != nil || row.notice != nil || row.askShown {
            VStack(alignment: .leading, spacing: 2) {
                if let line = row.line {
                    HStack(spacing: 6) {
                        if row.working {
                            ProgressView().controlSize(.mini)
                        }
                        if row.link != nil {
                            // The request's page, in this server's browser.
                            Button(line) { controller.openRemoteRenewalPage(server) }
                                .buttonStyle(.link)
                                .help("Open the page to approve on, in this server's browser")
                        } else {
                            Text(line)
                                .foregroundStyle(row.isError ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 4)
                        if row.cancel {
                            Button("Cancel") { controller.cancelRemoteRenewal(server) }
                                .help("Cancel the request")
                        }
                        if row.cleanUp {
                            Button("Clean Up Now") { controller.cleanUpRemoteRenewal(server) }
                                .help("Try to finish signing out on the server now")
                        }
                    }
                }
                if row.askShown, case .notBefore(let date)? = row.ask {
                    Text(RemoteRenewalWords.retryText(date, now: now))
                        .foregroundStyle(.secondary)
                }
                if let notice = row.notice {
                    Text(notice)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            .font(.system(size: 11))
            .controlSize(.mini)
            // Under the server's name, past the dot.
            .padding(.leading, 18)
        }
    }
}
