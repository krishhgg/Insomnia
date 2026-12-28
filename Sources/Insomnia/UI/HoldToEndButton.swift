import SwiftUI

/// Press-and-hold "end session" control, shown while a session runs: to
/// the right of the countdown in the status item in Pills style, and in
/// the menu bar popover in Popover style.
///
/// A ring draws around the glyph for `Motion.holdDuration` while the mouse
/// is down; only a completed ring ends the session. Releasing early, or
/// dragging away, springs the ring back with no action, so a stray click
/// while reaching for the menu bar clock, or on the way to another popover
/// control, cannot kill a session.
///
/// With `endsOnClick` (Settings, "End a session with one click") letting go
/// on the ring ends the session too. Dragging away first still cancels.
struct HoldToEndButton: View {
    let reduceMotion: Bool
    var foreground: Color = .primary
    var isEnabled = true
    /// A click ends the session, not only a completed hold.
    var endsOnClick = false
    /// Native menu bar windows need AppKit to deliver the physical press.
    /// The original inline control keeps its existing SwiftUI gesture.
    var usesNativePointer = false
    /// A soft fill behind the ring under the pointer, like every other
    /// popover button's hover, shown at once. Only the popover turns it on;
    /// the rings in Pills and in the Compact panel have no hover fill.
    var hoverFill = false
    let action: () -> Void
    /// Whether the button is physically down. Checked when the ring closes,
    /// so a release just before the deadline cannot still end the session.
    var isPressed: () -> Bool = { NSEvent.pressedMouseButtons & 1 != 0 }
    /// Where the pointer is now, in screen points. Read when the hold begins
    /// and again when the ring closes.
    var pointer: () -> CGPoint = { NSEvent.mouseLocation }

    @State private var progress: CGFloat = 0
    /// Mouse is down and the ring is drawing.
    @State private var holding = false
    /// A press is in flight (even after it was cancelled by dragging away),
    /// so a single gesture never restarts the hold.
    @State private var pressed = false
    @State private var holdTask: Task<Void, Never>?
    /// Where the pointer was when the hold began.
    @State private var startPointer: CGPoint = .zero
    /// The pointer is over the ring. Read only with `hoverFill`.
    @State private var hovering = false

    private let ringDiameter: CGFloat = 18
    private let lineWidth: CGFloat = 1.6
    /// Moving the pointer this far cancels the hold, so a drag that happens
    /// to start on the button does not end the session.
    private let cancelDistance: CGFloat = 12

    var body: some View {
        ZStack {
            Circle()
                .fill(Color.primary.opacity(hoverFill && hovering ? DesignTokens.Hover.fill : 0))
            // The label colour, like the eye mark: the menu bar is light or
            // dark with the wallpaper, so a fixed white ring vanishes on a
            // light bar and a pale brand tint has no contrast there either.
            Circle()
                .stroke(foreground.opacity(0.25), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(Color.primary, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Image(systemName: "xmark")
                .font(.system(size: 7, weight: .bold))
                .foregroundStyle(foreground.opacity(0.85))
        }
        .frame(width: ringDiameter, height: ringDiameter)
        .scaleEffect(holding && !reduceMotion ? 1.12 : 1)
        .animation(Motion.snappy(reduceMotion: reduceMotion), value: holding)
        .frame(width: 20, height: 20)
        .contentShape(Rectangle())
        .onHover { if hoverFill { hovering = $0 } }
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    guard isEnabled else { return }
                    if !pressed {
                        pressed = true
                        begin()
                    } else if holding, hypot(value.translation.width, value.translation.height) > cancelDistance {
                        release()
                    }
                }
                .onEnded { _ in
                    pressed = false
                    guard holding else { return }
                    // A fast drag can be reported only by its release, so
                    // the pointer is checked here as when the ring closes.
                    if endsOnClick, isEnabled, pointerStayed() {
                        holdTask?.cancel()
                        fire()
                    } else {
                        release()
                    }
                },
            including: usesNativePointer ? .none : .all
        )
        .overlay {
            if usesNativePointer {
                StatusItemPressArea(
                    isEnabled: isEnabled, sessionActive: true,
                    onTap: { if endsOnClick, isEnabled { fire() } }, onHold: { if isEnabled { fire() } },
                    onPressedChange: nativePressChanged,
                    isPressed: isPressed, pointer: pointer
                )
                .frame(width: 20, height: 20)
                .accessibilityHidden(true)
            }
        }
        .help(endsOnClick ? "End the session" : "Hold to end the session")
        .accessibilityLabel("End session")
        .accessibilityHint(endsOnClick ? "" : "Press and hold")
        .accessibilityAction { if isEnabled { action() } }
        .onChange(of: isEnabled) { _, enabled in
            if !enabled { cancelHold() }
        }
        .onDisappear { cancelHold() }
    }

    private func cancelHold() {
        pressed = false
        release()
    }

    /// Mirror the native hit area's feedback without scheduling a second
    /// completion; AppKit owns its hold duration and cancellation state.
    private func nativePressChanged(_ down: Bool) {
        if down {
            guard isEnabled, !pressed else { return }
            pressed = true
            begin(armCompletion: false)
        } else {
            pressed = false
            if holding { release() }
        }
    }

    /// Start drawing the ring; the default gesture also arms its completion.
    private func begin(armCompletion: Bool = true) {
        holding = true
        startPointer = pointer()
        let duration = Motion.holdDuration
        withAnimation(.linear(duration: duration)) {
            progress = 1
        }
        holdTask?.cancel()
        holdTask = nil
        guard armCompletion else { return }
        holdTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled, holding, isEnabled else { return }
            // The drags that cancel a hold arrive from a poll, so a slide made
            // after the last poll has not been reported yet: look for it.
            guard isPressed(), pointerStayed() else {
                release()
                return
            }
            fire()
        }
    }

    private func pointerStayed() -> Bool {
        let now = pointer()
        return hypot(now.x - startPointer.x, now.y - startPointer.y) <= cancelDistance
    }

    /// Released or dragged away before the ring closed: no action.
    private func release() {
        holdTask?.cancel()
        holdTask = nil
        holding = false
        withAnimation(Motion.snappy(reduceMotion: reduceMotion)) {
            progress = 0
        }
    }

    private func fire() {
        holdTask = nil
        holding = false
        action()
        // The view normally leaves with the session; if it stays (nothing to
        // end), the ring settles back so a second hold starts clean.
        withAnimation(Motion.snappy(reduceMotion: reduceMotion)) {
            progress = 0
        }
    }
}
