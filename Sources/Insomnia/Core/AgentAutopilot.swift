import Foundation
import Observation

/// What the autopilot may do to the session, so its rules can be tested
/// without `pmset`.
@MainActor
protocol AgentSessionControlling: AnyObject {
    var session: Session? { get }
    var isEnding: Bool { get }
    func tryStart(duration: TimeInterval) async -> Bool
    func tryExtend(by extra: TimeInterval) async -> Bool
    @discardableResult func end(reason: EndReason) async -> EndOutcome
    var workHoldsScreen: Bool { get set }
}

extension SessionManager: AgentSessionControlling {}

/// Starts a session when a coding agent works and ends it when all are done.
///
/// The session is a short lease that is renewed while an agent works, never
/// an open end: if Insomnia dies, the recovery agent restores sleep when the
/// lease runs out.
@MainActor
@Observable
final class AgentAutopilot {
    static let lease: TimeInterval = 30 * 60
    /// Renewed once less than this is left. Above the five minutes at which
    /// the "5 minutes left" reminder fires.
    static let renewBelow: TimeInterval = 15 * 60
    /// How long every agent must be done before the session ends, so a quick
    /// next prompt does not end and start one.
    static let grace: TimeInterval = 60
    /// While an agent works or a session is ours: notices an agent that died
    /// without a word, and renews the lease. Nothing runs otherwise.
    static let tick: TimeInterval = 30

    /// Whether work should also hold the display on now: the setting is on
    /// and the lid is open.
    @ObservationIgnored var wantsScreen: () -> Bool = { false }
    @ObservationIgnored private weak var control: (any AgentSessionControlling)?
    private let isEnabled: () -> Bool
    private let workingCount: () -> Int
    private let refresh: () -> Void
    /// False when a floor rule would end the session at once.
    private let powerAllows: () -> Bool
    private let clock: () -> Date
    /// Remembers across a relaunch that the session on disk is ours.
    private let marker: URL?

    /// The start time of the session the autopilot answers for.
    private(set) var ownedStart: Date?
    /// A session ended while an agent worked, and not by us: the user, a
    /// floor or heat. Nothing starts again until every agent has stopped.
    @ObservationIgnored private(set) var standsDown = false
    @ObservationIgnored private var hadSession = false
    @ObservationIgnored private var quietSince: Date?
    @ObservationIgnored private var evaluating = false
    @ObservationIgnored private var timer: Timer?

    init(
        control: any AgentSessionControlling,
        isEnabled: @escaping () -> Bool,
        workingCount: @escaping () -> Int,
        refresh: @escaping () -> Void,
        powerAllows: @escaping () -> Bool,
        clock: @escaping () -> Date = { Date() },
        marker: URL? = nil
    ) {
        self.control = control
        self.isEnabled = isEnabled
        self.workingCount = workingCount
        self.refresh = refresh
        self.powerAllows = powerAllows
        self.clock = clock
        self.marker = marker
        if let marker, let text = try? String(contentsOf: marker, encoding: .utf8), let seconds = Double(text) {
            ownedStart = Date(timeIntervalSince1970: seconds)
        }
    }

    /// Whether the running session is the autopilot's. Session dates are
    /// saved in whole seconds.
    var ownsSession: Bool {
        guard let ownedStart, let session = control?.session else { return false }
        return abs(session.startedAt.timeIntervalSince(ownedStart)) < 1.5
    }

    /// Looks at the agents and the session and does the one thing due.
    func evaluate() async {
        guard !evaluating, let control else { return }
        evaluating = true
        defer {
            evaluating = false
            schedule()
        }
        syncScreen()
        guard !control.isEnding else { return }
        let working = workingCount() > 0
        let now = clock()
        if control.session == nil {
            if hadSession, working { standsDown = true }
            hadSession = false
            own(nil)
        }
        if !working { standsDown = false }

        guard isEnabled() else {
            // Switched off: a session of ours has no one left to end it.
            if ownsSession { await finish(control) }
            quietSince = nil
            // Switching it back on asks for it again, whatever ended before.
            standsDown = false
            return
        }
        guard let session = control.session else {
            quietSince = nil
            guard working, !standsDown, powerAllows() else { return }
            Log.info("agents: work started, keeping the Mac awake")
            if await control.tryStart(duration: Self.lease) {
                own(control.session?.startedAt)
                hadSession = control.session != nil
            } else {
                // Refused or failed; the menu shows why. Not retried on
                // every tick.
                standsDown = true
            }
            return
        }
        hadSession = true
        if working {
            quietSince = nil
            let left = session.remaining(at: now)
            // A session the user started is taken over only as it runs out.
            if left < Self.renewBelow, await control.tryExtend(by: Self.lease - left), !ownsSession {
                Log.info("agents: still working, taking over the session that was running out")
                own(session.startedAt)
            }
        } else if ownsSession {
            guard let quiet = quietSince else {
                quietSince = now
                return
            }
            if now.timeIntervalSince(quiet) >= Self.grace { await finish(control) }
        }
    }

    /// Called on a lid change too: a closed lid lets go of the display at
    /// once, so the panel can sleep.
    func syncScreen() {
        control?.workHoldsScreen = isEnabled() && workingCount() > 0 && wantsScreen()
    }

    private func finish(_ control: any AgentSessionControlling) async {
        Log.info("agents: none working, letting the Mac sleep")
        await control.end(reason: .agentsDone)
        quietSince = nil
        if control.session == nil {
            hadSession = false
            own(nil)
        }
    }

    private func own(_ start: Date?) {
        guard start != ownedStart else { return }
        ownedStart = start
        guard let marker else { return }
        if let start {
            do {
                try Data(String(start.timeIntervalSince1970).utf8).write(to: marker, options: .atomic)
            } catch {
                Log.error("agents: could not save \(marker.lastPathComponent): \(error.localizedDescription)")
            }
        } else {
            try? FileManager.default.removeItem(at: marker)
        }
    }

    /// The next look: after `tick`, or as the grace runs out if that is
    /// sooner. None while there is no work and no session of ours.
    private func schedule() {
        timer?.invalidate()
        timer = nil
        guard workingCount() > 0 || ownsSession else { return }
        let left = quietSince.map { Self.grace - clock().timeIntervalSince($0) } ?? Self.tick
        let t = Timer(timeInterval: min(Self.tick, max(left, 1)), repeats: false) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        t.tolerance = 2
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
}
