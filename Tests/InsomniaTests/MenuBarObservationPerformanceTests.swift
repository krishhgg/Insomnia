import AppKit
import Observation
import SwiftUI
import XCTest
@testable import Insomnia

/// Regression tests for menu bar observation invalidations, off-screen compact
/// dropdown work, and controller teardown cleanup.
@MainActor
final class MenuBarObservationPerformanceTests: XCTestCase {
    private func startTwoHourSession(_ h: Harness) async -> SessionManager {
        let manager = h.makeManager()
        await manager.start(duration: 7200)
        // Advance 1 second off the exact minute boundary so the next 59 ticks
        // stay on "1h 59m" and tick 60 crosses to "1h 58m".
        h.clock.advance(1)
        manager.refreshCountdown()
        XCTAssertEqual(manager.remainingText, "1h 59m")
        XCTAssertEqual(manager.countdownText, "1:59:59")
        return manager
    }

    /// Re-evaluates `observe` under `withObservationTracking` whenever a
    /// tracked property changes across `ticks` simulated 1-second ticks.
    private func countInvalidations(
        harness h: Harness,
        manager: SessionManager,
        ticks: Int = 60,
        observe: @MainActor () -> Void
    ) -> (count: Int, triggerSeconds: [Int]) {
        var count = 0
        var triggers: [Int] = []
        let dirty = Locked(false)

        func track() {
            dirty.value = false
            withObservationTracking {
                observe()
            } onChange: {
                dirty.value = true
            }
        }

        track()
        for second in 1...ticks {
            h.clock.advance(1)
            manager.refreshCountdown()
            if dirty.value {
                count += 1
                triggers.append(second)
                track()
            }
        }
        return (count, triggers)
    }

