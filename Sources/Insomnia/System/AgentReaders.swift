import Darwin
import Foundation

/// One coding agent session or browser download on this Mac, as its own
/// files report it.
struct AgentSession: Equatable, Identifiable, Sendable {
    enum Tool: String, Codable, Sendable {
        case claude, codex, opencode, download, terminal, app

        var name: String {
            switch self {
            case .claude: "Claude Code"
            case .codex: "Codex"
            case .opencode: "OpenCode"
            case .download: "Download"
            case .terminal: "Terminal"
            case .app: "App"
            }
        }
    }

    enum State: Equatable, Sendable {
        case working
        /// Stopped at a question or a permission prompt: it cannot go on
        /// until someone answers, so it does not keep the Mac awake.
        case needsYou
        case idle
    }

    let id: String
    let tool: Tool
    /// The session's title or its folder's name.
    let title: String?
    let state: State
    /// When it entered `state`, if known.
    let since: Date?
    /// For `SessionJump`: the process, the file of a download, the app.
    var pid: pid_t?
    var file: URL?
    var bundleID: String?
}

/// Process questions the readers ask, behind closures so tests need no
/// real agent.
struct AgentProcesses: Sendable {
    /// When the process started; nil when no such process runs.
    var startTime: @Sendable (pid_t) -> Date?
    /// Whether any process with this executable name runs.
    var isRunning: @Sendable (_ name: String) -> Bool

    static let live = AgentProcesses(
        startTime: { pid in
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard pid > 0, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
            return Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec))
        },
        isRunning: { name in
            var pids = [pid_t](repeating: 0, count: 8192)
            let bytes = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
            guard bytes > 0 else { return false }
            var buffer = [CChar](repeating: 0, count: 256)
            return pids.prefix(Int(bytes)).contains { pid in
                guard pid > 0, proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { return false }
                let found = String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
                return found == name || found.hasPrefix(name + "-")
            }
        }
    )

    /// Whether `pid` is still the process that wrote a file at `written`.
    /// A process that started after that is another one under a reused pid.
    func wrote(_ pid: pid_t, at written: Date) -> Bool {
        guard let start = startTime(pid) else { return false }
        return start <= written.addingTimeInterval(5)
    }
}

/// Claude Code keeps `~/.claude/sessions/<pid>.json` with a `status` that is
/// `busy` through a turn and `idle` after it. The files are undocumented:
/// anything unexpected reads as no session, never as a working one. The
/// `.key` files beside them are not opened.
enum ClaudeSessions {
    static func read(directory: URL, processes: AgentProcesses) -> [AgentSession] {
        jsonFiles(in: directory).compactMap { file in
            guard let data = try? Data(contentsOf: file) else { return nil }
            return parse(data, processes: processes)
        }
    }

    static func parse(_ data: Data, processes: AgentProcesses) -> AgentSession? {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let id = o["sessionId"] as? String,
              let pid = (o["pid"] as? NSNumber)?.int32Value,
              let updated = millis(o["updatedAt"]) ?? millis(o["startedAt"]),
              processes.wrote(pid, at: updated)
        else { return nil }
        let status = o["status"] as? String
        let state: AgentSession.State
        if status == "busy" {
            state = .working
        } else if status?.hasPrefix("waiting") == true || o["waitingFor"] is String {
            state = .needsYou
        } else {
            state = .idle
        }
        return AgentSession(
            id: "claude:\(id)",
            tool: .claude,
            title: nonEmpty(o["name"]) ?? folder(o["cwd"]),
            state: state,
            since: millis(o["statusUpdatedAt"]) ?? updated,
            pid: pid
        )
    }

    static func jsonFiles(in directory: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }
            .sorted { $0.path < $1.path }
    }

    static func millis(_ value: Any?) -> Date? {
        (value as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }
    }

    static func nonEmpty(_ value: Any?) -> String? {
        guard let text = value as? String, !text.isEmpty else { return nil }
        return text
    }

    static func folder(_ value: Any?) -> String? {
        nonEmpty(value).map { ($0 as NSString).lastPathComponent }
    }
}

/// Codex appends each session to `~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl`.
/// A turn starts with a `task_started` event and stops with `task_complete`
/// or `turn_aborted`. Only bytes added since the last read are read.
struct CodexRollouts {
    /// A turn with no line for this long is taken as dead.
    static let staleAfter: TimeInterval = 60 * 60
    /// Rollouts older than this are not looked at when Insomnia starts.
    static let recent: TimeInterval = 24 * 3600

