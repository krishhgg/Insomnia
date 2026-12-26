import XCTest
@testable import Insomnia

/// What counts as work, from files and process lists made up here.
final class WorkDetectionTests: XCTestCase {
    private let now = Date()
    private var folder = URL(fileURLWithPath: "/")
    private var millis: Int { Int(now.timeIntervalSince1970 * 1000) }

    /// Process 7 started before the files, 9 after them, no other runs.
    private func processes(running: Bool = true) -> AgentProcesses {
        let now = now
        return AgentProcesses(
            startTime: { $0 == 7 ? now - 100 : $0 == 9 ? now + 100 : nil }, isRunning: { _ in running })
    }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    private func claude(pid: Int = 7, status: String) -> AgentSession.State? {
        let text = #"{"sessionId":"a","pid":\#(pid),"status":"\#(status)","updatedAt":\#(millis)}"#
        return ClaudeSessions.parse(Data(text.utf8), processes: processes())?.state
    }

    func testClaudeStatus() {
        XCTAssertEqual(claude(status: "busy"), .working)
        XCTAssertEqual(claude(status: "idle"), .idle)
        XCTAssertEqual(claude(status: "something new"), .idle)
        XCTAssertNil(claude(pid: 8, status: "busy"), "the process is gone")
        XCTAssertNil(claude(pid: 9, status: "busy"), "another process has the pid now")
        XCTAssertNil(ClaudeSessions.parse(Data("{".utf8), processes: processes()))
    }

    func testCodexTurns() throws {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: now)
        let day = folder.appendingPathComponent(String(format: "%04d/%02d/%02d", c.year!, c.month!, c.day!))
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        let file = day.appendingPathComponent("rollout-x.jsonl")
        func line(_ type: String, _ payload: String) -> Data {
            Data((#"{"timestamp":"2026-12-27T00:00:00.123Z","type":"\#(type)","payload":{\#(payload)}}"# + "\n").utf8)
        }
        let started = line("event_msg", #""type":"task_started""#)
        let done = line("event_msg", #""type":"task_complete""#)
        try (line("session_meta", #""cwd":"/a/project""#) + started).write(to: file)
        var rollouts = CodexRollouts()
        XCTAssertEqual(rollouts.read(root: folder, processes: processes(), now: now).map(\.title), ["project"])

        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: done.prefix(30))
        XCTAssertEqual(rollouts.read(root: folder, processes: processes(), now: now).count, 1, "half a line is left alone")
        try handle.write(contentsOf: done.dropFirst(30))
        XCTAssertEqual(rollouts.read(root: folder, processes: processes(), now: now), [])
        try handle.write(contentsOf: started)
        XCTAssertEqual(rollouts.read(root: folder, processes: processes(), now: now).count, 1)
        XCTAssertEqual(rollouts.read(root: folder, processes: processes(running: false), now: now), [])
        XCTAssertEqual(rollouts.read(root: folder, processes: processes(), now: now + 3700), [], "silent for an hour")
    }

    func testOpenCodeStatusAndPlugin() throws {
        let text = #"{"pid":7,"updatedAt":\#(millis),"folder":"x","sessions":{"s":{"state":"busy","since":1}}}"#
        XCTAssertEqual(OpenCodeSessions.parse(Data(text.utf8), processes: processes()).map(\.state), [.working])
        let plugin = OpenCodePlugin(file: folder.appendingPathComponent("plugins/insomnia.js"), statusDirectory: folder)
        try plugin.install()
        XCTAssertTrue(plugin.isInstalled)
        try plugin.remove()
        XCTAssertFalse(plugin.isInstalled)
    }

    func testDownloadsCountWhileTheyGrow() throws {
        let safari = folder.appendingPathComponent("b.zip.download")
        try FileManager.default.createDirectory(at: safari, withIntermediateDirectories: true)
        for name in ["a.dmg.crdownload", "done.dmg", "b.zip.download/b.zip"] {
            try Data("x".utf8).write(to: folder.appendingPathComponent(name))
        }
        XCTAssertEqual(Downloads.read(directory: folder, now: Date()).map(\.title), ["a.dmg", "b.zip"])
        XCTAssertEqual(Downloads.read(directory: folder, now: Date() + 130), [], "paused")
    }

    private func title(_ words: String...) -> String? { TerminalJobs.title(name: "x", arguments: words) }

    func testTerminalCommandNames() {
        for waits in [["-zsh"], ["/bin/zsh", "-i"], ["claude"], ["vim", "a"], ["python3"]] {
            XCTAssertNil(TerminalJobs.title(name: "x", arguments: waits), "\(waits)")
        }
        XCTAssertEqual(title("npm install", "", ""), "npm install")
        XCTAssertEqual(title("node", "/opt/bin/npm", "install"), "npm install")
        XCTAssertEqual(title("docker", "build", "."), "docker build")
        XCTAssertEqual(TerminalJobs.title(name: "sudo", arguments: nil), "sudo")
    }

    func testTerminalCommandNamesLeaveOutSecrets() {
        XCTAssertEqual(title("curl", "-H", "Auth: SECRET", "https://x"), "curl")
        XCTAssertEqual(title("mysqldump", "--password=SECRET"), "mysqldump")
        XCTAssertEqual(title("tool", "SECRETtoken99"), "tool")
    }

    func testATerminalCommandCountsWhileItDoesSomething() {
        func row(_ pid: pid_t, _ parent: pid_t) -> ProcessRow {
            ProcessRow(pid: pid, parent: parent, group: pid, foreground: 60, tty: "ttys009", start: now, name: "make")
        }
        let table = [row(50, 1), row(60, 50)]
        var cpu = 0.0
        var jobs = TerminalJobs()
        func look(_ after: TimeInterval) -> [AgentSession] {
            jobs.read(now: now + after, table: table, usage: { _ in (cpu, 0) }, arguments: { $0 == 60 ? ["make", "all"] : ["-zsh"] })
        }
        XCTAssertEqual(look(0).map(\.title), ["make all"], "the shell behind it is not a command")
        for i in 1...60 {
            cpu += 0.1
            XCTAssertEqual(look(Double(i) * 10).map(\.state), [.working])
        }
        XCTAssertEqual(look(770).map(\.state), [.working])
        XCTAssertEqual(look(790).map(\.state), [.idle], "nothing done for three minutes")
        cpu += 5
        XCTAssertEqual(look(800).map(\.state), [.working])
    }

    @MainActor
    func testJumpScriptTakesOnlyATerminalName() {
        XCTAssertEqual(SessionJump.script(for: "com.apple.Terminal", tty: "ttys003")?.contains("\"/dev/ttys003\""), true)
        XCTAssertNil(SessionJump.script(for: "com.apple.Terminal", tty: "ttys0\" & x"))
        XCTAssertNil(SessionJump.script(for: "some.other.app", tty: "ttys003"))
    }
}
