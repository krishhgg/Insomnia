import AppKit
import XCTest
@testable import Insomnia

/// Adaptive countdown timer cadence across menu bar modes, Compact panel
/// visibility, rollover boundaries, display sleep/wake, clock changes, and
/// projected starts.
@MainActor
final class CountdownTimerCadenceTests: XCTestCase {
    private var h: Harness!

    override func setUp() async throws {
        h = Harness()
    }

    override func tearDown() async throws {
        h.home.destroy()
    }

    // MARK: Pure cadence & boundary math

    func testCountdownCadenceMatrixCoversAllModesAndFlags() {
        for mode in Config.MenuBarMode.allCases {
            for show in [false, true] {
                for style in CountdownStyle.allCases {
                    for panelOpen in [false, true] {
                        let actual = SessionMath.countdownCadence(
                            menuBarMode: mode,
                            showMenuBarCountdown: show,
                            countdownStyle: style,
                            compactPanelOpen: panelOpen
                        )
                        let expected: CountdownCadence
                        if style == .endTime {
                            expected = .none
                        } else if (mode == .pills && show) || (mode == .compact && panelOpen) {
                            expected = .second
                        } else {
                            // Popover, Minimal, Compact-closed, and Pills with
                            // countdown hidden all retain minute-level updates
                            // (including VoiceOver remainingText freshness).
                            expected = .minute
                        }
                        XCTAssertEqual(
                            actual, expected,
                            "mode=\(mode) show=\(show) style=\(style) panelOpen=\(panelOpen)"
                        )
                    }
                }
            }
        }
    }

    func testNextRemainingChangeFollowsRemainingDurationBoundaries() throws {
        let t0 = Date(timeIntervalSince1970: 1_800_000_023) // :23, not wall-clock :00

        // Exact 2h -> drops to "1h 59m" after 1 s (initial exact-boundary drop).
        let exact2h = try XCTUnwrap(SessionMath.nextRemainingChange(endsAt: t0.addingTimeInterval(7200), after: t0))
        XCTAssertEqual(exact2h.timeIntervalSince(t0), 1.0, accuracy: 0.001)
        XCTAssertEqual(SessionMath.formatRemaining(7200), "2h")
        XCTAssertEqual(SessionMath.formatRemaining(t0.addingTimeInterval(7200).timeIntervalSince(exact2h)), "1h 59m")

        // IEEE-754 near-zero remainder above exact boundary still steps 1 s.
        let nearExact = try XCTUnwrap(SessionMath.nextRemainingChange(endsAt: t0.addingTimeInterval(7200 + 1e-10), after: t0))
        XCTAssertEqual(nearExact.timeIntervalSince(t0), 1.0, accuracy: 0.001)

        // 1h 59m 59s -> drops to "1h 58m" after ~59.05 s, NOT wall-clock :00.
        let end59 = t0.addingTimeInterval(7199)
        let next59 = try XCTUnwrap(SessionMath.nextRemainingChange(endsAt: end59, after: t0))
        XCTAssertEqual(next59.timeIntervalSince(t0), 59.05, accuracy: 0.01)
        XCTAssertEqual(SessionMath.formatRemaining(end59.timeIntervalSince(next59)), "1h 58m")

        // Non-wall-clock-aligned 2m 05s at :23 -> drops to "1m" at :28 (+5.05 s),
        // not at wall-clock :00 (+37 s).
        let end125 = t0.addingTimeInterval(125)
        let next125 = try XCTUnwrap(SessionMath.nextRemainingChange(endsAt: end125, after: t0))
        XCTAssertEqual(next125.timeIntervalSince(t0), 5.05, accuracy: 0.01)
        XCTAssertEqual(SessionMath.formatRemaining(end125.timeIntervalSince(next125)), "1m")

        // Exact 1m -> drops to "<1m" after 1 s.
        let end60 = t0.addingTimeInterval(60)
        let next60 = try XCTUnwrap(SessionMath.nextRemainingChange(endsAt: end60, after: t0))
        XCTAssertEqual(next60.timeIntervalSince(t0), 1.0, accuracy: 0.001)
        XCTAssertEqual(SessionMath.formatRemaining(end60.timeIntervalSince(next60)), "<1m")

        // Under 1m ("<1m"): no further formatRemaining transitions before expiry.
        XCTAssertNil(SessionMath.nextRemainingChange(endsAt: t0.addingTimeInterval(59.99), after: t0))
        XCTAssertNil(SessionMath.nextRemainingChange(endsAt: t0.addingTimeInterval(30), after: t0))
        XCTAssertNil(SessionMath.nextRemainingChange(endsAt: t0, after: t0))
        XCTAssertNil(SessionMath.nextRemainingChange(endsAt: t0.addingTimeInterval(-10), after: t0))

        // >= 24h displays days + hours only, so rollovers align to whole hours.
        // 1d 0h 59m ("1d") -> drops to "23h 59m" after 59m (+3540.05 s), not 60 s.
        let end1d59m = t0.addingTimeInterval(86400 + 59 * 60)
        let next1d59m = try XCTUnwrap(SessionMath.nextRemainingChange(endsAt: end1d59m, after: t0))
        XCTAssertEqual(next1d59m.timeIntervalSince(t0), 59 * 60 + 0.05, accuracy: 0.01)
        XCTAssertEqual(SessionMath.formatRemaining(end1d59m.timeIntervalSince(t0)), "1d")
        XCTAssertEqual(SessionMath.formatRemaining(end1d59m.timeIntervalSince(next1d59m)), "23h 59m")

        // Exact 1d ("1d") -> drops to "23h 59m" after 1 s.
        let end1d = t0.addingTimeInterval(86400)
        let next1d = try XCTUnwrap(SessionMath.nextRemainingChange(endsAt: end1d, after: t0))
        XCTAssertEqual(next1d.timeIntervalSince(t0), 1.0, accuracy: 0.001)
        XCTAssertEqual(SessionMath.formatRemaining(end1d.timeIntervalSince(next1d)), "23h 59m")

        // 3d 2h 5m ("3d 2h") -> drops to "3d 1h" after 5m (+300.05 s).
        let end3d = t0.addingTimeInterval(3 * 86400 + 2 * 3600 + 5 * 60)
        let next3d = try XCTUnwrap(SessionMath.nextRemainingChange(endsAt: end3d, after: t0))
        XCTAssertEqual(next3d.timeIntervalSince(t0), 300.05, accuracy: 0.01)
        XCTAssertEqual(SessionMath.formatRemaining(end3d.timeIntervalSince(next3d)), "3d 1h")

        // Exact 3d ("3d") -> drops to "2d 23h" after 1 s.
        let end3dExact = t0.addingTimeInterval(3 * 86400)
        let next3dExact = try XCTUnwrap(SessionMath.nextRemainingChange(endsAt: end3dExact, after: t0))
        XCTAssertEqual(next3dExact.timeIntervalSince(t0), 1.0, accuracy: 0.001)
        XCTAssertEqual(SessionMath.formatRemaining(end3dExact.timeIntervalSince(next3dExact)), "2d 23h")
    }

