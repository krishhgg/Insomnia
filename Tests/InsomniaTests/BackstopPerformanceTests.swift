import Darwin
import Foundation
import XCTest
@testable import Insomnia

/// Regression and fork-count tests for the active-session, bulk `extensions`,
/// batched `tighten`, cached lock-inode, single-`type_of` array loop, and
/// adaptive poll backoff optimizations in `scripts/backstop.sh`.
final class BackstopPerformanceTests: XCTestCase {
    private var fx: BackstopPerfFixture!

    override func setUpWithError() throws {
        fx = try BackstopPerfFixture()
    }

    override func tearDown() {
        fx?.destroy()
        fx = nil
    }

    // MARK: - Active-session fork reduction & tighten pre-check

    func testActiveSessionSkipsMkdirAndChmodWhenAlreadyTightAndReusesEndsAt() throws {
        try fx.seedTightActiveHome(extensionsJSON: "[]")

        let r = try fx.run(fx.backstop)

        XCTAssertEqual(r.status, 0, r.stderr + fx.log())
        XCTAssertEqual(fx.toolCalls("MKDIR"), [], "existing APP_SUPPORT skips mkdir")
        XCTAssertEqual(fx.toolCalls("CHMOD"), [], "tight files skip chmod")
        XCTAssertEqual(fx.toolCalls("STAT").count, 1, "tighten uses one batched stat -f %Lp call: \(fx.toolCalls("STAT"))")
        XCTAssertEqual(fx.toolCalls("DATE").count, 5, "startedAt (2) + endsAt (2) + now (1), without re-parsing endsAt: \(fx.toolCalls("DATE"))")
        XCTAssertEqual(fx.toolCalls("PLUTIL").count, 5, "convert json + startedAt + endsAt + extensions + extensions.0: \(fx.toolCalls("PLUTIL"))")
        XCTAssertTrue(fx.exists(fx.session), "valid active session remains on disk")
    }

    func testTightenBatchedStatOnlyChmodsLooseNonSymlinkPathsAndNeverAddsBits() throws {
        try fx.seedTightActiveHome(extensionsJSON: "[]")
        try FileManager.default.setAttributes([.posixPermissions: 0o240], ofItemAtPath: fx.logFile.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: fx.state.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o604], ofItemAtPath: fx.session.path)
        defer { _ = chmod(fx.logFile.path, 0o600) }

        let r = try fx.run(fx.backstop)

