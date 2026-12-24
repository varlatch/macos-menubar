import AppKit

/// The menu bar item SwiftUI's `MenuBarExtra` creates, found from inside
/// the app: to open its panel (on the first launch, a notification click,
/// or opening the app again) and to give it a tooltip.
@MainActor
enum StatusItem {
    static var button: NSStatusBarButton? {
        for window in NSApp.windows where window.className.contains("StatusBarWindow") {
            if let button = find(in: window.contentView) { return button }
        }
        return nil
    }

    static var isPanelOpen: Bool {
        NSApp.windows.contains { $0.className.contains("MenuBarExtraWindow") && $0.isVisible }
    }

    /// Opens the panel, the way a click on the icon does.
    static func openPanel() {
        guard !isPanelOpen, let button else { return }
        if !requestSession(button) { button.performClick(nil) }
    }

    /// Since macOS 27 the button has no action to click: the system starts a
    /// session on the item, and SwiftUI shows the panel for as long as it
    /// lasts. AppKit has no public call to ask for one, so this one is used
    /// only where it exists. False where it does not (before macOS 27).
    private static func requestSession(_ button: NSStatusBarButton) -> Bool {
        let getItem = NSSelectorFromString("statusItem")
        let request = NSSelectorFromString("_requestExpandedInterfaceSession")
        guard #available(macOS 27, *), let window = button.window, window.responds(to: getItem),
              let item = window.perform(getItem)?.takeUnretainedValue() as? NSStatusItem,
              item.responds(to: request) else { return false }
        item.perform(request)
        return true
    }

    static func updateToolTip() {
        // After the change has been applied.
        DispatchQueue.main.async {
            button?.toolTip = AppController.shared.toolTip()
        }
    }

    private static func find(in view: NSView?) -> NSStatusBarButton? {
        guard let view else { return nil }
        if let button = view as? NSStatusBarButton { return button }
        for sub in view.subviews {
            if let found = find(in: sub) { return found }
        }
        return nil
    }
}