    func testRemainingChangeToleranceScalesWithDelay() {
        XCTAssertEqual(SessionMath.remainingChangeTolerance(for: 3600), 1.0, accuracy: 0.001)
        XCTAssertEqual(SessionMath.remainingChangeTolerance(for: 60), 1.0, accuracy: 0.001)
        XCTAssertEqual(SessionMath.remainingChangeTolerance(for: 1.0), 0.1, accuracy: 0.001)
        XCTAssertEqual(SessionMath.remainingChangeTolerance(for: 0.1), 0.05, accuracy: 0.001)
    }

    // MARK: SessionManager cadence across all 4 modes & config changes

    func testDefaultConfigRetains1HzCountdownTimerArmedCompatibility() async throws {
        let m = h.makeManager()
        XCTAssertEqual(m.config.menuBarMode, .pills)
        XCTAssertTrue(m.config.showMenuBarCountdown)
        XCTAssertEqual(m.config.countdownStyle, .remaining)
        XCTAssertEqual(m.countdownCadence, .none)
        XCTAssertFalse(m.countdownTimerArmed)

        await m.start(duration: 2 * 3600)
        XCTAssertEqual(m.countdownCadence, .second)
        XCTAssertTrue(m.countdownTimerArmed)
        XCTAssertEqual(m.countdownTimerInterval, 1.0)
        XCTAssertEqual(try XCTUnwrap(m.countdownTimerTolerance), 0.1, accuracy: 0.001)

        await m.end(reason: .user)
        XCTAssertEqual(m.countdownCadence, .none)
        XCTAssertFalse(m.countdownTimerArmed)
    }

