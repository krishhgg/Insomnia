import Foundation
import IOKit.pwr_mgt

/// Holds the display on while the Mac is plugged in with its lid open, work
/// or not. macOS drops the hold if Insomnia quits or crashes.
@MainActor
final class PluggedInScreen {
    private var held: IOPMAssertionID?
    var isHeld: Bool { held != nil }

    func set(_ on: Bool) {
        if on, held == nil {
            var id: IOPMAssertionID = 0
            let status = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "Insomnia: plugged in, keep the screen on" as CFString, &id)
            if status == kIOReturnSuccess { held = id } else { Log.error("plugged in: could not hold the screen on (\(status))") }
        } else if !on, let id = held, IOPMAssertionRelease(id) == kIOReturnSuccess {
            held = nil
        }
    }
}
