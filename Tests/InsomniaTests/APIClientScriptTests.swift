import Darwin
import Foundation
import XCTest
@testable import Insomnia

/// Behavioural tests ensuring scripts/install.sh and scripts/uninstall.sh
/// ignore Kong's Insomnia API client while still refusing when this app runs.
final class APIClientScriptTests: ScriptFixtureTestCase {
    // MARK: - Kong's Insomnia API client

    /// Kong's Insomnia API client runs an executable named Insomnia too, so
    /// `pgrep -x Insomnia` finds it. This is its pid.
    private static let apiClientPid = 7002
    private var clientPid: Int { Self.apiClientPid }

    /// The check each script makes of a pid pgrep printed. Kong's client,
    /// and only it, passes (codesign exits 0).
    private func verifyCall(_ pid: Int) -> String {
        "codesign --verify -R=\(ScriptFixture.apiClientRequirement) \(pid)"
    }

    private var ignoredLine: String {
        "Ignoring pid \(clientPid): it is Kong's Insomnia API client (com.insomnia.app, team FX44YY62GV), not this app."
    }

    private func count(_ line: String, in text: String) -> Int {
        text.components(separatedBy: line).count - 1
    }

    private struct NonClientProcessCase: Sendable {
        let label: String
        let setUp: @Sendable (ScriptFixture) throws -> Void
    }

    /// A process named Insomnia that codesign does not pass as Kong's
    /// client, each set up in a fresh fixture. Every one counts as this app.
    private static let processesThatCountAsThisApp: [NonClientProcessCase] = {
        let process: (Int32?) -> @Sendable (ScriptFixture) throws -> Void = { status in
            { try $0.insomniaProcesses([(apiClientPid, status)]) }
        }
        return [
            // codesign checks the code a process runs, not its argv[0]: this
            // app, ad hoc signed, does not meet the requirement even when
            // started with argv[0] set to Kong's path, and neither does code
            // with another identifier or team or a certificate Apple did not
            // issue.
            NonClientProcessCase(label: "this app, also under Kong's path: requirement not met (exit 3)", setUp: process(3)),
            NonClientProcessCase(label: "a signature that does not verify (exit 1)", setUp: process(1)),
            NonClientProcessCase(label: "another codesign error (exit 2)", setUp: process(2)),
            NonClientProcessCase(label: "a codesign that fails", setUp: { f in
                try f.insomniaProcesses([(apiClientPid, 0)])
                f.setMode("codesign-pid", "fail")
            }),
            NonClientProcessCase(label: "a pid codesign does not find", setUp: process(nil)),
            NonClientProcessCase(label: "pgrep printing no pid", setUp: { try $0.insomniaProcesses([]) }),
        ]
    }()