    private struct File {
        var offset: UInt64 = 0
        var rest = Data()
        var folder: String?
        var working = false
        var since: Date?
    }

    private var files: [URL: File] = [:]

    /// Reads the rollouts under `root` that changed. The day folders of today
    /// and yesterday, and any file already followed.
    mutating func read(root: URL, processes: AgentProcesses, now: Date) -> [AgentSession] {
        var dates: [URL: Date] = [:]
        for file in Self.recentFiles(root: root, now: now) + Array(files.keys) {
            let values = try? FileManager.default.attributesOfItem(atPath: file.path)
            if let modified = values?[.modificationDate] as? Date, now.timeIntervalSince(modified) < Self.recent {
                dates[file] = modified
            }
        }
        files = files.filter { dates[$0.key] != nil }
        for file in dates.keys { follow(file) }
        // Asked once, and only when a rollout says a turn is running.
        let mayWork = dates.contains { files[$0.key]?.working == true && now.timeIntervalSince($0.value) < Self.staleAfter }
        let running = mayWork && processes.isRunning("codex")
        return dates.sorted { $0.key.path < $1.key.path }.compactMap { url, modified in
            guard let file = files[url] else { return nil }
            let working = running && file.working && now.timeIntervalSince(modified) < Self.staleAfter
            // Codex says nothing when a session closes, so one that is not
            // working is left out rather than listed as open.
            guard working else { return nil }
            return AgentSession(
                id: "codex:\(url.deletingPathExtension().lastPathComponent)",
                tool: .codex, title: file.folder, state: .working, since: file.since)
        }
    }

    private mutating func follow(_ url: URL) {
        var file = files[url] ?? File()
        defer { files[url] = file }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? handle.close() }
        if let end = try? handle.seekToEnd(), end < file.offset { file = File() }
        guard (try? handle.seek(toOffset: file.offset)) != nil else { return }
        while let chunk = try? handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            file.offset += UInt64(chunk.count)
            file.rest.append(chunk)
            while let newline = file.rest.firstIndex(of: 0x0A) {
                Self.apply(Data(file.rest[file.rest.startIndex..<newline]), to: &file)
                file.rest = Data(file.rest[file.rest.index(after: newline)...])
            }
        }
    }

    private static let markers = ["session_meta", "task_started", "task_complete", "turn_aborted"].map { Data($0.utf8) }

    private static func apply(_ line: Data, to file: inout File) {
        // Most lines are long tool output; only the few that matter are parsed.
        guard markers.contains(where: { line.prefix(400).range(of: $0) != nil }),
              let o = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              let payload = o["payload"] as? [String: Any]
        else { return }
        let time = (o["timestamp"] as? String).flatMap {
            try? Date($0, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        }
        switch (o["type"] as? String, payload["type"] as? String) {
        case ("session_meta", _):
            file.folder = ClaudeSessions.folder(payload["cwd"])
        case ("event_msg", "task_started"):
            file.working = true
            file.since = time
        case ("event_msg", "task_complete"), ("event_msg", "turn_aborted"):
            file.working = false
            file.since = time
        default:
            break
        }
    }

    static func recentFiles(root: URL, now: Date, calendar: Calendar = .current) -> [URL] {
        [0, -1].flatMap { offset -> [URL] in
            guard let day = calendar.date(byAdding: .day, value: offset, to: now) else { return [] }
            let c = calendar.dateComponents([.year, .month, .day], from: day)
            let folder = root.appendingPathComponent(
                String(format: "%04d/%02d/%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0), isDirectory: true)
            return ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.lastPathComponent.hasPrefix("rollout-") && $0.pathExtension == "jsonl" }
        }
    }
}

/// Files a browser is still downloading into the Downloads folder. Browsers
/// give an unfinished file its own extension and rename it when it is done.
enum Downloads {
    /// Chromium browsers, Safari (a folder), Firefox, Opera.
    static let unfinished: Set<String> = ["crdownload", "download", "part", "opdownload"]
    /// One that has not grown for this long is paused or abandoned.
    static let staleAfter: TimeInterval = 2 * 60

    static func read(directory: URL, now: Date) -> [AgentSession] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .creationDateKey]
        func modified(_ url: URL) -> Date? { try? url.resourceValues(forKeys: Set(keys)).contentModificationDate }
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)) ?? []
        return files.filter { unfinished.contains($0.pathExtension) }.sorted { $0.path < $1.path }.compactMap { file in
            // Safari's folder keeps its own date while the file in it grows.
            let inside = file.pathExtension == "download"
                ? (try? FileManager.default.contentsOfDirectory(at: file, includingPropertiesForKeys: keys)) ?? [] : []
            guard let last = ([file] + inside).compactMap(modified).max(), now.timeIntervalSince(last) < staleAfter else { return nil }
            return AgentSession(
                id: "download:\(file.lastPathComponent)", tool: .download,
                title: file.deletingPathExtension().lastPathComponent, state: .working,
                since: try? file.resourceValues(forKeys: Set(keys)).creationDate, file: file)
        }
    }
}

