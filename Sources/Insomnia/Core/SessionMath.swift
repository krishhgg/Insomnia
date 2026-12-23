import Foundation

/// Pure session arithmetic. No clocks, no side effects.
enum SessionMath {
    /// Shortest session we accept.
    static let minimumDuration: TimeInterval = 60
    /// Calendar days ahead that a bare weekday still names the right day.
    private static let weekdayReachDays = 6

    /// Clamp a requested duration into `[minimumDuration, maxDuration]`.
    static func clamp(_ duration: TimeInterval, maxDuration: TimeInterval) -> TimeInterval {
        let upper = max(maxDuration, minimumDuration)
        return min(max(duration, minimumDuration), upper)
    }

    /// End time for a session starting at `start`.
    static func endsAt(start: Date, duration: TimeInterval, maxDuration: TimeInterval) -> Date {
        start.addingTimeInterval(clamp(duration, maxDuration: maxDuration))
    }

    /// Fresh session starting now.
    static func newSession(now: Date, duration: TimeInterval, maxDuration: TimeInterval) -> Session {
        Session(startedAt: now, endsAt: endsAt(start: now, duration: duration, maxDuration: maxDuration))
    }

    /// Push `endsAt` out by `extra` seconds, never past `now + maxDuration`.
    /// Extending an already-expired session restarts the countdown from `now`.
    static func extended(_ session: Session, by extra: TimeInterval, now: Date, maxDuration: TimeInterval) -> Session {
        let base = max(session.endsAt, now)
        let ceiling = now.addingTimeInterval(max(maxDuration, minimumDuration))
        let proposed = base.addingTimeInterval(max(extra, 0))
        let newEnd = min(proposed, ceiling)
        var s = session
        s.extensions.append(newEnd.timeIntervalSince(session.endsAt))
        s.endsAt = newEnd
        return s
    }

    /// Seconds from `now` to `endsAt`, floored at zero.
    static func remaining(until endsAt: Date, at now: Date) -> TimeInterval {
        max(endsAt.timeIntervalSince(now), 0)
    }

    static func isExpired(endsAt: Date, at now: Date) -> Bool {
        endsAt.timeIntervalSince(now) <= 0
    }

    /// Minute-granularity remaining time: "3d 2h", "2h 14m", "14m", "<1m".
    /// Zero secondary units are dropped ("2h", "3d"). Seconds are floored.
    static func formatRemaining(_ interval: TimeInterval) -> String {
        let totalMinutes = Int(max(interval, 0) / 60)
        if totalMinutes < 1 { return "<1m" }
        let days = totalMinutes / (24 * 60)
        let hours = (totalMinutes % (24 * 60)) / 60
        let minutes = totalMinutes % 60
        if days > 0 {
            return hours > 0 ? "\(days)d \(hours)h" : "\(days)d"
        }
        if hours > 0 {
            return minutes > 0 ? "\(hours)h \(minutes)m" : "\(hours)h"
        }
        return "\(minutes)m"
    }

