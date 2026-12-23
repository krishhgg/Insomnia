import XCTest
@testable import Insomnia

/// Run the built CLI in a child process. The other end is the app's directory
/// watcher and session manager in this process, with the system services
/// replaced by Harness. No installed app or shared support folder is involved.
@MainActor
final class SessionCommandEndToEndTests: XCTestCase {
    private var h: Harness!
    private var manager: SessionManager!
    private let watcher = SessionCommandWatcher()

    override func setUp() async throws {
        // The CLI uses wall time. Store writes whole seconds.
        h = Harness(now: Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down)))
        let manager = h.makeManager()
        self.manager = manager
        await manager.reconcile()
        watcher.onRequest = { request in
            Task { await manager.serve(request) }
        }
        watcher.start(paths: manager.paths)
    }

    override func tearDown() async throws {
        watcher.stop()
        h.guardFake.throwOn = []
        await manager?.end(reason: .user)
        h.home.destroy()
    }

    @discardableResult
    private func runCLI(_ words: String..., status: Int32 = 0, line: UInt = #line) async throws -> String {
        // The sandbox matches canonical paths, including /private for /var.
        func canonicalPath(_ url: URL) throws -> String {
            try XCTUnwrap(url.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath)
        }
        let products = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
        let binary = try canonicalPath(products.appendingPathComponent("Insomnia"))
        let home = try canonicalPath(h.home.root)
        // Even if a regression ignores INSOMNIA_HOME or falls through to app
        // startup, the child must never write a real request or run system tools.
        let profile = """
        (version 1)
        (deny default)
        (allow file-read* sysctl-read)
        (allow process-exec (literal (param "CLI")))
        (allow file-write* (subpath (param "ROOT")))
        """
        let result = try await Shell.run("/usr/bin/env", [
            "-i", "INSOMNIA_HOME=\(home)", "PATH=/usr/bin:/bin",
            "/usr/bin/sandbox-exec", "-D", "CLI=\(binary)", "-D", "ROOT=\(home)", "-p", profile,
            binary, "--session"
        ] + words, timeout: 10)
        let output = String(result.stdout.prefix { !$0.isNewline })
        let action = words.joined(separator: " ")
        XCTAssertEqual(result.status, status, "\(action): \(output) \(result.stderr)", line: line)
        XCTAssertEqual(result.stdout, output + "\n", action, line: line)
        let files = try FileManager.default.contentsOfDirectory(atPath: h.home.root.path)
        XCTAssertEqual(files.filter { $0.hasPrefix("session-command.") }, [], "leftovers after \(action)", line: line)
        return output
    }

    // The CLI's clock keeps ticking, so only the deadline is fixed.
    private func assertRunning(_ output: String, until deadline: Date, line: UInt = #line) throws {
        let match = try XCTUnwrap(output.wholeMatch(of: /running until (\S+) \(.+ left\)/), output, line: line)
        XCTAssertEqual(ISO8601DateFormatter().date(from: String(match.1)), deadline, output, line: line)
    }

    private var menu: [StatusMenu.Item] {
        StatusItemController.menuItems(manager: manager, status: PlaceholderStatus())
    }

    func testStartExtendAndEndShareTheSessionWithTheMenu() async throws {
        manager.config.showMenuBarCountdown = false  // Show time left in the menu.
        let idle = try await runCLI("status")
        XCTAssertEqual(idle, "no session is running")

        let started = try await runCLI("start", "3600")
        let first = try XCTUnwrap(h.store.loadSession())
        XCTAssertEqual(first.endsAt, h.clock.now.addingTimeInterval(3600))
        try assertRunning(started, until: first.endsAt)
        XCTAssertTrue(menu.contains { $0.title == "Time left: 1h" })
        XCTAssertTrue(menu.contains { $0.kind == .endSession })
        XCTAssertTrue(h.guardFake.sleepDisabled)
        XCTAssertEqual(try h.store.loadState()?.sleepDisabledByUs, true)

        let refused = try await runCLI("start", "60", status: 1)
        XCTAssertTrue(refused.contains("already running"), refused)
        XCTAssertEqual(try h.store.loadSession(), first)

        let extended = try await runCLI("extend", "600")
        let current = try await runCLI("status")
        let second = try XCTUnwrap(h.store.loadSession())
        XCTAssertEqual(second.endsAt, first.endsAt.addingTimeInterval(600))
        try assertRunning(extended, until: second.endsAt)
        try assertRunning(current, until: second.endsAt)
        XCTAssertTrue(menu.contains { $0.title == "Time left: 1h 10m" })

        let ended = try await runCLI("end")
        XCTAssertEqual(ended, idle)
        XCTAssertFalse(menu.contains { $0.kind == .endSession })
        XCTAssertFalse(h.guardFake.sleepDisabled)
        XCTAssertNil(try h.store.loadSession())
        XCTAssertEqual(try h.store.loadState(), .clean)
    }

    func testFailedEndWarnsAndASecondEndRestoresSleep() async throws {
        try await runCLI("start", "3600")
        h.guardFake.throwOn = ["disablesleep 0"]
        let error = try await runCLI("end", status: 1)
        XCTAssertTrue(error.contains("could not restore sleep"), error)
        XCTAssertTrue(menu.contains { $0.kind == .warning && $0.title.contains(error) })
        let held = "Sleep still held with no session"
        XCTAssertTrue(menu.contains { $0.kind == .warning && $0.title == held })
        XCTAssertFalse(menu.contains { $0.kind == .endSession })
        XCTAssertNil(try h.store.loadSession())
        XCTAssertTrue(h.guardFake.sleepDisabled)
        XCTAssertEqual(try h.store.loadState()?.sleepDisabledByUs, true)

        h.guardFake.throwOn = []
        let retry = try await runCLI("end")
        XCTAssertEqual(retry, "no session is running")
        XCTAssertFalse(menu.contains { $0.title == held })
        XCTAssertFalse(h.guardFake.sleepDisabled)
        XCTAssertEqual(try h.store.loadState(), .clean)
    }
}
