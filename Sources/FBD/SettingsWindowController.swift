import AppKit
import SwiftUI

/// Settings in its own standard window (never inside the popover).
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    static let shared = SettingsWindowController()
    private var window: NSWindow?
    private var isObserving = false
    private var currentPage: SettingsView.SettingsPage = .displays
    private var currentDisplayID: CGDirectDisplayID?

    var isVisible: Bool { window?.isVisible ?? false }

    /// Starts answering `.fbdOpenSettings`. Idempotent.
    func startObserving() {
        guard !isObserving else { return }
        isObserving = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(openSettings(_:)), name: .fbdOpenSettings, object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    /// userInfo: `"tab"` (a page name, see `SettingsPage.named`) and `"displayID"` (an `NSNumber`).
    @objc private func openSettings(_ note: Notification) {
        let page = SettingsView.SettingsPage.named(note.userInfo?["tab"] as? String)
        let id = (note.userInfo?["displayID"] as? NSNumber)?.uint32Value
        show(page: page, displayID: id)
    }

    func show(page: SettingsView.SettingsPage = .displays, displayID: CGDirectDisplayID? = nil) {
        if let window {
            // If the window is already visible on the requested page/display,
            // bring it forward without rebuilding the SwiftUI view hierarchy
            // (preserving any in-progress text field edits).
            if !window.isVisible || page != currentPage || displayID != currentDisplayID {
                let root = SettingsView(targetDisplayID: displayID, initialPage: page)
                let frame = window.frame
                window.contentViewController = Self.hostingController(root)
                window.setFrame(frame, display: false)
                currentPage = page
                currentDisplayID = displayID
            }
        } else {
            let root = SettingsView(targetDisplayID: displayID, initialPage: page)
            let w = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 760, height: 600),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered, defer: false
            )
            w.title = String(localized: "FBD Settings")
            w.toolbarStyle = .unified
            w.isReleasedWhenClosed = false
            w.setFrameAutosaveName("FBDSettingsWindow")
            w.contentViewController = Self.hostingController(root)
            w.delegate = self
            // A collapsed saved frame (an earlier build let the window shrink to its title bar)
            // is discarded rather than restored.
            if !w.setFrameUsingName("FBDSettingsWindow") || w.frame.height < Self.minimumSize.height / 2 {
                w.setContentSize(NSSize(width: 760, height: 600))
                w.center()
            }
            w.contentMinSize = Self.minimumSize
            window = w
            currentPage = page
            currentDisplayID = displayID
        }
        NSApplication.shared.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func close() { window?.close() }

    private static let minimumSize = NSSize(width: 640, height: 420)

    /// The window keeps the size the user gives it. By default the hosting controller resizes
    /// the window to SwiftUI's ideal size, which for this split view is the title bar alone.
    private static func hostingController(_ root: SettingsView) -> NSHostingController<SettingsView> {
        let controller = NSHostingController(rootView: root)
        controller.sizingOptions = []
        return controller
    }

    // MARK: - NSWindowDelegate

    /// Settings is where the status item's icon and visibility are edited, so leaving it is
    /// when they can have changed; `StatusItemController` re-applies them on this.
    func windowWillClose(_ notification: Notification) {
        NotificationCenter.default.post(name: .fbdSettingsClosed, object: nil)
    }
}