    /// Verifies 0 redraws on a 1 s tick and 1 redraw on the 60 s minute
    /// boundary for Compact, Minimal, and Pills-countdown-off; 0 redraws for
    /// Pills while entering an extension and for closed `CompactMenuView`; and
    /// leaf isolation for live Pills/open Compact countdowns.
    func testObservationInvalidationsPerMinuteAcrossMenuBarModes() async {
        _ = NSApplication.shared

        // 1. Compact mode
        let compactResult: (count: Int, triggerSeconds: [Int])
        do {
            let h = Harness()
            defer { h.home.destroy() }
            let manager = await startTwoHourSession(h)
            manager.config.menuBarMode = .compact
            let model = MenuBarModel()
            model.phase = .running
            let view = StatusRootView(
                model: model, manager: manager,
                onTapIcon: {}, onTapPill: { _ in }, onTapCountdown: {},
                onHoldEnd: {}, onWidthChange: { _ in }
            )
            compactResult = countInvalidations(harness: h, manager: manager) {
                _ = view.body
            }
        }

        // 2. Minimal mode (StatusRootView + MinimalStatusIcon)
        let minimalResult: (count: Int, triggerSeconds: [Int])
        do {
            let h = Harness()
            defer { h.home.destroy() }
            let manager = await startTwoHourSession(h)
            manager.config.menuBarMode = .minimal
            let model = MenuBarModel()
            model.phase = .running
            model.minimalProgress = 0.99
            let root = StatusRootView(
                model: model, manager: manager,
                onTapIcon: {}, onTapPill: { _ in }, onTapCountdown: {},
                onHoldEnd: {}, onWidthChange: { _ in }
            )
            let minimalIcon = MinimalStatusIcon(
                model: model, manager: manager, reduceMotion: false,
                onTap: {}, onHold: {}
            )
            minimalResult = countInvalidations(harness: h, manager: manager) {
                _ = root.body
                _ = minimalIcon.body
            }
        }

        // 3. Pills mode with showMenuBarCountdown == false
        let pillsOffResult: (count: Int, triggerSeconds: [Int])
        do {
            let h = Harness()
            defer { h.home.destroy() }
            let manager = await startTwoHourSession(h)
            manager.config.menuBarMode = .pills
            manager.config.showMenuBarCountdown = false
            let model = MenuBarModel()
            model.phase = .running
            let view = StatusRootView(
                model: model, manager: manager,
                onTapIcon: {}, onTapPill: { _ in }, onTapCountdown: {},
                onHoldEnd: {}, onWidthChange: { _ in }
            )
            pillsOffResult = countInvalidations(harness: h, manager: manager) {
                _ = view.body
            }
        }

        // 4. Pills mode while .entering(.extend) with showMenuBarCountdown == true
        let pillsEnteringResult: (count: Int, triggerSeconds: [Int])
        do {
            let h = Harness()
            defer { h.home.destroy() }
            let manager = await startTwoHourSession(h)
            manager.config.menuBarMode = .pills
            manager.config.showMenuBarCountdown = true
            let model = MenuBarModel()
            model.phase = .entering(.extend)
            model.slotsPresent = true
            let view = StatusRootView(
                model: model, manager: manager,
                onTapIcon: {}, onTapPill: { _ in }, onTapCountdown: {},
                onHoldEnd: {}, onWidthChange: { _ in }
            )
            pillsEnteringResult = countInvalidations(harness: h, manager: manager) {
                _ = view.body
            }
        }

        // 5. Closed CompactMenuView (evaluates both body and countdown closure)
        let closedCompactResult: (count: Int, triggerSeconds: [Int])
        do {
            let h = Harness()
            defer { h.home.destroy() }
            let manager = await startTwoHourSession(h)
            manager.config.menuBarMode = .compact
            let menuBar = MenuBarModel()
            menuBar.phase = .running
            let compactModel = CompactMenuModel()
            compactModel.isPresented = false
            let view = CompactMenuView(
                model: compactModel, menuBar: menuBar, manager: manager,
                onSubmit: {}, onEnd: {}, onDismiss: {}
            )
            closedCompactResult = countInvalidations(harness: h, manager: manager) {
                _ = view.body
                _ = view.countdown
            }
        }

        // 6. Open CompactMenuView: parent body stays uninvalidated while
        //    leaf countdown updates at 1 Hz.
        let openCompactBodyResult: (count: Int, triggerSeconds: [Int])
        let openCompactLeafResult: (count: Int, triggerSeconds: [Int])
        do {
            let h = Harness()
            defer { h.home.destroy() }
            let manager = await startTwoHourSession(h)
            manager.config.menuBarMode = .compact
            let menuBar = MenuBarModel()
            menuBar.phase = .running
            let compactModel = CompactMenuModel()
            compactModel.isPresented = true
            let view = CompactMenuView(
                model: compactModel, menuBar: menuBar, manager: manager,
                onSubmit: {}, onEnd: {}, onDismiss: {}
            )
            openCompactBodyResult = countInvalidations(harness: h, manager: manager) {
                _ = view.body
            }
            openCompactLeafResult = countInvalidations(harness: h, manager: manager) {
                _ = view.countdown
            }
        }

        // 7. Default Pills mode (showMenuBarCountdown == true): root body stays
        //    isolated from 1 Hz ticks while live countdown leaf ticks at 1 Hz.
        let pillsOnRootResult: (count: Int, triggerSeconds: [Int])
        let pillsOnLeafResult: (count: Int, triggerSeconds: [Int])
        do {
            let h = Harness()
            defer { h.home.destroy() }
            let manager = await startTwoHourSession(h)
            manager.config.menuBarMode = .pills
            manager.config.showMenuBarCountdown = true
            let model = MenuBarModel()
            model.phase = .running
            let view = StatusRootView(
                model: model, manager: manager,
                onTapIcon: {}, onTapPill: { _ in }, onTapCountdown: {},
                onHoldEnd: {}, onWidthChange: { _ in }
            )
            pillsOnRootResult = countInvalidations(harness: h, manager: manager) {
                _ = view.body
            }
            pillsOnLeafResult = countInvalidations(harness: h, manager: manager) {
                _ = view.countdownText
            }
        }

        XCTAssertEqual(compactResult.count, 1, "Compact mode should redraw only on minute boundary")
        XCTAssertEqual(compactResult.triggerSeconds, [60])
        XCTAssertEqual(minimalResult.count, 1, "Minimal mode should redraw only on minute boundary")
        XCTAssertEqual(minimalResult.triggerSeconds, [60])
        XCTAssertEqual(pillsOffResult.count, 1, "Pills with countdown off should redraw only on minute boundary")
        XCTAssertEqual(pillsOffResult.triggerSeconds, [60])
        XCTAssertEqual(pillsEnteringResult.count, 0, "Pills while entering extension should not redraw on ticks")
        XCTAssertEqual(closedCompactResult.count, 0, "Closed CompactMenuView should not redraw on ticks")
        XCTAssertEqual(openCompactBodyResult.count, 0, "Open CompactMenuView body should stay isolated from 1 Hz countdown")
        XCTAssertEqual(openCompactLeafResult.count, 60, "Open CompactMenuView countdown leaf must still tick at 1 Hz")
        XCTAssertEqual(pillsOnRootResult.count, 0, "Default Pills StatusRootView body should stay isolated from 1 Hz countdown")
        XCTAssertEqual(pillsOnLeafResult.count, 60, "Default Pills live countdown leaf must still tick at 1 Hz")
    }