    /// With only the API client running there is nothing to quit: uninstall
    /// sends no quit, names the pid it ignores once, and removes everything.
    /// Every check (the quit step, under the lock, before the removal) finds
    /// the client and ignores it.
    func testUninstallIgnoresTheInsomniaAPIClient() throws {
        try fx.installMachinery()
        try fx.writeState(#"{"sleepDisabledByUs":true,"lowPowerSetByUs":false,"frozenProcesses":[],"dockerFrozen":false}"#)
        try fx.insomniaProcesses([(clientPid, 0)])
        fx.setMode("pgrep", "0\n")   // the client runs the whole time

        let r = try fx.run(fx.uninstall)

        XCTAssertEqual(r.status, 0, r.stderr + r.stdout)
        let calls = fx.calls()
        XCTAssertFalse(calls.contains { $0.hasPrefix("osascript") }, "nothing of this app to quit: \(calls)")
        XCTAssertEqual(calls.filter { $0.hasPrefix("pgrep") }.count, 3, "\(calls)")
        XCTAssertEqual(calls.filter { $0 == verifyCall(clientPid) }.count, 3, "\(calls)")
        XCTAssertEqual(count(ignoredLine, in: r.stdout), 1, r.stdout)
        XCTAssertTrue(calls.contains("sudo -n \(fx.fakePmset) -a disablesleep 0"), "\(calls)")
        XCTAssertTrue(calls.contains("sudo rm -f \(fx.sudoers.path)"), "\(calls)")
        XCTAssertFalse(fx.exists(fx.plist))
        XCTAssertFalse(fx.exists(fx.sudoers))
        XCTAssertFalse(fx.exists(fx.app))
        XCTAssertFalse(r.stderr.contains("still running"), r.stderr)
    }

    /// The client beside this app does not hide this app: the quit request
    /// goes out, and an app that keeps running still stops the uninstall.
    func testUninstallStillRefusesWhenThisAppRunsBesideTheAPIClient() throws {
        try fx.installMachinery()
        try fx.writeState(#"{"sleepDisabledByUs":true,"lowPowerSetByUs":false,"frozenProcesses":[],"dockerFrozen":false}"#)
        try fx.insomniaProcesses([(clientPid, 0), (fx.appPid, 3)])
        fx.setMode("pgrep", "0\n")   // both run, and both stay

        let r = try fx.run(fx.uninstall)

        XCTAssertEqual(r.status, 1, r.stderr + r.stdout)
        let calls = fx.calls()
        XCTAssertTrue(calls.contains { $0.hasPrefix("osascript") }, "\(calls)")
        XCTAssertTrue(calls.contains(verifyCall(fx.appPid)), "\(calls)")
        XCTAssertFalse(calls.contains { $0.hasPrefix("sudo") || $0.hasPrefix("launchctl") }, "\(calls)")
        XCTAssertTrue(r.stderr.contains("Insomnia is still running (it may be refusing to quit until its own recovery finishes)."), r.stderr)
        XCTAssertTrue(r.stderr.contains("Nothing was removed."), r.stderr)
        XCTAssertEqual(count(ignoredLine, in: r.stdout), 1, r.stdout)
        XCTAssertTrue(fx.exists(fx.plist))
        XCTAssertTrue(fx.exists(fx.sudoers))
        XCTAssertEqual(try fx.stateJSON()["sleepDisabledByUs"] as? Bool, true)
    }

    /// A process codesign does not pass as the client counts as this app:
    /// uninstall asks it to quit and stops.
    func testUninstallCountsAProcessItCannotTellApartAsThisApp() throws {
        struct Outcome: Sendable {
            let label: String
            let status: Int32
            let stdout: String
            let stderr: String
            let calls: [String]
            let plistExists: Bool
            let sudoersExists: Bool
        }
        let outcomes = try runConcurrently(Self.processesThatCountAsThisApp) { c -> Outcome in
            let f = try ScriptFixture()
            defer { f.destroy() }
            try f.installMachinery()
            try f.writeState(#"{"sleepDisabledByUs":true,"lowPowerSetByUs":false,"frozenProcesses":[],"dockerFrozen":false}"#)
            try c.setUp(f)
            f.setMode("pgrep", "0\n")

            let r = try f.run(f.uninstall)
            return Outcome(
                label: c.label,
                status: r.status,
                stdout: r.stdout,
                stderr: r.stderr,
                calls: f.calls(),
                plistExists: f.exists(f.plist),
                sudoersExists: f.exists(f.sudoers)
            )
        }
        for o in outcomes {
            XCTAssertEqual(o.status, 1, "\(o.label): " + o.stderr + o.stdout)
            XCTAssertTrue(o.calls.contains { $0.hasPrefix("osascript") }, "\(o.label): \(o.calls)")
            XCTAssertFalse(o.calls.contains { $0.hasPrefix("sudo") || $0.hasPrefix("launchctl") }, "\(o.label): \(o.calls)")
            XCTAssertFalse(o.calls.contains("codesign BAD-REQUIREMENT"), "\(o.label): \(o.calls)")
            XCTAssertTrue(o.stderr.contains("Insomnia is still running"), "\(o.label): \(o.stderr)")
            XCTAssertTrue(o.stderr.contains("Nothing was removed."), "\(o.label): \(o.stderr)")
            XCTAssertFalse(o.stdout.contains("Ignoring pid"), "\(o.label): \(o.stdout)")
            XCTAssertTrue(o.plistExists, o.label)
            XCTAssertTrue(o.sudoersExists, o.label)
        }
    }

    /// The check under the lock ignores the client the same way: it was
    /// not running at the quit step and started before the lock was taken.
    func testUninstallIgnoresTheAPIClientStartedBeforeTheLock() throws {
        try fx.installMachinery()
        try fx.writeState(#"{"sleepDisabledByUs":true,"lowPowerSetByUs":false,"frozenProcesses":[],"dockerFrozen":false}"#)
        try fx.insomniaProcesses([(clientPid, 0)])
        fx.setMode("pgrep", "1\n0\n")   // none at the quit step, then the client

        let r = try fx.run(fx.uninstall)

        XCTAssertEqual(r.status, 0, r.stderr + r.stdout)
        let calls = fx.calls()
        XCTAssertFalse(calls.contains { $0.hasPrefix("osascript") }, "\(calls)")
        XCTAssertEqual(calls.filter { $0 == verifyCall(clientPid) }.count, 2, "\(calls)")
        XCTAssertEqual(count(ignoredLine, in: r.stdout), 1, r.stdout)
        XCTAssertFalse(r.stderr.contains("started again"), r.stderr)
        XCTAssertTrue(calls.contains("sudo rm -f \(fx.sudoers.path)"), "\(calls)")
        XCTAssertFalse(fx.exists(fx.plist))
    }

    /// A `codesign --verify` that does not answer under the lock does not
    /// show the pid is the client: it counts as this app, the call is
    /// stopped, and uninstall exits before the backstop runs and lets go of
    /// the lock.
    func testUninstallCountsACodesignThatDoesNotAnswerUnderTheLockAsThisApp() throws {
        try fx.installMachinery()
        try fx.writeState(#"{"sleepDisabledByUs":true,"lowPowerSetByUs":false,"frozenProcesses":[],"dockerFrozen":false}"#)
        try fx.insomniaProcesses([(clientPid, 0)])
        fx.setMode("pgrep", "1\n0\n")   // none at the quit step, then the client
        fx.setMode("codesign-pid", "hang")

        let started = Date()
        let r = try fx.run(fx.uninstall)
        let elapsed = Date().timeIntervalSince(started)

        XCTAssertEqual(r.status, 1, r.stderr + r.stdout)
        XCTAssertLessThan(elapsed, 30)
        XCTAssertTrue(r.stderr.contains("Insomnia started again; quit it and rerun. Nothing was removed."), r.stderr)
        XCTAssertFalse(r.stdout.contains("Ignoring pid"), r.stdout)
        let calls = fx.calls()
        XCTAssertTrue(calls.contains(verifyCall(clientPid)), "\(calls)")
        XCTAssertTrue(calls.contains("codesign FD9-OPEN"), "\(calls)")
        XCTAssertTrue(fx.hungProcessGone("codesign", within: 0))
        XCTAssertFalse(calls.contains { $0.hasPrefix("sudo") || $0.hasPrefix("launchctl") }, "\(calls)")
        XCTAssertEqual(try fx.stateJSON()["sleepDisabledByUs"] as? Bool, true)
        XCTAssertTrue(fx.exists(fx.plist))
        XCTAssertTrue(try fx.lockIsFree())
    }

    /// With only the API client running, install sends no quit and does not
    /// wait: pgrep runs once before the lock and once under it, each check
    /// ignores the client, and the new build is installed.
    func testInstallIgnoresTheInsomniaAPIClient() throws {
        try writePreviousPair()
        try fx.insomniaProcesses([(clientPid, 0)])
        fx.setMode("pgrep", "0\n")   // the client runs the whole time

        let r = try fx.run(fx.installRedirected, extraEnvironment: ["USER": "tester"])

        XCTAssertEqual(r.status, 0, r.stderr + r.stdout)
        let calls = fx.calls()
        XCTAssertFalse(calls.contains { $0.hasPrefix("osascript") }, "nothing of this app to quit: \(calls)")
        XCTAssertFalse(r.stdout.contains("quitting it first"), r.stdout)
        XCTAssertEqual(calls.filter { $0.hasPrefix("pgrep") }.count, 2, "no wait for the client to exit: \(calls)")
        XCTAssertEqual(calls.filter { $0 == verifyCall(clientPid) }.count, 2, "\(calls)")
        XCTAssertEqual(count(ignoredLine, in: r.stdout), 1, r.stdout)
        XCTAssertEqual(try fx.installedBinaryFirstLine(), "#!/bin/bash", "the new bundle is installed")
        XCTAssertTrue(try fx.lockIsFree())
    }

    /// The client beside this app does not hide this app: the quit request
    /// goes out, and an app that keeps running still stops the install with
    /// the sudoers rule installed and nothing else touched.
    func testInstallStillStopsWhenThisAppRunsBesideTheAPIClient() throws {
        try writePreviousPair()
        try fx.insomniaProcesses([(clientPid, 0), (fx.appPid, 3)])
        fx.setMode("pgrep", "0\n")   // both run, and both stay

        let r = try fx.run(fx.installRedirected, extraEnvironment: ["USER": "tester"])

        XCTAssertEqual(r.status, 1, r.stderr + r.stdout)
        let calls = fx.calls()
        XCTAssertTrue(calls.contains { $0.hasPrefix("osascript") }, "\(calls)")
        XCTAssertTrue(calls.contains(verifyCall(fx.appPid)), "\(calls)")
        XCTAssertFalse(calls.contains { $0.hasPrefix("launchctl") }, "\(calls)")
        XCTAssertTrue(r.stdout.contains("Insomnia is running; quitting it first"), r.stdout)
        XCTAssertTrue(r.stderr.contains("Insomnia is still running after 1s"), r.stderr)
        XCTAssertTrue(r.stderr.contains("\(fx.sudoers.path) is installed; the app (with backstop.sh) and the LaunchAgent were not touched."), r.stderr)
        XCTAssertEqual(count(ignoredLine, in: r.stdout), 1, r.stdout)
        XCTAssertEqual(try fx.installedBinaryFirstLine(), "previous")
        XCTAssertEqual(try String(contentsOf: fx.plist, encoding: .utf8), "trusted")
    }

    /// A process codesign does not pass as the client counts as this app:
    /// install asks it to quit and stops.
    func testInstallCountsAProcessItCannotTellApartAsThisApp() throws {
        struct Outcome: Sendable {
            let label: String
            let status: Int32
            let stdout: String
            let stderr: String
            let calls: [String]
            let installedBinaryFirstLine: String
            let plistText: String
        }
        let outcomes = try runConcurrently(Self.processesThatCountAsThisApp) { c -> Outcome in
            let f = try ScriptFixture()
            defer { f.destroy() }
            try Self.writePreviousPair(in: f)
            try c.setUp(f)
            f.setMode("pgrep", "0\n")

            let r = try f.run(f.installRedirected, extraEnvironment: ["USER": "tester"])
            return Outcome(
                label: c.label,
                status: r.status,
                stdout: r.stdout,
                stderr: r.stderr,
                calls: f.calls(),
                installedBinaryFirstLine: try f.installedBinaryFirstLine(),
                plistText: try String(contentsOf: f.plist, encoding: .utf8)
            )
        }
        for o in outcomes {
            XCTAssertEqual(o.status, 1, "\(o.label): " + o.stderr + o.stdout)
            XCTAssertTrue(o.calls.contains { $0.hasPrefix("osascript") }, "\(o.label): \(o.calls)")
            XCTAssertFalse(o.calls.contains { $0.hasPrefix("launchctl") }, "\(o.label): \(o.calls)")
            XCTAssertFalse(o.calls.contains("codesign BAD-REQUIREMENT"), "\(o.label): \(o.calls)")
            XCTAssertTrue(o.stderr.contains("Insomnia is still running after 1s"), "\(o.label): \(o.stderr)")
            XCTAssertFalse(o.stdout.contains("Ignoring pid"), "\(o.label): \(o.stdout)")
            XCTAssertEqual(o.installedBinaryFirstLine, "previous", o.label)
            XCTAssertEqual(o.plistText, "trusted", o.label)
        }
    }

    /// The check under the lock ignores the client the same way: it was
    /// not running at the quit step and started before the lock was taken.
    func testInstallIgnoresTheAPIClientStartedBeforeTheLock() throws {
        try writePreviousPair()
        try fx.insomniaProcesses([(clientPid, 0)])
        fx.setMode("pgrep", "1\n0\n")   // none at the quit step, then the client

        let r = try fx.run(fx.installRedirected, extraEnvironment: ["USER": "tester"])

        XCTAssertEqual(r.status, 0, r.stderr + r.stdout)
        let calls = fx.calls()
        XCTAssertFalse(calls.contains { $0.hasPrefix("osascript") }, "\(calls)")
        XCTAssertEqual(calls.filter { $0 == verifyCall(clientPid) }.count, 1, "\(calls)")
        XCTAssertEqual(count(ignoredLine, in: r.stdout), 1, r.stdout)
        XCTAssertFalse(r.stderr.contains("started again"), r.stderr)
        XCTAssertEqual(try fx.installedBinaryFirstLine(), "#!/bin/bash")
    }

    /// A `codesign --verify` that does not answer under the lock does not
    /// show the pid is the client: it counts as this app, the call is
    /// stopped, and install exits before recovery and lets go of the lock.
    func testInstallCountsACodesignThatDoesNotAnswerUnderTheLockAsThisApp() throws {
        try writePreviousPair()
        try fx.insomniaProcesses([(clientPid, 0)])
        fx.setMode("pgrep", "1\n0\n")   // none at the quit step, then the client
        fx.setMode("codesign-pid", "hang")

        let started = Date()
        let r = try fx.run(fx.installRedirected, extraEnvironment: ["USER": "tester"])
        let elapsed = Date().timeIntervalSince(started)

        XCTAssertEqual(r.status, 1, r.stderr + r.stdout)
        XCTAssertLessThan(elapsed, 30)
        XCTAssertTrue(r.stderr.contains("Insomnia started again; quit it and rerun. The app at \(fx.app.path) and the LaunchAgent were not touched."), r.stderr)
        XCTAssertFalse(r.stdout.contains("Ignoring pid"), r.stdout)
        let calls = fx.calls()
        XCTAssertTrue(calls.contains(verifyCall(clientPid)), "\(calls)")
        XCTAssertTrue(calls.contains("codesign FD9-OPEN"), "\(calls)")
        XCTAssertTrue(fx.hungProcessGone("codesign", within: 0))
        XCTAssertFalse(calls.contains { $0.hasPrefix("sudo -n \(fx.fakePmset)") || $0.hasPrefix("launchctl") }, "\(calls)")
        XCTAssertEqual(try fx.installedBinaryFirstLine(), "previous")
        XCTAssertEqual(try String(contentsOf: fx.plist, encoding: .utf8), "trusted")
        XCTAssertTrue(try fx.lockIsFree())
    }
}