/// OpenCode keeps no status file, so a small plugin writes one per OpenCode
/// process: `{"pid":1,"updatedAt":ms,"sessions":{"<id>":{"state":"busy","since":ms}},"folder":"x"}`.
enum OpenCodeSessions {
    static func read(directory: URL, processes: AgentProcesses) -> [AgentSession] {
        ClaudeSessions.jsonFiles(in: directory).flatMap { file -> [AgentSession] in
            guard let data = try? Data(contentsOf: file) else { return [] }
            return parse(data, processes: processes)
        }
    }

    static func parse(_ data: Data, processes: AgentProcesses) -> [AgentSession] {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let pid = (o["pid"] as? NSNumber)?.int32Value,
              let updated = ClaudeSessions.millis(o["updatedAt"]),
              processes.wrote(pid, at: updated),
              let sessions = o["sessions"] as? [String: [String: Any]]
        else { return [] }
        return sessions.sorted { $0.key < $1.key }.map { id, session in
            AgentSession(
                id: "opencode:\(id)", tool: .opencode,
                title: ClaudeSessions.nonEmpty(o["folder"]),
                state: session["state"] as? String == "busy" ? .working : .idle,
                since: ClaudeSessions.millis(session["since"]), pid: pid)
        }
    }
}

/// The OpenCode plugin file: written and removed by the Settings switch only.
struct OpenCodePlugin {
    let file: URL
    let statusDirectory: URL

    var isInstalled: Bool { FileManager.default.fileExists(atPath: file.path) }

    func install() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(Self.source(statusDirectory: statusDirectory.path).utf8).write(to: file, options: .atomic)
    }

    func remove() throws {
        if isInstalled { try FileManager.default.removeItem(at: file) }
    }

    /// `server` is the OpenCode 1.x plugin API and `setup` the 2.x one; each
    /// version ignores the other's key. A failure in here never reaches
    /// OpenCode.
    static func source(statusDirectory: String) -> String {
        let encoded = (try? JSONEncoder().encode(statusDirectory)).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
        return """
        // Written by Insomnia (Settings > Automatic). Tells Insomnia which
        // OpenCode sessions are working, so the Mac stays awake only for those.
        import { mkdirSync, renameSync, rmSync, writeFileSync } from "node:fs"
        import { basename } from "node:path"

        const dir = \(encoded)
        const file = `${dir}/${process.pid}.json`
        const sessions = {}

        const save = () => {
          try {
            mkdirSync(dir, { recursive: true })
            const body = { pid: process.pid, updatedAt: Date.now(), folder: basename(process.cwd()), sessions }
            writeFileSync(`${file}.tmp`, JSON.stringify(body))
            renameSync(`${file}.tmp`, file)
          } catch {}
        }
        const set = (id, state) => {
          if (!id || sessions[id]?.state === state) return
          sessions[id] = { state, since: Date.now() }
          save()
        }
        const drop = (id) => {
          if (id && delete sessions[id]) save()
        }
        process.on("exit", () => {
          try { rmSync(file, { force: true }) } catch {}
        })

        export default {
          id: "insomnia",
          server: async () => ({
            event: async ({ event }) => {
              if (event.type === "session.deleted") return drop(event.properties?.info?.id)
              if (event.type !== "session.status") return
              // "retry" is still work: OpenCode tries again by itself.
              set(event.properties?.sessionID, event.properties?.status?.type === "idle" ? "idle" : "busy")
            }
          }),
          setup: async (ctx) => {
            const stop = new AbortController()
            const types = [
              "session.execution.started", "session.execution.succeeded",
              "session.execution.failed", "session.execution.interrupted", "session.deleted"
            ]
            void (async () => {
              for await (const event of ctx.event.subscribe({ types, signal: stop.signal })) {
                const id = event.data?.sessionID
                if (event.type === "session.deleted") drop(id)
                else set(id, event.type === "session.execution.started" ? "busy" : "idle")
              }
            })().catch(() => {})
            return () => stop.abort()
          }
        }

        """
    }
}