    /// In end-time countdown style, Compact, Minimal, and Pills-countdown-off
    /// observe only the static end time and trigger 0 redraws across 60 ticks.
    func testEndTimeStyleTriggersZeroRedrawsInCompactMinimalAndPillsOff() async {
        _ = NSApplication.shared
        for (label, mode, showCountdown) in [
            ("compact", Config.MenuBarMode.compact, true),
            ("minimal", Config.MenuBarMode.minimal, true),
            ("pills-off", Config.MenuBarMode.pills, false),
        ] {
            let h = Harness()
            defer { h.home.destroy() }
            let manager = await startTwoHourSession(h)
            manager.config.menuBarMode = mode
            manager.config.showMenuBarCountdown = showCountdown
            manager.config.countdownStyle = .endTime
            manager.countdownStyleChanged()
            let model = MenuBarModel()
            model.phase = .running
            model.minimalProgress = 0.99
            let root = StatusRootView(
                model: model, manager: manager,
                onTapIcon: {}, onTapPill: { _ in }, onTapCountdown: {},
                onHoldEnd: {}, onWidthChange: { _ in }
            )
            let minimalIcon = MinimalStatusIcon(
                model: model, manager: manager, reduceMotion: false,
                onTap: {}, onHold: {}
            )
            let result = countInvalidations(harness: h, manager: manager) {
                _ = root.body
                if mode == .minimal { _ = minimalIcon.body }
            }
            XCTAssertEqual(result.count, 0, "\(label) in end-time style should not redraw across 60 ticks")
        }
    }

