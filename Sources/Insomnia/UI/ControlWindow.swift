import AppKit
import SwiftUI

/// The Dock window (`ControlCenterView`), which also holds Settings. Kept
/// apart from `SettingsWindow`, whose size follows its one form.
@MainActor
final class ControlWindow {
    private(set) var window: NSWindow?
    private let manager: SessionManager
    private let content: () -> ControlCenterView

    init(manager: SessionManager, content: @escaping () -> ControlCenterView) {
        self.manager = manager
        self.content = content
        followAppearance()
    }

    /// The window and its sheets take the chosen appearance, at once when it
    /// changes. Not the whole app: the menu bar item follows the menu bar.
    private func followAppearance() {
        // Read first: `window?.x = …` skips its right side with no window,
        // and nothing would then watch the setting.
        let appearance = withObservationTracking {
            manager.config.appearance.nsAppearance
        } onChange: { [weak self] in
            Task { @MainActor in self?.followAppearance() }
        }
        window?.appearance = appearance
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
        window.backgroundColor = DesktopStyle.windowBackground
        window.appearance = manager.config.appearance.nsAppearance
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

extension Config.Appearance {
    /// nil follows the Mac.
    var nsAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    var title: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    /// Whether a window with this choice is dark; System reads the Mac's.
    func isDark(in scheme: ColorScheme) -> Bool {
        switch self {
        case .system: scheme == .dark
        case .light: false
        case .dark: true
        }
    }
}