    func testSessionManagerSwitchesCadenceAndRefreshesSynchronouslyOnConfigChanges() async throws {
        let m = h.makeManager()
        await m.start(duration: 2 * 3600)
        // Move off the exact minute boundary so minute-cadence delays are ~40 s.
        h.clock.advance(20)
        m.refreshCountdown()
        XCTAssertEqual(m.remainingText, "1h 59m")
        XCTAssertEqual(m.countdownText, "1:59:40")
        XCTAssertEqual(m.countdownCadence, .second)
        XCTAssertEqual(m.countdownTimerInterval, 1.0)

        // Hide menu bar countdown in Pills: drops to one-shot minute cadence
        // (VoiceOver still reads remainingText).
        m.config.showMenuBarCountdown = false
        XCTAssertEqual(m.countdownCadence, .minute)
        XCTAssertTrue(m.countdownTimerArmed)
        XCTAssertEqual(m.countdownTimerInterval, 0)
        XCTAssertEqual(try XCTUnwrap(m.countdownTimerFireDate).timeIntervalSinceNow, 40.05, accuracy: 1.5)
        XCTAssertEqual(try XCTUnwrap(m.countdownTimerTolerance), 1.0, accuracy: 0.001)

        // Advance while in minute cadence, then re-enable showMenuBarCountdown:
        // must refresh countdownText synchronously and upgrade back to 1 Hz.
        h.clock.advance(7)
        m.config.showMenuBarCountdown = true
        XCTAssertEqual(m.countdownText, "1:59:33")
        XCTAssertEqual(m.countdownCadence, .second)
        XCTAssertEqual(m.countdownTimerInterval, 1.0)

        // Popover, Minimal, and Compact-closed all use one-shot minute cadence.
        for mode in [Config.MenuBarMode.popover, .minimal, .compact] {
            m.config.menuBarMode = mode
            XCTAssertEqual(m.countdownCadence, .minute, "\(mode)")
            XCTAssertTrue(m.countdownTimerArmed, "\(mode)")
            XCTAssertEqual(m.countdownTimerInterval, 0, "\(mode)")
            XCTAssertEqual(try XCTUnwrap(m.countdownTimerFireDate).timeIntervalSinceNow, 33.05, accuracy: 1.5, "\(mode)")
        }

        // Switching back to Pills after advancing clock refreshes synchronously.
        h.clock.advance(5)
        m.config.menuBarMode = .pills
        XCTAssertEqual(m.countdownText, "1:59:28")
        XCTAssertEqual(m.countdownCadence, .second)
        XCTAssertEqual(m.countdownTimerInterval, 1.0)

        // End-time style disarms the timer in every mode via config.didSet.
        m.config.countdownStyle = .endTime
        XCTAssertEqual(m.countdownCadence, .none)
        XCTAssertFalse(m.countdownTimerArmed)
        XCTAssertEqual(m.countdownText, SessionMath.formatEndTime(try XCTUnwrap(m.session?.endsAt), now: h.clock.now))

        // Restoring remaining style while in Popover arms minute cadence, not 1 Hz.
        m.config.menuBarMode = .popover
        m.config.countdownStyle = .remaining
        XCTAssertEqual(m.countdownCadence, .minute)
        XCTAssertTrue(m.countdownTimerArmed)
        XCTAssertEqual(m.countdownTimerInterval, 0)

        await m.end(reason: .user)
    }

    func testMinuteCadenceUsesHourBoundaryForMultiDaySessionsAndDisarmsUnderOneMinute() async throws {
        let m = h.makeManager()
        m.config.menuBarMode = .popover
        await m.start(duration: 2 * 86400 + 30 * 60) // 2d 0h 30m -> "2d"
        XCTAssertEqual(m.remainingText, "2d")
        XCTAssertEqual(m.countdownCadence, .minute)
        XCTAssertTrue(m.countdownTimerArmed)
        XCTAssertEqual(m.countdownTimerInterval, 0)
        // Next transition is "2d" -> "1d 23h" in 30 minutes (~1800 s), not 60 s.
        XCTAssertEqual(try XCTUnwrap(m.countdownTimerFireDate).timeIntervalSinceNow, 1800.05, accuracy: 2.0)

        // In the final <1m window ("<1m"), no minute timer is needed before deadlineTimer.
        h.clock.advance(2 * 86400 + 29 * 60 + 20) // 40 s remaining
        m.refreshCountdown()
        XCTAssertEqual(m.remainingText, "<1m")
        XCTAssertFalse(m.countdownTimerArmed)

        // Switching to Pills (countdown shown) during the final minute arms 1 Hz for seconds.
        m.config.menuBarMode = .pills
        XCTAssertEqual(m.countdownCadence, .second)
        XCTAssertTrue(m.countdownTimerArmed)
        XCTAssertEqual(m.countdownTimerInterval, 1.0)
        XCTAssertEqual(m.countdownText, "0:00:40")

        await m.end(reason: .user)
    }

    // MARK: Compact panel open/close transitions