        XCTAssertEqual(r.status, 0, r.stderr)
        XCTAssertEqual(
            fx.toolCalls("CHMOD"),
            [fx.logFile, fx.state, fx.session].map { "CHMOD go-rwx \($0.path)" },
            "only the loose paths should invoke chmod"
        )
        XCTAssertEqual(try fx.mode(fx.home), 0o700)
        XCTAssertEqual(try fx.mode(fx.logsDir), 0o700)
        XCTAssertEqual(try fx.mode(fx.lock), 0o600)
        XCTAssertEqual(try fx.mode(fx.logFile), 0o200, "owner bits must stay as they were; never add read")
        XCTAssertEqual(try fx.mode(fx.state), 0o600)
        XCTAssertEqual(try fx.mode(fx.session), 0o600)
    }

    func testTightenHandlesZeroOwnerModeAndSkipsSymlinks() throws {
        try fx.seedTightActiveHome(extensionsJSON: "[]")
        // Mode 0007 on lock has zero owner bits and loose other bits;
        // tighten must strip go-rwx to 0000 without adding owner bits, wait:
        // lock is opened right after tighten, so test 0007 on insomnia.log and
        // test symlink on a separate file path via logFile.
        try FileManager.default.setAttributes([.posixPermissions: 0o007], ofItemAtPath: fx.logFile.path)
        defer { _ = chmod(fx.logFile.path, 0o600) }

        let first = try fx.run(fx.backstop)
        XCTAssertEqual(first.status, 0, first.stderr)
        XCTAssertEqual(try fx.mode(fx.logFile), 0o000, "0007 strips to 0000 without adding owner bits")
        XCTAssertEqual(fx.toolCalls("CHMOD"), ["CHMOD go-rwx \(fx.logFile.path)"])

        // Replace logFile with a symlink to a loose target; tighten must skip it.
        fx.clearToolLog()
        let externalTarget = fx.root.appendingPathComponent("loose-target.log")
        try "target\n".write(to: externalTarget, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: externalTarget.path)
        try FileManager.default.removeItem(at: fx.logFile)
        try FileManager.default.createSymbolicLink(at: fx.logFile, withDestinationURL: externalTarget)

        let second = try fx.run(fx.backstop)
        XCTAssertEqual(second.status, 0, second.stderr)
        XCTAssertEqual(fx.toolCalls("CHMOD"), [], "symlink must not be chmodded")
        XCTAssertEqual(try fx.mode(externalTarget), 0o644, "symlink target mode must stay untouched")
    }

    func testTightenFallsBackToPerPathChmodWhenStatFailsOrPrintsUnexpectedOutput() throws {
        for mode in ["fail", "garbage", "short"] {
            try fx.seedTightActiveHome(extensionsJSON: "[]")
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: fx.state.path)
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: fx.session.path)
            try mode.write(to: fx.root.appendingPathComponent("stat.mode"), atomically: true, encoding: .utf8)
            try fx.state.path.write(to: fx.root.appendingPathComponent("chmod.fail"), atomically: true, encoding: .utf8)
            fx.clearToolLog()

            let r = try fx.run(fx.backstop)

            XCTAssertEqual(r.status, 0, "\(mode): \(r.stderr)")
            XCTAssertEqual(
                fx.toolCalls("CHMOD"),
                [fx.home, fx.logsDir, fx.logFile, fx.lock, fx.state, fx.session].map { "CHMOD go-rwx \($0.path)" },
                "\(mode): must fall back to per-path chmod on all existing non-symlink paths"
            )
            XCTAssertEqual(try fx.mode(fx.session), 0o600, mode)
            XCTAssertEqual(try fx.mode(fx.state), 0o644, "\(mode): forced-fail chmod leaves state unchanged")
            XCTAssertTrue(
                fx.log().contains("[error] backstop: could not make \(fx.state.path) owner-only: chmod: \(fx.state.path): Operation not permitted\n"),
                "\(mode): \(fx.log())"
            )
        }
    }

    func testSharedFd9CachesLockInodeWithTwoStatCalls() throws {
        try fx.seedTightActiveHome(extensionsJSON: "[]")
        fx.clearToolLog()

        let r = try fx.run(fx.backstop, fd9: fx.lock)

        XCTAssertEqual(r.status, 0, r.stderr + fx.log())
        let inodeStats = fx.toolCalls("STAT").filter { $0.contains("-f %i") }
        XCTAssertEqual(inodeStats.count, 2, "must stat $LOCK once and /dev/fd/9 once: \(inodeStats)")
    }

    // MARK: - Bulk extensions validation & fallback parity

    func testBulkExtensionsCheckKeepsConstantPlutilCallsForPopulatedArrays() throws {
        var plutilCounts: [Int: Int] = [:]
        for count in [0, 1, 10, 50] {
            let ext = count == 0 ? "[]" : "[" + Array(repeating: "1800", count: count).joined(separator: ",") + "]"
            try fx.seedTightActiveHome(extensionsJSON: ext)
            fx.clearToolLog()

            let r = try fx.run(fx.backstop)

            XCTAssertEqual(r.status, 0, "count=\(count): \(r.stderr) \(fx.log())")
            XCTAssertTrue(fx.exists(fx.session), "count=\(count)")
            plutilCounts[count] = fx.toolCalls("PLUTIL").count
        }
        XCTAssertEqual(plutilCounts[0], 5, "empty extensions keeps single-probe fast path without bulk extraction: \(plutilCounts)")
        XCTAssertEqual(plutilCounts[1], 6, "1 populated integer extension uses one bulk extraction: \(plutilCounts)")
        XCTAssertEqual(plutilCounts[10], 6, "10 extensions stays O(1) plutil calls: \(plutilCounts)")
        XCTAssertEqual(plutilCounts[50], 6, "50 extensions stays O(1) plutil calls: \(plutilCounts)")
    }

    func testBulkExtensionsAcceptsNumericVariantsAndMatchesSwiftDecoder() throws {
        let validSessions: [(label: String, raw: String)] = [
            (
                "whole-number floats and scientific notation",
                #"{"startedAt":"2026-01-01T00:00:00Z","endsAt":"2099-01-01T00:00:00Z","extensions":[3600.0,1e3,0,-0,0.0,-0.0,9223372036854775807]}"#
            ),
            (
                "fractional and scientific floats via per-entry fallback",
                #"{"startedAt":"2026-01-01T00:00:00Z","endsAt":"2099-01-01T00:00:00Z","extensions":[1800,1800.5,1e-5]}"#
            ),
            (
                "leading JSON whitespace before object",
                "  \t\r\n\n\t {\"startedAt\":\"2026-01-01T00:00:00Z\",\"endsAt\":\"2099-01-01T00:00:00Z\",\"extensions\":[600,1200]}\n"
            ),
        ]

        for entry in validSessions {
            let decoded = try? Store.makeDecoder().decode(Session.self, from: Data(entry.raw.utf8))
            XCTAssertNotNil(decoded, "Swift decoder must accept \(entry.label)")

            try fx.seedTightActiveHome(rawSession: entry.raw)
            let r = try fx.run(fx.backstop)

            XCTAssertEqual(r.status, 0, "\(entry.label): \(r.stderr) \(fx.log())")
            XCTAssertTrue(fx.exists(fx.session), "\(entry.label): valid future session must remain")
        }
    }

    func testMalformedSessionAndMixedExtensionsPreserveExactErrorMessages() throws {
        let invalidCases: [(label: String, bytes: Data, expectSwiftReject: Bool, expectedSubstrings: [String])] = [
            (
                "string at index 0 skips bulk extraction",
                Data(#"{"startedAt":"2026-01-01T00:00:00Z","endsAt":"2099-01-01T00:00:00Z","extensions":["600"]}"#.utf8),
                true,
                ["extensions[0] is a JSON string, not a number"]
            ),
            (
                "mixed invalid types after valid integer fall back cleanly",
                Data(#"{"startedAt":"2026-01-01T00:00:00Z","endsAt":"2099-01-01T00:00:00Z","extensions":[1800,"600",true,false,null,{},[]]}"#.utf8),
                true,
                [
                    "extensions[1] is a JSON string, not a number",
                    "extensions[2] is a JSON bool, not a number",
                    "extensions[3] is a JSON bool, not a number",
                    "extensions[4] is a JSON (any), not a number",
                    "extensions[5] is a JSON dictionary, not a number",
                    "extensions[6] is a JSON array, not a number",
                ]
            ),
            (
                "form feed before brace is not a JSON object",
                Data("\u{0C}{\"startedAt\":\"2026-01-01T00:00:00Z\",\"endsAt\":\"2099-01-01T00:00:00Z\",\"extensions\":[]}".utf8),
                true,
                ["session.json is not a JSON object"]
            ),
            (
                "UTF-8 BOM before brace matches previous tr/head rejection",
                Data([0xEF, 0xBB, 0xBF]) + Data(#"{"startedAt":"2026-01-01T00:00:00Z","endsAt":"2099-01-01T00:00:00Z","extensions":[]}"#.utf8),
                false,
                ["session.json is not a JSON object"]
            ),
            (
                "null startedAt and trailing newline endsAt",
                Data(#"{"startedAt":null,"endsAt":"2099-01-01T00:00:00Z\n","extensions":[]}"#.utf8),
                true,
                [
                    "startedAt is a JSON (any), not a date string",
                    "endsAt is not a date in the form 2027-01-15T08:00:00Z or 2027-01-15T10:00:00+02:00",
                ]
            ),
            (
                "missing startedAt and non-string endsAt",
                Data(#"{"endsAt":true,"extensions":[]}"#.utf8),
                true,
                [
                    "startedAt is missing",
                    "endsAt is a JSON bool, not a date string",
                ]
            ),
        ]

        for entry in invalidCases {
            if entry.expectSwiftReject {
                XCTAssertNil(try? Store.makeDecoder().decode(Session.self, from: entry.bytes), "Swift decoder must reject \(entry.label)")
            }

            try fx.seedTightActiveHome(rawSessionData: entry.bytes, cleanState: true)
            try fx.clearQuarantinedSessions()
            fx.clearLog()

            let r = try fx.run(fx.backstop)

            XCTAssertEqual(r.status, 0, "\(entry.label): \(r.stderr) \(fx.log())")
            XCTAssertFalse(fx.exists(fx.session), "\(entry.label): malformed session must be moved aside")
            XCTAssertEqual(try fx.quarantinedSessions().count, 1, entry.label)
            let log = fx.log()
            for expected in entry.expectedSubstrings {
                XCTAssertTrue(log.contains(expected), "\(entry.label): missing '\(expected)' in:\n\(log)")
            }
        }
    }

    func testExpiredSessionLogsCachedEndsAtWithoutExtraDateForks() throws {
        let raw = #"{"startedAt":"2025-01-15T08:00:00+02:00","endsAt":"2025-01-15T10:00:00+02:00","extensions":[1800,1800]}"#
        try fx.seedTightActiveHome(rawSession: raw, cleanState: true)
        fx.clearToolLog()
        fx.clearLog()

        let r = try fx.run(fx.backstop)

        XCTAssertEqual(r.status, 0, r.stderr + fx.log())
        XCTAssertFalse(fx.exists(fx.session))
        XCTAssertTrue(fx.log().contains("session expired (endsAt=2025-01-15T10:00:00+02:00); journal already clean"), fx.log())
        // 2 date calls for startedAt + 2 for endsAt + 1 for current epoch + 1 for log timestamp = 6 (previously 8).
        XCTAssertEqual(fx.toolCalls("DATE").count, 6, "\(fx.toolCalls("DATE"))")
    }

    // MARK: - Single type_of per journal array element

    func testJournalArrayValidationChecksEachElementTypeOnceAndPreservesErrors() throws {
        // Valid journal with 3 frozenPids entries: verify plutil -type frozenPids.<i> runs once per element.
        let validState = #"{"sleepDisabledByUs":false,"lowPowerSetByUs":false,"dockerFrozen":false,"frozenProcesses":[],"frozenPids":[101,102,103],"appNapOverrides":[],"savedAudioOutputs":[]}"#
        try fx.seedTightExpiredHome(stateJSON: validState)
        fx.clearToolLog()

        let validRun = try fx.run(fx.backstop)
        XCTAssertEqual(validRun.status, 1, "legacy frozenPids stay journaled for the app")
        let pidTypeChecks = fx.toolCalls("PLUTIL").filter { $0.contains("-type frozenPids.") }
        XCTAssertEqual(pidTypeChecks.count, 4, "3 elements + 1 terminating probe = 4, not 7: \(pidTypeChecks)")

        // Malformed elements across all four journal arrays keep exact error wording.
        let badState = #"{"sleepDisabledByUs":false,"frozenProcesses":["bad"],"frozenPids":["7"],"savedAudioOutputs":[42],"appNapOverrides":[true]}"#
        try fx.seedTightExpiredHome(stateJSON: badState)
        fx.clearLog()

        let badRun = try fx.run(fx.backstop)
        XCTAssertEqual(badRun.status, 1)
        let log = fx.log()
        XCTAssertTrue(log.contains("frozenProcesses[0] is not an object"), log)
        XCTAssertTrue(log.contains("frozenPids[0] is not an integer"), log)
        XCTAssertTrue(log.contains("savedAudioOutputs[0] is not an object"), log)
        XCTAssertTrue(log.contains("appNapOverrides[0] is not an object"), log)
    }

    // MARK: - Adaptive poll backoff in wait_for_status and wait_for_job

    func testAdaptivePollBackoffLadderCapsAtOneTenthSecondInRunBoundedAndRunAppBounded() throws {
        // 1. run_bounded: hanging sudo triggers both wait_for_status (parent) and wait_for_job (supervisor).
        try fx.seedTightExpiredHome(
            stateJSON: #"{"sleepDisabledByUs":true,"lowPowerSetByUs":false,"frozenProcesses":[],"dockerFrozen":false,"appNapOverrides":[],"savedAudioOutputs":[]}"#
        )
        try "hang".write(to: fx.root.appendingPathComponent("sudo.mode"), atomically: true, encoding: .utf8)
        let path = try fx.recordingSleepPath()

        let bounded = try fx.run(fx.backstop, extraEnvironment: ["PATH": path])

        XCTAssertEqual(bounded.status, 1, bounded.stderr + fx.log())
        XCTAssertTrue(fx.log().contains("did not finish within 1s; terminated with SIGTERM"), fx.log())
        let boundedByParent = fx.recordedSleepsByParent()
        XCTAssertGreaterThanOrEqual(boundedByParent.count, 2, "expected both wait_for_status and wait_for_job to poll: \(boundedByParent)")
        for (ppid, delays) in boundedByParent {
            XCTAssertGreaterThanOrEqual(delays.count, 5, "poller \(ppid) should reach steady-state 0.1s during 1s timeout: \(delays)")
            XCTAssertEqual(Array(delays.prefix(5)), ["0.01", "0.02", "0.05", "0.1", "0.1"], "poller \(ppid) ladder mismatch: \(delays)")
            for d in delays {
                XCTAssertTrue(["0.01", "0.02", "0.05", "0.1"].contains(d), "unexpected sleep delay \(d) from poller \(ppid)")
            }
        }

        // 2. run_app_bounded: hanging Insomnia --resume-frozen exercises wait_for_job directly in the main shell.
        try fx.clearSleepLog()
        fx.clearLog()
        try fx.seedTightExpiredHome(
            stateJSON: #"{"sleepDisabledByUs":false,"lowPowerSetByUs":false,"frozenProcesses":[{"pid":4242,"startedAt":1789388423,"startedAtMicros":17,"bootSession":"TEST-BOOT-UUID"}],"dockerFrozen":true,"appNapOverrides":[],"savedAudioOutputs":[]}"#
        )
        try "hang".write(to: fx.root.appendingPathComponent("insomnia.mode"), atomically: true, encoding: .utf8)

        let appRun = try fx.run(fx.backstop, extraEnvironment: ["PATH": path])

        XCTAssertEqual(appRun.status, 1, appRun.stderr + fx.log())
        XCTAssertTrue(fx.log().contains("did not answer within 1s; sent SIGTERM"), fx.log())
        let appSleeps = fx.recordedSleepsByParent()
        XCTAssertEqual(appSleeps.count, 1, "run_app_bounded polls directly in main shell: \(appSleeps)")
        let delays = try XCTUnwrap(appSleeps.values.first)
        XCTAssertGreaterThanOrEqual(delays.count, 5, "\(delays)")
        XCTAssertEqual(Array(delays.prefix(5)), ["0.01", "0.02", "0.05", "0.1", "0.1"], "\(delays)")
        for d in delays {
            XCTAssertTrue(["0.01", "0.02", "0.05", "0.1"].contains(d), "unexpected sleep delay \(d)")
        }
    }
}

// MARK: - Private fixture

private struct PerfFixtureError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

private final class BackstopPerfFixture {
    let root: URL
    let home: URL
    let logsDir: URL
    let logFile: URL
    let session: URL
    let state: URL
    let lock: URL
    let bin: URL
    let backstop: URL
    let fakePmset: String
    let appBin: URL
    let appInfo: URL
    private let callsLog: URL
    private let toolLog: URL
    private let sleepLog: URL
    private let fm = FileManager.default

    init() throws {
        root = fm.temporaryDirectory.appendingPathComponent("insomnia-backstop-perf-\(UUID().uuidString)", isDirectory: true)
        home = root.appendingPathComponent("home", isDirectory: true)
        logsDir = home.appendingPathComponent("Logs", isDirectory: true)
        logFile = logsDir.appendingPathComponent("insomnia.log")
        session = home.appendingPathComponent("session.json")
        state = home.appendingPathComponent("state.json")
        lock = home.appendingPathComponent(".recovery.lock")
        bin = root.appendingPathComponent("bin", isDirectory: true)
        backstop = root.appendingPathComponent("backstop.sh")
        fakePmset = bin.appendingPathComponent("pmset").path
        let appContents = root.appendingPathComponent("Insomnia.app/Contents", isDirectory: true)
        appBin = appContents.appendingPathComponent("MacOS/Insomnia")
        appInfo = appContents.appendingPathComponent("Info.plist")
        callsLog = root.appendingPathComponent("calls.log")
        toolLog = root.appendingPathComponent("tools.log")
        sleepLog = root.appendingPathComponent("sleep.log")

        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        try fm.createDirectory(at: appBin.deletingLastPathComponent(), withIntermediateDirectories: true)
        try """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict><key>CFBundleExecutable</key><string>Insomnia</string><key>InsomniaResumeFrozenVersion</key><integer>1</integer></dict></plist>
        """.write(to: appInfo, atomically: true, encoding: .utf8)

        try writeFakes()
        try writePatchedBackstop()
    }

    func destroy() {
        _ = chmod(logFile.path, 0o600)
        _ = chmod(state.path, 0o600)
        _ = chmod(session.path, 0o600)
        try? fm.removeItem(at: root)
    }

    private func writeFakes() throws {
        let calls = callsLog.path
        let tools = toolLog.path
        let r = root.path

        try TestScripts.write("""
        #!/bin/bash
        printf 'MKDIR %s\\n' "$*" >> "\(tools)"
        exec /bin/mkdir "$@"
        """, to: bin.appendingPathComponent("mkdir"))

        try TestScripts.write("""
        #!/bin/bash
        printf 'CHMOD %s\\n' "$*" >> "\(tools)"
        if [[ -f "\(r)/chmod.fail" ]] && grep -qxF -- "${2:-}" "\(r)/chmod.fail"; then
          echo "chmod: ${2:-}: Operation not permitted" >&2
          exit 1
        fi
        exec /bin/chmod "$@"
        """, to: bin.appendingPathComponent("chmod"))

        try TestScripts.write("""
        #!/bin/bash
        printf 'STAT %s\\n' "$*" >> "\(tools)"
        mode="$(cat "\(r)/stat.mode" 2>/dev/null || echo ok)"
        if [[ "${1:-}" == "-f" && "${2:-}" == "%Lp" ]]; then
          case "$mode" in
            fail) exit 1 ;;
            garbage) echo "not-octal"; exit 0 ;;
            short) echo "600"; exit 0 ;;
          esac
        fi
        exec /usr/bin/stat "$@"
        """, to: bin.appendingPathComponent("stat"))

        try TestScripts.write("""
        #!/bin/bash
        printf 'PLUTIL %s\\n' "$*" >> "\(tools)"
        exec /usr/bin/plutil "$@"
        """, to: bin.appendingPathComponent("plutil"))

        try TestScripts.write("""
        #!/bin/bash
        printf 'DATE %s\\n' "$*" >> "\(tools)"
        exec /bin/date "$@"
        """, to: bin.appendingPathComponent("date"))

        try TestScripts.write("""
        #!/bin/bash
        printf 'sudo %s\\n' "$*" >> "\(calls)"
        mode="$(cat "\(r)/sudo.mode" 2>/dev/null || echo ok)"
        if [[ "$mode" == hang ]]; then
          exec /bin/sleep 60
        fi
        exit 0
        """, to: bin.appendingPathComponent("sudo"))

        try TestScripts.write("""
        #!/bin/bash
        printf 'pmset %s\\n' "$*" >> "\(calls)"
        exit 99
        """, to: bin.appendingPathComponent("pmset"))

        try TestScripts.write("""
        #!/bin/bash
        echo "TEST-BOOT-UUID"
        """, to: bin.appendingPathComponent("sysctl"))

        try TestScripts.write("""
        #!/bin/bash
        printf 'Insomnia %s\\n' "$*" >> "\(calls)"
        mode="$(cat "\(r)/insomnia.mode" 2>/dev/null || echo ok)"
        if [[ "$mode" == hang ]]; then
          exec /bin/sleep 60
        fi
        while IFS= read -r line || [[ -n "$line" ]]; do
          pid="${line%% *}"
          printf '%s gone\\n' "$pid"
        done
        exit 0
        """, to: appBin)
    }

    private func writePatchedBackstop() throws {
        let scriptURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("scripts/backstop.sh")
        let src = try String(contentsOf: scriptURL, encoding: .utf8)
        let patched = try Self.patch(src, [
            "PMSET": fakePmset,
            "SUDO": bin.appendingPathComponent("sudo").path,
            "MKDIR": bin.appendingPathComponent("mkdir").path,
            "CHMOD": bin.appendingPathComponent("chmod").path,
            "STAT": bin.appendingPathComponent("stat").path,
            "PLUTIL": bin.appendingPathComponent("plutil").path,
            "DATE": bin.appendingPathComponent("date").path,
            "SYSCTL": bin.appendingPathComponent("sysctl").path,
            "INSOMNIA_BIN": appBin.path,
            "INSOMNIA_INFO": appInfo.path,
            "LOCK_TIMEOUT_SECONDS": "1",
            "COMMAND_TIMEOUT_SECONDS": "1",
            "KILL_GRACE_SECONDS": "1",
        ])
        try patched.write(to: backstop, atomically: true, encoding: .utf8)
    }

    private static func patch(_ text: String, _ constants: [String: String]) throws -> String {
        var lines = text.components(separatedBy: "\n")
        for (name, value) in constants {
            let hits = lines.indices.filter { lines[$0].hasPrefix("\(name)=") }
            guard hits.count == 1 else {
                throw PerfFixtureError("expected exactly one '\(name)=' line, found \(hits.count)")
            }
            lines[hits[0]] = "\(name)='\(value)'"
        }
        return lines.joined(separator: "\n")
    }

    func seedTightActiveHome(extensionsJSON: String) throws {
        let raw = #"{"startedAt":"2026-01-01T00:00:00Z","endsAt":"2099-01-01T00:00:00Z","extensions":\#(extensionsJSON)}"#
        try seedTightActiveHome(rawSession: raw)
    }

    func seedTightActiveHome(rawSession: String, cleanState: Bool = false) throws {
        try seedTightActiveHome(rawSessionData: Data(rawSession.utf8), cleanState: cleanState)
    }

    func seedTightActiveHome(rawSessionData: Data, cleanState: Bool = false) throws {
        try fm.createDirectory(at: logsDir, withIntermediateDirectories: true)
        if !fm.fileExists(atPath: logFile.path) {
            try "".write(to: logFile, atomically: true, encoding: .utf8)
        }
        if !fm.fileExists(atPath: lock.path) {
            try "".write(to: lock, atomically: true, encoding: .utf8)
        }
        let stateJSON = cleanState
            ? #"{"sleepDisabledByUs":false,"lowPowerSetByUs":false,"frozenProcesses":[],"dockerFrozen":false,"appNapOverrides":[],"savedAudioOutputs":[]}"#
            : #"{"sleepDisabledByUs":true,"lowPowerSetByUs":false,"frozenProcesses":[],"dockerFrozen":false,"appNapOverrides":[],"savedAudioOutputs":[]}"#
        try stateJSON.write(to: state, atomically: true, encoding: .utf8)
        try rawSessionData.write(to: session)
        try tightenFixtureFiles()
    }

    func seedTightExpiredHome(stateJSON: String) throws {
        try fm.createDirectory(at: logsDir, withIntermediateDirectories: true)
        if !fm.fileExists(atPath: logFile.path) {
            try "".write(to: logFile, atomically: true, encoding: .utf8)
        }
        if !fm.fileExists(atPath: lock.path) {
            try "".write(to: lock, atomically: true, encoding: .utf8)
        }
        let rawSession = #"{"startedAt":"2025-01-01T00:00:00Z","endsAt":"2025-01-01T01:00:00Z","extensions":[]}"#
        try rawSession.write(to: session, atomically: true, encoding: .utf8)
        try stateJSON.write(to: state, atomically: true, encoding: .utf8)
        try tightenFixtureFiles()
    }

    private func tightenFixtureFiles() throws {
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: home.path)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: logsDir.path)
        for file in [logFile, lock, state, session] {
            if fm.fileExists(atPath: file.path) {
                try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            }
        }
    }

    func recordingSleepPath() throws -> String {
        let dir = root.appendingPathComponent("sleep-bin", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let stub = dir.appendingPathComponent("sleep")
        try TestScripts.write("""
        #!/bin/bash
        printf '%s %s\\n' "$PPID" "$*" >> "\(sleepLog.path)"
        exec /bin/sleep "$@"
        """, to: stub)
        return "\(dir.path):/usr/bin:/bin:/usr/sbin:/sbin"
    }

    func recordedSleepsByParent() -> [String: [String]] {
        guard let text = try? String(contentsOf: sleepLog, encoding: .utf8) else { return [:] }
        var out: [String: [String]] = [:]
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            if parts.count == 2 {
                out[parts[0], default: []].append(parts[1])
            }
        }
        return out
    }

    func clearSleepLog() throws {
        try? fm.removeItem(at: sleepLog)
    }

    func clearToolLog() {
        try? fm.removeItem(at: toolLog)
    }

    func clearLog() {
        try? "".write(to: logFile, atomically: true, encoding: .utf8)
    }

    func toolCalls(_ prefix: String) -> [String] {
        guard let text = try? String(contentsOf: toolLog, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").map(String.init).filter { $0.hasPrefix(prefix + " ") }
    }

    func log() -> String {
        (try? String(contentsOf: logFile, encoding: .utf8)) ?? ""
    }

    func exists(_ url: URL) -> Bool {
        fm.fileExists(atPath: url.path)
    }

    func mode(_ url: URL) throws -> Int {
        let attrs = try fm.attributesOfItem(atPath: url.path)
        guard let m = attrs[.posixPermissions] as? Int else {
            throw PerfFixtureError("no mode for \(url.path)")
        }
        return m
    }

    func quarantinedSessions() throws -> [String] {
        try fm.contentsOfDirectory(atPath: home.path)
            .filter { $0.hasPrefix("session.json.unreadable-") }
            .sorted()
    }

    func clearQuarantinedSessions() throws {
        for name in try quarantinedSessions() {
            try fm.removeItem(at: home.appendingPathComponent(name))
        }
    }

    func run(_ script: URL, _ args: [String] = [], fd9: URL? = nil, extraEnvironment: [String: String] = [:]) throws -> (status: Int32, stdout: String, stderr: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        if let fd9 {
            p.arguments = ["-c", #"exec 9<>"$0" && exec /bin/bash "$@""#, fd9.path, script.path] + args
        } else {
            p.arguments = [script.path] + args
        }
        p.environment = [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "INSOMNIA_HOME": home.path,
        ].merging(extraEnvironment) { $1 }
        p.currentDirectoryURL = root
        let outURL = root.appendingPathComponent("stdout.\(UUID().uuidString)")
        let errURL = root.appendingPathComponent("stderr.\(UUID().uuidString)")
        fm.createFile(atPath: outURL.path, contents: nil)
        fm.createFile(atPath: errURL.path, contents: nil)
        let out = try FileHandle(forWritingTo: outURL)
        let err = try FileHandle(forWritingTo: errURL)
        defer { try? out.close(); try? err.close() }
        p.standardOutput = out
        p.standardError = err
        let childExit = ProcessExit(p)
        try p.run()
        childExit.wait()
        return (
            p.terminationStatus,
            (try? String(contentsOf: outURL, encoding: .utf8)) ?? "",
            (try? String(contentsOf: errURL, encoding: .utf8)) ?? ""
        )
    }
}
