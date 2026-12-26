import AppKit
import CoreServices
import Foundation
import Observation

/// Knows what works right now: coding agents, downloads, terminal commands
/// and the apps the user chose. macOS reports changes in the agents' own
/// folders (FSEvents). Terminal commands leave no file, so the process list
/// is read every ten seconds, a few milliseconds each time.
@MainActor
@Observable
final class AgentMonitor {
    /// Moves the agents' folders for a test run of the whole app.
    static let homeKey = "INSOMNIA_AGENTS_HOME"

    private(set) var sessions: [AgentSession] = []
    var working: [AgentSession] { sessions.filter { $0.state == .working } }

    /// Called after every read, changed or not.
    @ObservationIgnored var onRefresh: (@MainActor () -> Void)?
    @ObservationIgnored let openCodePlugin: OpenCodePlugin
    @ObservationIgnored private let claude: URL
    @ObservationIgnored private let codex: URL
    @ObservationIgnored private let openCode: URL
    @ObservationIgnored private let downloads: URL
    /// With downloads off their folder is never read, so macOS never asks.
    @ObservationIgnored var config: @MainActor () -> Config = { Config() }
    static let pulse: TimeInterval = 10
    @ObservationIgnored private var jobs = TerminalJobs()
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    @ObservationIgnored private let processes: AgentProcesses
    @ObservationIgnored private var rollouts = CodexRollouts()
    @ObservationIgnored private var stream: FSEventStreamRef?

    init(home: URL, appSupport: URL, processes: AgentProcesses = .live) {
        claude = home.appendingPathComponent(".claude/sessions", isDirectory: true)
        codex = home.appendingPathComponent(".codex/sessions", isDirectory: true)
        openCode = appSupport.appendingPathComponent("agents/opencode", isDirectory: true)
        downloads = home.appendingPathComponent("Downloads", isDirectory: true)
        openCodePlugin = OpenCodePlugin(
            file: home.appendingPathComponent(".config/opencode/plugins/insomnia.js"), statusDirectory: openCode)
        self.processes = processes
    }

    static func live(paths: Paths) -> AgentMonitor {
        let home = ProcessInfo.processInfo.environment[homeKey].map { URL(fileURLWithPath: $0, isDirectory: true) }
        return AgentMonitor(home: home ?? FileManager.default.homeDirectoryForCurrentUser, appSupport: paths.appSupport)
    }

    func start() {
        guard stream == nil else { return }
        var context = FSEventStreamContext()
        context.info = Unmanaged.passUnretained(self).toOpaque()
        // The stream is delivered on the main queue, and `stop` releases it
        // before the monitor goes away.
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            let monitor = Unmanaged<AgentMonitor>.fromOpaque(info).takeUnretainedValue()
            MainActor.assumeIsolated { monitor.refresh() }
        }
        // Two seconds of latency joins the bursts Codex writes into one read.
        // A folder that does not exist yet is reported once it appears.
        if let made = FSEventStreamCreate(
            nil, callback, &context, [claude.path, codex.path, openCode.path, downloads.path] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 2, FSEventStreamCreateFlags(kFSEventStreamCreateFlagWatchRoot)
        ) {
            FSEventStreamSetDispatchQueue(made, .main)
            if FSEventStreamStart(made) {
                stream = made
            } else {
                FSEventStreamInvalidate(made)
                FSEventStreamRelease(made)
                Log.error("agents are not watched: the file event stream did not start")
            }
        }
        let t = Timer(timeInterval: Self.pulse, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { if self?.config().followAgents == true { self?.refresh() } }
        }
        t.tolerance = 3
        RunLoop.main.add(t, forMode: .common)
        timer = t
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
        }
        refresh()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        observers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        observers = []
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
        sessions = []
    }

    func refresh() {
        let found = ClaudeSessions.read(directory: claude, processes: processes)
            + rollouts.read(root: codex, processes: processes, now: Date())
            + OpenCodeSessions.read(directory: openCode, processes: processes)
            + others()
        if found != sessions { sessions = found }
        onRefresh?()
    }

    static func word(_ s: AgentSession) -> String {
        switch (s.state, s.tool) {
        case (.needsYou, _): "needs you"
        case (.idle, _): "idle"
        case (.working, .download): "downloading"
        case (.working, .terminal): "running"
        case (.working, .app): "open"
        case (.working, _): "working"
        }
    }

    private func others() -> [AgentSession] {
        let config = config()
        guard config.followAgents else { return [] }
        var out = config.followDownloads ? Downloads.read(directory: downloads, now: Date()) : []
        if config.followTerminal { out += jobs.read(now: Date(), table: ProcessRow.all()) }
        for id in config.awakeApps {
            guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first else { continue }
            out.append(AgentSession(
                id: "app:\(id)", tool: .app, title: app.localizedName ?? id, state: .working, since: app.launchDate,
                pid: app.processIdentifier, bundleID: id))
        }
        return out
    }

    /// Working ones first, then those that wait for the user.
    static func ordered(_ sessions: [AgentSession]) -> [AgentSession] {
        func rank(_ s: AgentSession) -> Int { s.state == .working ? 0 : s.state == .needsYou ? 1 : 2 }
        return sessions.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }

    /// One menu line per session, the working ones first.
    static func lines(_ sessions: [AgentSession], now: Date = Date()) -> [StatusMenu.Item] {
        ordered(sessions)
            .map { s in
                let title = s.title.map { " \u{00B7} " + ($0.count > 40 ? $0.prefix(39) + "\u{2026}" : $0) } ?? ""
                let (mark, word, symbol) = switch s.state {
                case .working: ("\u{25CF}", word(s), "circle.fill")
                case .needsYou: ("\u{25D0}", "needs you", "questionmark.circle")
                case .idle: ("\u{25CB}", "idle", "circle")
                }
                let minutes = s.since.map { max(0, Int(now.timeIntervalSince($0) / 60)) } ?? 0
                let time = minutes == 0 ? "" : minutes < 60 ? " \(minutes)m" : " \(minutes / 60)h \(minutes % 60)m"
                return StatusMenu.Item(title: "\(mark) \(s.tool.name)\(title): \(word)\(time)", kind: .info, symbol: symbol)
            }
    }
}