    func testCompactPanelOpenAndCloseTogglesBetween1HzAndMinuteCadence() async throws {
        _ = NSApplication.shared
        let m = h.makeManager()
        m.config.menuBarMode = .compact
        let clock = h.clock
        let controller = StatusItemController(
            manager: m, status: PlaceholderStatus(), showSettings: {},
            clock: { clock.now },
            appFocus: CompactDropdownController.AppFocus(
                frontmost: { nil }, isActive: { false }, hasKeyWindow: { false },
                activate: {}, yield: { _ in }
            )
        )
        defer { controller.closeCompactDropdown(returnFocus: false) }

        await m.start(duration: 2 * 3600)
        h.clock.advance(25)
        m.refreshCountdown()
        XCTAssertFalse(m.compactPanelOpen)
        XCTAssertEqual(m.countdownCadence, .minute)
        XCTAssertEqual(m.countdownTimerInterval, 0)
        XCTAssertEqual(m.remainingText, "1h 59m")

        // Advance clock while closed, then open Compact panel: must refresh
        // seconds synchronously before/on open and upgrade to 1 Hz.
        h.clock.advance(12)
        controller.iconTapped()
        let dropdown = try XCTUnwrap(controller.compactDropdown)
        if dropdown.isShown {
            XCTAssertTrue(m.compactPanelOpen)
            XCTAssertEqual(m.countdownText, "1:59:23")
            XCTAssertEqual(m.countdownCadence, .second)
            XCTAssertEqual(m.countdownTimerInterval, 1.0)

            // Closing the panel via external dismissal (onDismiss path: Esc,
            // outside click, window resign key) drops cadence back to minute.
            dropdown.close(returnFocus: false)
            XCTAssertFalse(m.compactPanelOpen)
            XCTAssertEqual(m.countdownCadence, .minute)
            XCTAssertTrue(m.countdownTimerArmed)
            XCTAssertEqual(m.countdownTimerInterval, 0)

            // Reopen and close via closeCompactDropdown() as well.
            h.clock.advance(5)
            controller.iconTapped()
            XCTAssertTrue(m.compactPanelOpen)
            XCTAssertEqual(m.countdownText, "1:59:18")
            XCTAssertEqual(m.countdownCadence, .second)
            controller.closeCompactDropdown(returnFocus: false)
            XCTAssertFalse(m.compactPanelOpen)
            XCTAssertEqual(m.countdownCadence, .minute)
            XCTAssertEqual(m.countdownTimerInterval, 0)
        } else {
            // Headless environment where the status button has no window:
            // verify direct setCompactPanelOpen transitions cleanly.
            m.setCompactPanelOpen(true)
            XCTAssertEqual(m.countdownText, "1:59:23")
            XCTAssertEqual(m.countdownCadence, .second)
            XCTAssertEqual(m.countdownTimerInterval, 1.0)
            m.setCompactPanelOpen(false)
            XCTAssertEqual(m.countdownCadence, .minute)
            XCTAssertTrue(m.countdownTimerArmed)
            XCTAssertEqual(m.countdownTimerInterval, 0)
        }

        await m.end(reason: .user)
    }

    func testSessionStartingWhileCompactPanelAlreadyOpenGets1HzImmediately() async throws {
        let m = h.makeManager()
        m.config.menuBarMode = .compact
        m.setCompactPanelOpen(true)
        XCTAssertEqual(m.countdownCadence, .none, "idle session has no timer even when panel is open")

        await m.start(duration: 3600)
        XCTAssertEqual(m.countdownCadence, .second)
        XCTAssertEqual(m.countdownTimerInterval, 1.0)

        m.setCompactPanelOpen(false)
        XCTAssertEqual(m.countdownCadence, .minute)
        XCTAssertEqual(m.countdownTimerInterval, 0)

        await m.end(reason: .user)
    }

    // MARK: Live 2h -> 1h 59m rollover accuracy

    func testTwoHourToOneHourFiftyNineMinuteRolloverFiresInOneSecondThenSleepsFiftyNineSeconds() async throws {
        let m = h.makeManager()
        m.config.menuBarMode = .popover
        await m.start(duration: 2 * 3600)

        XCTAssertEqual(m.remainingText, "2h")
        XCTAssertEqual(m.countdownCadence, .minute)
        XCTAssertTrue(m.countdownTimerArmed)
        XCTAssertEqual(m.countdownTimerInterval, 0)
        XCTAssertEqual(try XCTUnwrap(m.countdownTimerFireDate).timeIntervalSinceNow, 1.0, accuracy: 0.5)

        // Advance fake clock past the 2h boundary; the real one-shot timer on
        // RunLoop.main must fire ~1 s later, update remainingText to "1h 59m",
        // and re-arm for ~59 s instead of 1 s.
        h.clock.advance(1)
        let deadline = Date().addingTimeInterval(4)
        while m.remainingText == "2h", Date() < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(m.remainingText, "1h 59m")
        XCTAssertTrue(m.countdownTimerArmed)
        XCTAssertEqual(m.countdownTimerInterval, 0)
        XCTAssertEqual(try XCTUnwrap(m.countdownTimerFireDate).timeIntervalSinceNow, 59.05, accuracy: 2.0)
        XCTAssertEqual(try XCTUnwrap(m.countdownTimerTolerance), 1.0, accuracy: 0.001)

        await m.end(reason: .user)
    }