    /// Live menu bar countdown, ticking every second in a fixed `shape`.
    ///
    /// Partial seconds round *up*, so a fresh 30-minute session opens on
    /// `30:00` and the text only reads all-zeros once the deadline is reached.
    /// Negative input is floored at zero. Minutes and seconds are always two
    /// digits; hours and days are never padded.
    static func formatCountdown(remaining: TimeInterval, shape: CountdownShape) -> String {
        let total = Int(max(remaining, 0).rounded(.up))
        let seconds = total % 60
        let minutes = (total / 60) % 60
        func clock(hours: Int) -> String {
            String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        switch shape {
        case .days:
            let days = total / 86400
            guard days > 0 else { return clock(hours: total / 3600) }
            return "\(days)d " + clock(hours: (total % 86400) / 3600)
        case .hours:
            return clock(hours: total / 3600)
        case .minutes:
            return String(format: "%02d:%02d", total / 60, seconds)
        }
    }

    /// The clock time a session ends at, in the system's 12 or 24 hour style.
    /// Another day adds the weekday ("Sat 03:00"), and a week or more away the
    /// date, since a bare weekday would then name the wrong day.
    static func formatEndTime(
        _ endsAt: Date,
        now: Date,
        calendar: Calendar = .autoupdatingCurrent,
        locale: Locale = .autoupdatingCurrent
    ) -> String {
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: endsAt)).day ?? 0
        switch days {
        // The same style the "5 minutes left" notification prints the end in.
        case ..<1: return endsAt.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, calendar: calendar, timeZone: calendar.timeZone))
        case 1...weekdayReachDays: return endsAt.formatted(style.weekday(.abbreviated).hour().minute())
        default: return endsAt.formatted(style.day().month(.abbreviated).hour().minute())
        }
    }

    /// What the menu bar countdown reads for a session that ends at `endsAt`.
    static func countdownText(
        endsAt: Date,
        shape: CountdownShape,
        style: CountdownStyle,
        now: Date,
        calendar: Calendar = .autoupdatingCurrent,
        locale: Locale = .autoupdatingCurrent
    ) -> String {
        switch style {
        case .remaining:
            formatCountdown(remaining: remaining(until: endsAt, at: now), shape: shape)
        case .endTime:
            formatEndTime(endsAt, now: now, calendar: calendar, locale: locale)
        }
    }

    /// Next wall-clock minute boundary at or after `now` (for the redraw timer).
    static func nextMinuteBoundary(after now: Date) -> Date {
        let t = now.timeIntervalSinceReferenceDate
        return Date(timeIntervalSinceReferenceDate: (floor(t / 60) + 1) * 60)
    }

    /// Next whole wall-clock second after `now` (for the 1 Hz countdown timer).
    static func nextSecondBoundary(after now: Date) -> Date {
        Date(timeIntervalSinceReferenceDate: floor(now.timeIntervalSinceReferenceDate) + 1)
    }

    /// Countdown timer cadence for the current menu bar presentation.
    ///
    /// Only Pills with the countdown shown and an open Compact panel display
    /// seconds. Every other remaining-time state keeps minute-level updates so
    /// Popover's bar/header and VoiceOver's eye accessibility value stay fresh
    /// without 1 Hz wakeups.
    static func countdownCadence(
        menuBarMode: Config.MenuBarMode,
        showMenuBarCountdown: Bool,
        countdownStyle: CountdownStyle,
        compactPanelOpen: Bool
    ) -> CountdownCadence {
        guard countdownStyle == .remaining else { return .none }
        if (menuBarMode == .pills && showMenuBarCountdown)
            || (menuBarMode == .compact && compactPanelOpen) {
            return .second
        }
        return .minute
    }

    /// Next moment after `now` at which `formatRemaining` produces a different
    /// string for a session ending at `endsAt`, or `nil` when it will not
    /// change again before expiry (`remaining < 60`, which reads `"<1m"`).
    ///
    /// `formatRemaining` floors `endsAt - now` to whole minutes under 24 hours
    /// and to whole hours at 24 hours or more. Transitions follow remaining
    /// duration rather than wall-clock `:00`: a fresh 2-hour session (`"2h"`)
    /// drops to `"1h 59m"` once time moves past the exact minute boundary, so
    /// an exact boundary steps 1 s; otherwise this schedules just past the next
    /// floor boundary.
    static func nextRemainingChange(endsAt: Date, after now: Date) -> Date? {
        let remaining = endsAt.timeIntervalSince(now)
        guard remaining.isFinite, remaining >= 60 else { return nil }
        let totalMinutes = Int(remaining / 60)
        guard totalMinutes >= 1 else { return nil }
        let floorBound: TimeInterval = totalMinutes >= 24 * 60
            ? TimeInterval((totalMinutes / 60) * 3600)
            : TimeInterval(totalMinutes * 60)
        let untilBoundary = max(remaining - floorBound, 0)
        let delay = untilBoundary < 1e-6 ? 1 : untilBoundary + 0.05
        return now.addingTimeInterval(delay)
    }

    /// Tolerance for a one-shot remaining-change timer: ~1 s on full minute or
    /// hour waits, tighter on short rollovers (like the 1 s `2h -> 1h 59m`
    /// drop) so they land promptly.
    static func remainingChangeTolerance(for delay: TimeInterval) -> TimeInterval {
        min(1.0, max(0.05, delay * 0.1))
    }
}

/// How often a live or projected countdown timer needs to wake the run loop.
enum CountdownCadence: Equatable, Sendable {
    /// No timer: idle, displays asleep, lid closed, or end-time style.
    case none
    /// 1 Hz repeating timer aligned to wall-clock seconds.
    case second
    /// One-shot timer aligned to the next `formatRemaining` rollover.
    case minute
}

/// Shape of the live menu bar countdown.
///
/// Chosen once from the session's initial duration and held for the whole
/// session so the status item keeps a stable width instead of jittering as
/// units drop off. The only mid-session change is `days` losing its day
/// component once fewer than 24 hours remain.
enum CountdownShape: Equatable, Sendable {
    /// `Nd H:MM:SS` while a day or more remains, then `H:MM:SS`.
    case days
    /// `H:MM:SS` for the whole session, even under an hour (`0:04:07`).
    case hours
    /// `MM:SS` for the whole session (`04:07`, `00:09`).
    case minutes

    init(initialDuration: TimeInterval) {
        if initialDuration >= 86400 {
            self = .days
        } else if initialDuration >= 3600 {
            self = .hours
        } else {
            self = .minutes
        }
    }
}
