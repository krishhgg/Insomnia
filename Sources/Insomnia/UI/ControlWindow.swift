import AppKit
import SwiftUI

/// The Dock window (`ControlCenterView`), which also holds Settings. Kept
/// apart from `SettingsWindow`, whose size follows its one form.
@MainActor
final class ControlWindow {
    private var window: NSWindow?
    private let content: () -> ControlCenterView

    init(content: @escaping () -> ControlCenterView) {
        self.content = content
    }

    /// Bring the window up, creating it the first time.
    func show() {
        let window = window ?? make()
        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func make() -> NSWindow {
        let host = NSHostingController(rootView: content())
        let window = NSWindow(contentViewController: host)
        window.title = "Insomnia"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = .windowBackgroundColor
        // Closing the window must not deallocate it: the status item and the
        // Dock reopen the same one.
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 1080, height: 780))
        window.minSize = NSSize(width: 940, height: 700)
        window.center()
        window.setFrameAutosaveName("InsomniaControlWindow")
        window.isRestorable = false
        return window
    }
}