    func testNonWallClockMinuteBoundaryFiresOnRemainingDurationNotWallClockZero() async throws {
        // Start at :23 with 2m 0.2s remaining ("2m"). Next rollover is in ~0.25 s,
        // NOT at wall-clock :00 (37 s away).
        h.clock.now = Date(timeIntervalSince1970: 1_800_000_023)
        let m = h.makeManager()
        m.config.menuBarMode = .popover
        await m.start(duration: 120.2)
        XCTAssertEqual(m.remainingText, "2m")
        XCTAssertEqual(m.countdownTimerInterval, 0)
        XCTAssertEqual(try XCTUnwrap(m.countdownTimerFireDate).timeIntervalSinceNow, 0.25, accuracy: 0.2)

        h.clock.advance(0.3)
        let deadline = Date().addingTimeInterval(3)
        while m.remainingText == "2m", Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(m.remainingText, "1m")
        XCTAssertTrue(m.countdownTimerArmed)
        XCTAssertEqual(m.countdownTimerInterval, 0)
        XCTAssertEqual(try XCTUnwrap(m.countdownTimerFireDate).timeIntervalSinceNow, 59.95, accuracy: 2.0)

        await m.end(reason: .user)
    }

    // MARK: Display sleep/wake, lid pause, clock changes & popover open

    func testDisplaySleepAndWakePreservesMinuteCadence() async throws {
        let m = h.makeManager()
        m.config.menuBarMode = .popover
        await m.start(duration: 2 * 3600)
        h.clock.advance(15)
        m.refreshCountdown()
        XCTAssertEqual(m.remainingText, "1h 59m")
        XCTAssertEqual(m.countdownTimerInterval, 0)

        m.displaysAsleepChanged(true)
        XCTAssertEqual(m.countdownCadence, .none)
        XCTAssertFalse(m.countdownTimerArmed)

        h.clock.advance(120)
        XCTAssertEqual(m.remainingText, "1h 59m")

        m.displaysAsleepChanged(false)
        XCTAssertEqual(m.remainingText, "1h 57m")
        XCTAssertEqual(m.countdownCadence, .minute)
        XCTAssertTrue(m.countdownTimerArmed)
        XCTAssertEqual(m.countdownTimerInterval, 0)
        XCTAssertEqual(try XCTUnwrap(m.countdownTimerFireDate).timeIntervalSinceNow, 45.05, accuracy: 1.5)

        await m.end(reason: .user)
    }

    func testPausedCountdownNeverArmsOnPresentationOrPanelChanges() async throws {
        let m = h.makeManager()
        await m.start(duration: 2 * 3600)
        m.pauseCountdown()
        XCTAssertFalse(m.countdownTimerArmed)

        m.config.menuBarMode = .compact
        m.setCompactPanelOpen(true)
        m.config.showMenuBarCountdown = false
        m.config.menuBarMode = .pills
        m.config.showMenuBarCountdown = true
        m.displaysAsleepChanged(true)
        m.displaysAsleepChanged(false)
        XCTAssertFalse(m.countdownTimerArmed)

        m.resumeCountdown()
        XCTAssertTrue(m.countdownTimerArmed)
        XCTAssertEqual(m.countdownCadence, .second)

        await m.end(reason: .user)
    }

    func testClockAndTimezoneChangeRealignsMinuteTimer() async throws {
        let m = h.makeManager()
        m.config.menuBarMode = .popover
        let center = NotificationCenter()
        let observer = TimeChangeObserver(center: center) { m.refreshCountdown() }
        defer { withExtendedLifetime(observer) {} }

        await m.start(duration: 2 * 3600)
        h.clock.advance(10) // remaining 7190 -> next change in 50 s
        m.refreshCountdown()
        XCTAssertEqual(try XCTUnwrap(m.countdownTimerFireDate).timeIntervalSinceNow, 50.05, accuracy: 1.5)

        // System clock jumps forward 40 s (remaining 7150 -> next change in 10 s).
        h.clock.advance(40)
        center.post(name: .NSSystemClockDidChange, object: nil)
        XCTAssertEqual(try XCTUnwrap(m.countdownTimerFireDate).timeIntervalSinceNow, 10.05, accuracy: 1.5)

        // Clock jumps into <1m (disarms), then steps backward to 1m 30s (re-arms!).
        h.clock.advance(7120) // remaining 30 s
        center.post(name: .NSSystemTimeZoneDidChange, object: nil)
        XCTAssertEqual(m.remainingText, "<1m")
        XCTAssertFalse(m.countdownTimerArmed)

        h.clock.advance(-60) // remaining 90 s -> "1m", next change in 30 s
        center.post(name: .NSSystemClockDidChange, object: nil)
        XCTAssertEqual(m.remainingText, "1m")
        XCTAssertTrue(m.countdownTimerArmed)
        XCTAssertEqual(m.countdownTimerInterval, 0)
        XCTAssertEqual(try XCTUnwrap(m.countdownTimerFireDate).timeIntervalSinceNow, 30.05, accuracy: 1.5)

        await m.end(reason: .user)
    }