    /// `eyeAccessibilityValue` only evaluates the autoclosure needed for the
    /// active state and countdown style, preserving exact VoiceOver strings.
    func testEyeAccessibilityValueEvaluatesOnlyRequiredAutoclosures() {
        func check(
            showsCountdown: Bool,
            running: Bool,
            style: CountdownStyle,
            remaining: String = "2h 14m",
            endTime: String = "6:30 PM"
        ) -> (value: String, remainingReads: Int, endTimeReads: Int) {
            var remainingReads = 0
            var endTimeReads = 0
            let value = StatusRootView.eyeAccessibilityValue(
                showsCountdown: showsCountdown,
                running: running,
                style: style,
                remaining: { remainingReads += 1; return remaining }(),
                endTime: { endTimeReads += 1; return endTime }()
            )
            return (value, remainingReads, endTimeReads)
        }

        let shown = check(showsCountdown: true, running: true, style: .remaining)
        XCTAssertEqual(shown.value, "")
        XCTAssertEqual(shown.remainingReads, 0)
        XCTAssertEqual(shown.endTimeReads, 0)

        let idle = check(showsCountdown: false, running: false, style: .endTime)
        XCTAssertEqual(idle.value, "")
        XCTAssertEqual(idle.remainingReads, 0)
        XCTAssertEqual(idle.endTimeReads, 0)

        let remainingStyle = check(showsCountdown: false, running: true, style: .remaining)
        XCTAssertEqual(remainingStyle.value, "Time left: 2h 14m")
        XCTAssertEqual(remainingStyle.remainingReads, 1)
        XCTAssertEqual(remainingStyle.endTimeReads, 0)

        let endTimeStyle = check(showsCountdown: false, running: true, style: .endTime)
        XCTAssertEqual(endTimeStyle.value, "Ends at 6:30 PM")
        XCTAssertEqual(endTimeStyle.remainingReads, 0)
        XCTAssertEqual(endTimeStyle.endTimeReads, 1)

        let emptyEndTime = check(showsCountdown: false, running: true, style: .endTime, endTime: "")
        XCTAssertEqual(emptyEndTime.value, "Time left: 2h 14m")
        XCTAssertEqual(emptyEndTime.remainingReads, 1)
        XCTAssertEqual(emptyEndTime.endTimeReads, 1)
    }

    /// `CompactDropdownMaterial` stays `.inactive` while ordered out and
    /// switches to `.active` only while the dropdown is shown; opening a
    /// running session sets `isPresented = true` before measuring so the panel
    /// fits the live countdown.
    func testCompactDropdownMaterialStateAndOpenMeasurement() async throws {
        _ = NSApplication.shared
        let h = Harness()
        defer { h.home.destroy() }
        let manager = await startTwoHourSession(h)
        manager.config.menuBarMode = .compact
        let controller = StatusItemController(
            manager: manager, status: PlaceholderStatus(), showSettings: {},
            appFocus: UIStatusTests.quietFocus
        )
        defer { controller.closeCompactDropdown(returnFocus: false) }

        let dropdown = controller.makeCompactDropdown()
        let material = try XCTUnwrap(dropdown.window.contentView as? NSVisualEffectView)
        XCTAssertFalse(dropdown.isShown)
        XCTAssertEqual(material.state, .inactive, "hidden compact panel must keep visual effect view inactive")

        let view = CompactMenuView(
            model: controller.compactModel, menuBar: controller.model, manager: manager,
            onSubmit: {}, onEnd: {}, onDismiss: {}
        )
        XCTAssertEqual(view.countdown, "", "hidden compact menu must not expose live countdown")

        // Open through the controller path (`iconTapped` -> `showCompactDropdown`),
        // which sets `isVisible` and `isPresented` before `show(relativeTo:)` measures `fittingSize`.
        controller.iconTapped()
        XCTAssertTrue(dropdown.isShown)
        XCTAssertTrue(controller.compactModel.isVisible)
        XCTAssertTrue(controller.compactModel.isPresented)
        XCTAssertEqual(material.state, .active, "shown compact panel must restore active material")
        XCTAssertEqual(view.countdown, "1:59:59")
        XCTAssertGreaterThan(dropdown.window.frame.width, 60, "shown panel must measure the live countdown")

        // Pressing the Compact icon can resign key while the panel remains
        // visible (`DurationInputKeyResponder` clears `isPresented`). Keeping
        // countdown gated on visibility prevents blanking before dismissal.
        controller.compactModel.setPresented(false)
        XCTAssertFalse(controller.compactModel.isPresented)
        XCTAssertTrue(controller.compactModel.isVisible)
        XCTAssertEqual(view.countdown, "1:59:59", "countdown must stay visible while the panel is still shown")

        controller.closeCompactDropdown(returnFocus: false)
        XCTAssertFalse(dropdown.isShown)
        XCTAssertFalse(controller.compactModel.isVisible)
        XCTAssertFalse(controller.compactModel.isPresented)
        XCTAssertEqual(material.state, .inactive, "closed compact panel must return material to inactive")
        XCTAssertEqual(view.countdown, "")
    }

