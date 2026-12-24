import AppKit
import Carbon.HIToolbox

/// Control-Option-Command-I from any app: start the default length, or end
/// the running session. A Carbon hot key, which needs no Accessibility or
/// Input Monitoring permission and sees no other key.
@MainActor
final class GlobalShortcut {
    nonisolated static let label = "\u{2303}\u{2325}\u{2318}I"

    private static var onPress: (() -> Void)?
    private static var handler: EventHandlerRef?
    private var hotKey: EventHotKeyRef?

    init(onPress: @escaping () -> Void) {
        Self.onPress = onPress
    }

    /// Show the shortcut beside a menu item that does the same thing.
    static func show(on item: NSMenuItem) {
        item.keyEquivalent = "i"
        item.keyEquivalentModifierMask = [.control, .option, .command]
    }

    func setEnabled(_ on: Bool) {
        guard on != (hotKey != nil) else { return }
        guard on else {
            if let hotKey { UnregisterEventHotKey(hotKey) }
            hotKey = nil
            return
        }
        if Self.handler == nil {
            var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            // Carbon calls this on the main thread. This is the app's only
            // hot key, so the press needs no telling apart.
            let status = InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
                MainActor.assumeIsolated { GlobalShortcut.onPress?() }
                return noErr
            }, 1, &pressed, nil, &Self.handler)
            guard status == noErr else {
                Log.error("keyboard shortcut: could not install its handler (\(status))")
                return
            }
        }
        let id = EventHotKeyID(signature: OSType(0x494E_534D), id: 1) // INSM
        let status = RegisterEventHotKey(
            UInt32(kVK_ANSI_I), UInt32(controlKey | optionKey | cmdKey), id, GetApplicationEventTarget(), 0, &hotKey)
        if status != noErr {
            hotKey = nil
            Log.error("keyboard shortcut: \(Self.label) could not be registered (\(status))")
        }
    }
}