    func testOpenPopoverRefreshesCountdownSynchronously() async throws {
        _ = NSApplication.shared
        let m = h.makeManager()
        m.config.menuBarMode = .popover
        m.config.countdownStyle = .endTime
        let clock = h.clock
        let controller = StatusItemController(
            manager: m, status: PlaceholderStatus(), showSettings: {},
            clock: { clock.now },
            appFocus: CompactDropdownController.AppFocus(
                frontmost: { nil }, isActive: { false }, hasKeyWindow: { false },
                activate: {}, yield: { _ in }
            )
        )
        defer { controller.closePopover(returnFocus: false) }

        await m.start(duration: 2 * 3600)
        XCTAssertEqual(m.remainingText, "2h")
        XCTAssertFalse(m.countdownTimerArmed)

        h.clock.advance(10 * 60 + 5)
        XCTAssertEqual(m.remainingText, "2h", "endTime style does not tick")

        controller.openPopover()
        XCTAssertEqual(m.remainingText, "1h 49m", "opening the popover refreshes remainingText synchronously")

        await m.end(reason: .user)
    }

    // MARK: StatusItemController pending-start tick cadence

    func testPendingTickFollowsAdaptiveCadenceAcrossModesAndConfigChanges() async throws {
        _ = NSApplication.shared
        let m = h.makeManager()
        let clock = h.clock
        let controller = StatusItemController(
            manager: m, status: PlaceholderStatus(), showSettings: {},
            clock: { clock.now },
            appFocus: CompactDropdownController.AppFocus(
                frontmost: { nil }, isActive: { false }, hasKeyWindow: { false },
                activate: {}, yield: { _ in }
            )
        )
        defer {
            controller.closeCompactDropdown(returnFocus: false)
            controller.closePopover(returnFocus: false)
        }

        let gate = AsyncGate()
        h.backstop.armGate = gate
        controller.expand(mode: .start)
        controller.focus(.hours)
        XCTAssertTrue(controller.model.input.append(digit: 2, to: .hours))
        controller.commit()
        await gate.waitUntilStarted()

        // Default Pills with countdown shown -> 1 Hz repeating pendingTick.
        XCTAssertEqual(controller.model.phase, .starting)
        XCTAssertEqual(controller.pendingCadence, .second)
        XCTAssertTrue(controller.pendingTickArmed)
        XCTAssertEqual(controller.pendingTickInterval, 1.0)
        XCTAssertEqual(try XCTUnwrap(controller.pendingTickTolerance), 0.1, accuracy: 0.001)

        func waitFor(_ predicate: @escaping @MainActor () -> Bool) async -> Bool {
            let deadline = Date().addingTimeInterval(2)
            while !predicate(), Date() < deadline {
                try? await Task.sleep(for: .milliseconds(10))
            }
            return predicate()
        }

        // All presentation, countdown-style, and display-sleep changes update
        // the pending projection and timer cadence synchronously on @MainActor.
        m.config.showMenuBarCountdown = false
        XCTAssertEqual(controller.pendingCadence, .minute)
        XCTAssertTrue(controller.pendingTickArmed)
        XCTAssertEqual(controller.pendingTickInterval, 0)

        m.config.showMenuBarCountdown = true
        XCTAssertEqual(controller.pendingCadence, .second)
        XCTAssertEqual(controller.pendingTickInterval, 1.0)

        m.config.menuBarMode = .popover
        XCTAssertEqual(controller.model.pendingCountdown, "2h")
        XCTAssertEqual(controller.pendingCadence, .minute)
        XCTAssertEqual(controller.pendingTickInterval, 0)

        m.config.menuBarMode = .minimal
        XCTAssertEqual(controller.pendingCadence, .minute)
        XCTAssertEqual(controller.pendingTickInterval, 0)

        m.config.menuBarMode = .compact
        XCTAssertEqual(controller.pendingCadence, .minute)
        XCTAssertEqual(controller.pendingTickInterval, 0)

        // Open Compact panel while starting -> upgrades pendingTick to 1 Hz
        // and refreshes projected text synchronously; closing drops back.
        h.clock.advance(15)
        controller.iconTapped()
        if let dropdown = controller.compactDropdown, dropdown.isShown {
            XCTAssertEqual(controller.model.pendingCountdown, "1:59:45")
            XCTAssertEqual(controller.pendingCadence, .second)
            XCTAssertEqual(controller.pendingTickInterval, 1.0)
            dropdown.close(returnFocus: false)
            XCTAssertEqual(controller.pendingCadence, .minute)
            XCTAssertEqual(controller.pendingTickInterval, 0)
        }

        // Display sleep stops pendingTick synchronously; wake refreshes text
        // and restores minute cadence synchronously (not 1 Hz).
        m.displaysAsleepChanged(true)
        XCTAssertFalse(controller.pendingTickArmed)
        XCTAssertEqual(controller.pendingCadence, .none)
        h.clock.advance(45)
        m.displaysAsleepChanged(false)
        XCTAssertEqual(controller.model.pendingCountdown, "1:59:00")
        XCTAssertTrue(controller.pendingTickArmed)
        XCTAssertEqual(controller.pendingCadence, .minute)
        XCTAssertEqual(controller.pendingTickInterval, 0)

        // Lid open (`resumeCountdown`) also clears `displaysAsleep` and must
        // wake a sleeping pending start synchronously before display-wake fires.
        m.displaysAsleepChanged(true)
        XCTAssertFalse(controller.pendingTickArmed)
        h.clock.advance(15)
        m.resumeCountdown()
        XCTAssertFalse(m.displaysAsleep)
        XCTAssertEqual(controller.model.pendingCountdown, "1:58:45")
        XCTAssertTrue(controller.pendingTickArmed)
        XCTAssertEqual(controller.pendingCadence, .minute)
        XCTAssertEqual(controller.pendingTickInterval, 0)
        m.displaysAsleepChanged(false)
        XCTAssertTrue(controller.pendingTickArmed)

        // Switch to endTime -> disarmed synchronously.
        m.config.countdownStyle = .endTime
        XCTAssertFalse(controller.pendingTickArmed)
        XCTAssertEqual(controller.pendingCadence, .none)

        await gate.open()
        let settled = await waitFor { controller.model.phase == .running && !controller.pendingTickArmed }
        XCTAssertTrue(settled)
        await m.end(reason: .user)
    }

