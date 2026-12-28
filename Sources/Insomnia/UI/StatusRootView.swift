import SwiftUI

/// Everything drawn inside the status item: the mark, the three pill slots
/// while entering, or the countdown while a session runs or starts (unless
/// Settings turns the countdown off, which leaves the mark alone). Popover
/// style draws the eye and a short countdown only (`popoverBar`).
///
/// The layout here changes only on state the controller sets outside any
/// animation transaction (`slotsPresent`, `phase` and `startError`), and
/// reports its width once per such change; the controller writes the
/// status item's length to it once (`StatusWidthWriter`), decoupled from
/// this layout. Everything that animates inside (the pills staggering in and out,
/// the focus ring, the countdown and the ring coming and going) is scale,
/// offset and opacity. The Pills reveal compensates for the native item's
/// right-anchored resizing, so the eye glides while its controls unfold to
/// the right; native space is released only after the return settles.
struct StatusRootView: View {
    let model: MenuBarModel
    let manager: SessionManager
    let onTapIcon: () -> Void
    let onTapPill: (DurationInput.Field) -> Void
    let onTapCountdown: () -> Void
    let onHoldEnd: () -> Void
    let onWidthChange: (CGFloat) -> Void
    /// Whether the left button is physically down; a test replaces it.
    var buttonIsDown: () -> Bool = { NSEvent.pressedMouseButtons & 1 != 0 }
    /// Where the pointer is; a test replaces it.
    var pointerLocation: () -> CGPoint = { NSEvent.mouseLocation }
    /// VoiceOver's press on the eye in Pills and Compact, which has no
    /// mouse click. Nil sends it to `onTapIcon`.
    var onActivateIcon: (() -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotionEnv

    private var reduceMotion: Bool { reduceMotionEnv || Motion.reduceMotion }
    private var compact: Bool { manager.config.compactMode }
    private var minimal: Bool { manager.config.menuBarMode == .minimal }
    private var popover: Bool { manager.config.menuBarMode == .popover }
    /// Sleep is held right now (journal-backed), independent of the UI phase.
    private var isRunning: Bool { manager.isActive }
    /// Both, not either: the phase can lag the manager by a hop when a
    /// session ends, and that window must not offer an end ring and a
    /// countdown for a session that is already gone.
    private var showsRunningControls: Bool { model.phase.showsRunningControls && isRunning }
    /// A pending start shows its projected countdown; a confirmed session its
    /// live one. With the countdown turned off in Settings neither is drawn,
    /// nor the end ring beside it: the eye alone says a session is running,
    /// and the time left and End session are in the right-click menu.
    private var showsCountdown: Bool {
        manager.config.showMenuBarCountdown && (model.phase == .starting || showsRunningControls)
    }
    /// The eye opens the moment Enter starts a session, not when the manager
    /// confirms it: the blink is the first thing that answers the keystroke.
    /// A refused start closes it again with the pills coming back.
    /// It closes as soon as an end is asked for, as it opens for a start.
    private var eyeOpen: Bool { Self.eyeOpen(isRunning: isRunning, phase: model.phase) && !model.isEnding }

    /// The eye's size in the bar in Popover style, in points.
    static let eyeSize: CGFloat = 17
    /// Space either side of the eye: the item's highlight sits this far
    /// outside it, as it does around the system's own icons.
    static let sidePadding: CGFloat = 2.5
    /// The item's width with the eye alone: the eye and its padding.
    static let width: CGFloat = eyeSize + 2 * sidePadding

    /// The eye opens the moment a start is asked for, not when the manager
    /// confirms it: the blink is the first thing that answers the click.
    /// A refused start closes it again. Static so it can be pinned without
    /// a manager.
    static func eyeOpen(isRunning: Bool, phase: MenuBarModel.Phase) -> Bool {
        isRunning || phase == .starting
    }

    private var countdownText: String {
        Self.countdownText(pending: model.pendingCountdown, live: manager.countdownText, phase: model.phase)
    }

    /// What the countdown reads. A projection, when there is one, wins over
    /// the live text: an extension typed over a running session shows its
    /// new end at Enter, not when the manager confirms it. Static so the
    /// precedence can be pinned without a manager.
    static func countdownText(pending: String?, live: String, phase: MenuBarModel.Phase) -> String {
        if let pending { return pending }
        if !live.isEmpty { return live }
        // A start with no projection; should not happen but keeps the view total.
        return phase == .starting ? MenuBarModel.startingText : ""
    }

    var body: some View {
        if popover {
            popoverBar
        } else {
            styledBar
        }
    }

    private var styledBar: some View {
        HStack(spacing: DurationPillsView.spacing) {
            if minimal {
                MinimalStatusIcon(
                    model: model, manager: manager, reduceMotion: reduceMotion,
                    onTap: onTapIcon, onHold: onHoldEnd,
                    isPressed: buttonIsDown, pointer: pointerLocation
                )
            } else {
                icon
            }
            // What comes and goes with the layout carries its own animation
            // on its transition (`Motion.countdownTransition` and friends):
            // the branch switches outside any animation, and an
            // `.animation(_:value:)` on this container did not reach it.
            if !compact && !minimal && model.slotsPresent {
                DurationPillsView(model: model, reduceMotion: reduceMotion, onTap: onTapPill)
                if let error = model.startError {
                    startError(error)
                        .opacity(model.startErrorShown ? 1 : 0)
                        .animation(Motion.base(reduceMotion: reduceMotion), value: model.startErrorShown)
                }
            } else if !compact && !minimal && showsCountdown {
                SessionRunningControls(
                    text: countdownText, isStarting: model.phase == .starting,
                    // An eye that ends the session needs no ring beside it.
                    showEnd: showsRunningControls && !manager.config.eyeEndsSession, reduceMotion: reduceMotion,
                    style: manager.config.countdownStyle,
                    endsOnClick: manager.config.oneClickEnd,
                    isPressed: buttonIsDown, pointer: pointerLocation,
                    onTapCountdown: onTapCountdown, onHoldEnd: onHoldEnd
                )
            }
        }
        .padding(.leading, 6)
        // Never animated: `slotsPresent` can land in the same transaction as
        // a `withAnimation` (a refused start reopens the pills in one turn),
        // and an interpolated inset would report a width per frame.
        .animation(nil) { $0.padding(.trailing, !compact && !minimal && model.slotsPresent ? 8 : 6) }
        .frame(height: NSStatusBar.system.thickness)
        .fixedSize()
        .contentShape(Rectangle())
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            onWidthChange(width)
        }
        .modifier(StatusItemRevealEffect(
            reservedWidth: !compact && !minimal ? (model.widthMotion?.reservedWidth ?? 0) : 0,
            displayedWidth: !compact && !minimal ? (model.widthMotion?.displayedWidth ?? 0) : 0
        ))
        // The host is kept as wide as the widest content it has held, so the
        // content must sit at its leading edge rather than centred in it.
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Popover style

    /// The eye, closed while idle and open while sleep is held, and beside
    /// it the short countdown while a session runs or starts. Nothing in it
    /// takes a click: the status bar button under it does
    /// (`StatusHostingView.passesClicksThrough`), and opens the popover.
    private var popoverBar: some View {
        HStack(spacing: 4) {
            EyeMarkView(isRunning: eyeOpen, reduceMotion: reduceMotion, size: Self.eyeSize)
            if let text = popoverCountdown {
                Text(text)
                    .font(.system(size: 13, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    // Never animated, as in the other styles: see
                    // `Motion.countdownTick`.
                    .animation(Motion.countdownTick, value: text)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Insomnia")
        .accessibilityValue(Self.popoverAccessibilityValue(
            running: isRunning,
            starting: model.phase == .starting,
            style: manager.config.countdownStyle,
            remaining: manager.remainingText,
            endTime: manager.countdownText
        ))
        .padding(.horizontal, Self.sidePadding)
        .frame(height: NSStatusBar.system.thickness)
        .fixedSize()
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            onWidthChange(width)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The bar's countdown in Popover style, or nil for the eye alone.
    private var popoverCountdown: String? {
        guard showsCountdown else { return nil }
        let text = Self.countdownText(
            pending: model.pendingCountdown,
            live: Self.popoverLiveCountdown(style: manager.config.countdownStyle, remaining: manager.remainingText, endTime: manager.countdownText),
            phase: model.phase
        )
        return text.isEmpty ? nil : text
    }

    /// The live countdown Popover style shows: the time left to the minute
    /// ("2h 14m"), which changes once a minute, or the end time, which
    /// changes only with the session. Only the text the style shows is
    /// read: in the time-left style the manager's other text is H:MM:SS and
    /// changes every second, and reading it would redraw the bar every
    /// second. Static so it can be pinned without a manager.
    static func popoverLiveCountdown(
        style: CountdownStyle, remaining: @autoclosure () -> String, endTime: @autoclosure () -> String
    ) -> String {
        style == .endTime ? endTime() : remaining()
    }

    /// What VoiceOver reads on the Popover style's item. It carries the
    /// session whether or not the bar shows the countdown; in the end-time
    /// style that is the end time, which stays right without a redraw. Like
    /// `popoverLiveCountdown`, it reads the end time only in that style.
    static func popoverAccessibilityValue(
        running: Bool,
        starting: Bool,
        style: CountdownStyle,
        remaining: @autoclosure () -> String,
        endTime: @autoclosure () -> String
    ) -> String {
        if running {
            if style == .endTime {
                let end = endTime()
                if !end.isEmpty { return "Awake, ends at \(end)" }
            }
            let left = remaining()
            return left.isEmpty ? "Awake" : "Awake, \(left) left"
        }
        return starting ? "Starting session" : "Idle"
    }

    // MARK: Pills, Compact and Minimal

    /// A closed eye while idle; it opens while sleep is held, so the app
    /// visibly does something even when Low Power Mode is not showing.
    /// Without the countdown beside it, the eye carries the time left for
    /// VoiceOver, from the minute-granularity text so the bar is not
    /// redrawn every second for it.
    private var icon: some View {
        EyeMarkView(isRunning: eyeOpen, reduceMotion: reduceMotion)
            .frame(width: 20, height: 20)
            .contentShape(Rectangle())
            .phaseAnimator([CGFloat(1), reduceMotion ? 1 : 0.86, 1], trigger: model.iconBounce) { content, scale in
                content.scaleEffect(scale)
            } animation: { _ in
                Motion.snappy(reduceMotion: reduceMotion)
            }
            .onTapGesture(perform: onTapIcon)
            .accessibilityAction { (onActivateIcon ?? onTapIcon)() }
            .accessibilityLabel("Insomnia")
            .accessibilityAddTraits(.isButton)
            .accessibilityValue(eyeAccessibilityValue)
            .help(eyeHelp)
    }

    private var eyeHelp: String {
        if manager.config.eyeEndsSession, isRunning || model.phase == .starting { return "Click to stop" }
        if manager.config.oneClickStart, !isRunning {
            return "Click to stay awake for \(SettingsView.lengthLabel(manager.config.defaultPreset))"
        }
        return compact ? "Open Insomnia" : "Insomnia"
    }

    /// The time left when the bar shows no countdown beside the eye,
    /// otherwise the eye's state.
    private var eyeAccessibilityValue: String {
        let time = Self.eyeAccessibilityValue(
            showsCountdown: !compact && manager.config.showMenuBarCountdown,
            running: isRunning,
            style: manager.config.countdownStyle,
            remaining: manager.remainingText,
            endTime: manager.countdownText
        )
        if !time.isEmpty { return time }
        return isRunning ? "Keeping awake" : (model.phase == .starting ? "Starting" : "Inactive")
    }

    /// What VoiceOver reads on the eye when the bar shows no countdown.
    /// With the end time nothing ticks, so a time left would go stale; the
    /// end time stays right without a redraw. Static so it can be pinned
    /// without a view.
    static func eyeAccessibilityValue(
        showsCountdown: Bool,
        running: Bool,
        style: CountdownStyle,
        remaining: String,
        endTime: String
    ) -> String {
        guard !showsCountdown, running, !remaining.isEmpty else { return "" }
        if style == .endTime, !endTime.isEmpty { return "Ends at \(endTime)" }
        return StatusMenu.remainingLine(remaining)
    }

    /// The manager refused the start: say so next to the pills the value is
    /// still in. The full reason lives in the right-click menu.
    private func startError(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.system(size: 11, weight: .medium, design: .rounded))
            .labelStyle(.titleAndIcon)
            .foregroundStyle(Color(brand: BrandPalette.violet))
            .lineLimit(1)
            .fixedSize()
            .transition(Motion.errorTransition(reduceMotion: reduceMotion))
            .accessibilityLabel("Start failed")
    }
}