    /// Releasing a `StatusItemController` while `refocusWatch` is running
    /// invalidates the 60 Hz timer and orders out `keyCatcher` in non-isolated `deinit`.
    func testReleasedControllerInvalidatesRefocusWatchAndCleansUpMonitors() async throws {
        _ = NSApplication.shared
        let h = Harness()
        defer { h.home.destroy() }
        let manager = h.makeManager()
        manager.config.menuBarMode = .pills
        weak var released: StatusItemController?
        var watchTimer: Timer?
        var catcher: KeyCatcherPanel?

        let anchorWindow = NSWindow(
            contentRect: NSRect(x: 200, y: 400, width: 40, height: 24),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        anchorWindow.isReleasedWhenClosed = false
        anchorWindow.orderFrontRegardless()
        defer { anchorWindow.orderOut(nil) }

        do {
            let controller = StatusItemController(
                manager: manager, status: PlaceholderStatus(), showSettings: {},
                appFocus: UIStatusTests.quietFocus
            )
            controller.popoverAnchor = anchorWindow.contentView
            controller.expand(mode: .start)
            let itemFrame = anchorWindow.frame
            controller.pointerLocation = { NSPoint(x: itemFrame.midX, y: itemFrame.midY) }
            let panel = try XCTUnwrap(controller.keyCatcher)
            catcher = panel
            panel.resignKey()
            watchTimer = controller.refocusWatch
            XCTAssertNotNil(watchTimer, "resignKey over the status item must arm refocusWatch")
            XCTAssertEqual(watchTimer?.isValid, true)
            released = controller
        }

        defer { catcher?.orderOut(nil) }
        for _ in 0..<100 where released != nil {
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(released, "StatusItemController must deallocate after leaving scope")
        let timer = try XCTUnwrap(watchTimer)
        for _ in 0..<100 where timer.isValid {
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(timer.isValid, "refocusWatch must be invalidated once StatusItemController deallocates")
        XCTAssertEqual(catcher?.isVisible, false, "keyCatcher must be ordered out on deinit")
    }

    /// Releasing a `StatusItemController` while its popover is open with
    /// dismissal monitors and observers installed deallocates cleanly via
    /// non-isolated `deinit` without aborting or leaking timers.
    func testReleasedControllerWithOpenPopoverCleansUpSafelyInDeinit() async throws {
        _ = NSApplication.shared
        let h = Harness()
        defer { h.home.destroy() }
        let manager = h.makeManager()
        manager.config.menuBarMode = .popover
        let anchorWindow = NSWindow(
            contentRect: NSRect(x: 200, y: 400, width: 120, height: 40),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        anchorWindow.isReleasedWhenClosed = false
        anchorWindow.orderFrontRegardless()
        defer { anchorWindow.orderOut(nil) }

        weak var released: StatusItemController?
        var powerTick: Timer?
        do {
            let controller = StatusItemController(
                manager: manager, status: PlaceholderStatus(), showSettings: {},
                appFocus: UIStatusTests.quietFocus
            )
            controller.popoverAnchor = anchorWindow.contentView
            controller.openPopover()
            XCTAssertTrue(controller.watchesForPopoverDismissal)
            powerTick = controller.popoverPowerTick
            XCTAssertEqual(powerTick?.isValid, true)
            released = controller
        }

        for _ in 0..<100 where released != nil {
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(released, "StatusItemController must deallocate after leaving scope")
        let tick = try XCTUnwrap(powerTick)
        XCTAssertFalse(tick.isValid, "popoverPowerTick must be invalidated on deinit")
    }
}