    /// S1 regression: formatting and timer scheduling must use one clock
    /// snapshot so crossing a minute or hour boundary between reads cannot
    /// show "2h" (or "1d") while scheduling the next wakeup 60 s (or 1 h) out.
    func testFormattingAndSchedulingShareOneClockReadAcrossBoundaries() async throws {
        _ = NSApplication.shared
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)

        // Pending 2h Popover start with a clock that advances 1 ms on every read.
        let pendingReads = Locked(0)
        let steppingPendingClock: @Sendable () -> Date = {
            let i = pendingReads.value
            pendingReads.value = i + 1
            return t0.addingTimeInterval(Double(i) * 0.001)
        }
        let m1 = h.makeManager()
        m1.config.menuBarMode = .popover
        let controller = StatusItemController(
            manager: m1, status: PlaceholderStatus(), showSettings: {},
            clock: steppingPendingClock,
            appFocus: CompactDropdownController.AppFocus(
                frontmost: { nil }, isActive: { false }, hasKeyWindow: { false },
                activate: {}, yield: { _ in }
            )
        )
        defer { controller.closePopover(returnFocus: false) }
        let gate = AsyncGate()
        h.backstop.armGate = gate
        controller.model.texts = [.hours: "2"]
        controller.commit()
        await gate.waitUntilStarted()

        XCTAssertEqual(controller.model.pendingCountdown, "2h")
        XCTAssertEqual(controller.pendingCadence, .minute)
        XCTAssertEqual(controller.pendingTickInterval, 0)
        // Must schedule the ~1 s initial drop, NOT ~60 s.
        XCTAssertEqual(try XCTUnwrap(controller.pendingTickFireDate).timeIntervalSinceNow, 1.0, accuracy: 0.5)

        await gate.open()
        let confirmDeadline = Date().addingTimeInterval(2)
        while controller.model.phase != .running, Date() < confirmDeadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        await m1.end(reason: .user)

        // Live refresh right on a 24h boundary: first clock read during refresh
        // sits on exact 86400 s ("1d"), second read would drop below 86400 s.
        let liveNow = Locked(t0)
        let advanceOnRead = Locked(false)
        let m2 = h.makeManager(clock: {
            let current = liveNow.value
            if advanceOnRead.value { liveNow.value = current.addingTimeInterval(0.001) }
            return current
        })
        m2.config.menuBarMode = .popover
        await m2.start(duration: 86400)
        advanceOnRead.value = true
        m2.refreshCountdown()
        XCTAssertEqual(m2.remainingText, "1d")
        XCTAssertEqual(m2.countdownTimerInterval, 0)
        // Must schedule the ~1 s rollover to "23h 59m", NOT ~60 s.
        XCTAssertEqual(try XCTUnwrap(m2.countdownTimerFireDate).timeIntervalSinceNow, 1.0, accuracy: 0.5)
        await m2.end(reason: .user)
    }

    /// S2 regression: clock and calendar/timezone notifications also refresh a
    /// pending projection and realign its one-shot timer synchronously.
    func testTimeChangeRefreshesPendingProjectionAndRealignsPendingTimer() async throws {
        _ = NSApplication.shared
        let m = h.makeManager()
        m.config.menuBarMode = .popover
        let clock = h.clock
        let controller = StatusItemController(
            manager: m, status: PlaceholderStatus(), showSettings: {},
            clock: { clock.now },
            appFocus: CompactDropdownController.AppFocus(
                frontmost: { nil }, isActive: { false }, hasKeyWindow: { false },
                activate: {}, yield: { _ in }
            )
        )
        defer { controller.closePopover(returnFocus: false) }
        let center = NotificationCenter()
        let observer = TimeChangeObserver(center: center) {
            m.refreshCountdown()
            controller.timeChanged()
        }
        defer { withExtendedLifetime(observer) {} }

        let gate = AsyncGate()
        h.backstop.armGate = gate
        controller.model.texts = [.hours: "2"]
        controller.commit()
        await gate.waitUntilStarted()
        XCTAssertEqual(controller.model.pendingCountdown, "2h")
        XCTAssertEqual(try XCTUnwrap(controller.pendingTickFireDate).timeIntervalSinceNow, 1.0, accuracy: 0.5)

        // Clock jumps forward 35 s -> pending text becomes "1h 59m" and the
        // one-shot timer realigns to ~25 s out.
        clock.advance(35)
        center.post(name: .NSSystemClockDidChange, object: nil)
        XCTAssertEqual(controller.model.pendingCountdown, "1h 59m")
        XCTAssertEqual(try XCTUnwrap(controller.pendingTickFireDate).timeIntervalSinceNow, 25.05, accuracy: 1.5)

        // End-time pending projection reformats when the day/timezone changes.
        m.config.countdownStyle = .endTime
        let deadline = Date().addingTimeInterval(2)
        while controller.pendingTickArmed, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        let endsAt = try XCTUnwrap(controller.model.pendingProjection?.endsAt)
        let beforeEndTime = controller.model.pendingCountdown
        // Jump clock back 24h so endsAt is now tomorrow (adds weekday).
        clock.advance(-86400)
        center.post(name: .NSCalendarDayChanged, object: nil)
        XCTAssertEqual(controller.model.pendingCountdown, SessionMath.formatEndTime(endsAt, now: clock.now))
        XCTAssertNotEqual(controller.model.pendingCountdown, beforeEndTime)
        XCTAssertFalse(controller.pendingTickArmed)

        await gate.open()
        let confirmDeadline = Date().addingTimeInterval(2)
        while controller.model.phase != .running, Date() < confirmDeadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        await m.end(reason: .user)
    }

    // MARK: Wakeup-rate accounting over 1 hour

    func testSimulatedOneHourWakeupCountDropsOverNinetyEightPercentInMinuteCadence() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)

        func countWakeups(duration: TimeInterval, window: TimeInterval) -> Int {
            let endsAt = t0.addingTimeInterval(duration)
            let horizon = t0.addingTimeInterval(window)
            var now = t0
            var fires = 0
            while let next = SessionMath.nextRemainingChange(endsAt: endsAt, after: now), next <= horizon {
                fires += 1
                now = next
            }
            return fires
        }

        // 1 Hz baseline: 3,600 wakeups/hr.
        // 2h session first hour: 1 s initial "2h -> 1h 59m" drop + 59 minute rollovers = 60
        // (or 61 including the boundary at +3600s depending on 0.05 s overshoot: 60 inside 3600 s).
        let twoHourFirstHour = countWakeups(duration: 2 * 3600, window: 3600)
        XCTAssertLessThanOrEqual(twoHourFirstHour, 61)
        XCTAssertGreaterThanOrEqual(twoHourFirstHour, 60)

        // 48h session first hour: initial 1 s "2d -> 1d 23h" drop + 0 or 1 hour rollover <= 2.
        let twoDayFirstHour = countWakeups(duration: 48 * 3600, window: 3600)
        XCTAssertLessThanOrEqual(twoDayFirstHour, 2)
        XCTAssertGreaterThanOrEqual(twoDayFirstHour, 1)

        // Steady-state 48h session (starting at 47h 30m): exactly 1 wakeup/hr.
        let twoDaySteadyHour = countWakeups(duration: 47 * 3600 + 30 * 60, window: 3600)
        XCTAssertEqual(twoDaySteadyHour, 1)

        // Final <1m window: 0 wakeups.
        XCTAssertEqual(countWakeups(duration: 59, window: 59), 0)
    }
}
