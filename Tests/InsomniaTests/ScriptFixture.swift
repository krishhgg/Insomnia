import Darwin
import Foundation
import XCTest
@testable import Insomnia

/// One backslash, for the JSON escapes in the script tests, which then read
/// as they are in the file: "\#(scriptTestBackslash)u0041" is a \u escape in it.
let scriptTestBackslash = "\\"

/// Shared XCTestCase base for script behavioral tests using `ScriptFixture`.
/// Each test runs a private copy of the production scripts against a throwaway
/// INSOMNIA_HOME and shared read-only fake tools routed through INSOMNIA_FX_ROOT.
class ScriptFixtureTestCase: XCTestCase {
    var fx: ScriptFixture!

    override func setUpWithError() throws {
        fx = try ScriptFixture()
    }

    override func tearDown() {
        // The fake codesign logs this when a script checks a pid against a
        // requirement other than Kong's client's (see writeSharedFakes).
        XCTAssertFalse(fx.calls().contains("codesign BAD-REQUIREMENT"), "\(fx.calls())")
        fx.destroy()
        fx = nil
    }

    /// The indented line an install.sh message gives the user to paste.
    func printedCommand(in output: String, containing marker: String) throws -> String {
        let line = try XCTUnwrap(output.split(separator: "\n").first { $0.hasPrefix("  ") && $0.contains(marker) }, output)
        return line.trimmingCharacters(in: .whitespaces)
    }

    /// The words bash and zsh (the default login shell) read from a pasted
    /// command line; set -- only assigns them, nothing runs.
    func pastedWords(of line: String) throws -> [String] {
        var read: [[String]] = []
        for shell in [["/bin/bash"], ["/bin/zsh", "-f"]] {
            let r = try fx.runTool(shell[0], Array(shell.dropFirst()) + ["-c", #"eval "set -- $1" && printf '%s\n' "$@""#, "sh", line])
            XCTAssertEqual(r.status, 0, "\(shell[0]): \(r.output)")
            read.append(r.output.split(separator: "\n").map(String.init))
        }
        XCTAssertEqual(read[0], read[1], "bash and zsh read the same words from \(line)")
        return read[0]
    }


    /// The previous pair of an earlier install: its app at $APP, the
    /// trusted plist, a clean journal, and its job loaded.
    func writePreviousPair() throws {
        try Self.writePreviousPair(in: fx)
    }

    static func writePreviousPair(in f: ScriptFixture) throws {
        try f.prepareInstall()
        try f.writePreviousApp()
        try "trusted".write(to: f.plist, atomically: true, encoding: .utf8)
        try f.writeState(#"{"sleepDisabledByUs":false,"lowPowerSetByUs":false,"frozenProcesses":[],"dockerFrozen":false}"#)
        f.setMode("launchctl", "loaded")
    }


    /// Starts `script`, waits for its `launchctl bootout` to hang, and kills
    /// the script with SIGKILL; returns the hung bootout's pid. The only
    /// process signaled is the script shell, posix_spawned and reaped only
    /// after the signal, so its pid cannot have been reused. Throws if the
    /// bootout never starts or the script ends before it can be killed.
    func killDuringHungBootout(_ script: URL, extraEnvironment: [String: String] = [:]) throws -> pid_t {
        let shell = try fx.spawn(script, extraEnvironment: extraEnvironment)
        defer { shell.wait() }
        guard let pid = fx.hungPid("launchctl", within: 60) else {
            _ = shell.signal(SIGKILL)
            throw FixtureError("the bootout never started: \(fx.calls())")
        }
        guard !shell.hasExited else {
            throw FixtureError("the script ended before the test could kill it (wait status \(shell.wait())), so it was not signaled: \(fx.calls())")
        }
        XCTAssertEqual(shell.signal(SIGKILL), 0)
        let status = shell.wait()
        XCTAssertEqual(status & 0x7f, SIGKILL, "the script did not end by SIGKILL (wait status \(status))")
        return pid
    }

    /// Samples the lock until it is free: whenever it is, the hung fake
    /// `pid` must be gone already. Fails if the lock is not free within
    /// `seconds`.
    func assertLockHeldUntilGone(_ pid: pid_t, within seconds: Double, file: StaticString = #filePath, line: UInt = #line) throws {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if try fx.lockIsFree() {
                XCTAssertFalse(kill(pid, 0) == 0, "the lock was free while pid \(pid) still ran", file: file, line: line)
                return
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        XCTFail("the lock was not free within \(seconds) s; pid \(pid) running: \(kill(pid, 0) == 0)", file: file, line: line)
    }

}

// MARK: - Fixture

struct FixtureError: Error, CustomStringConvertible {
    let description: String
    init(_ d: String) { description = d }
}

private final class ConcurrentWorkState<Output: Sendable>: @unchecked Sendable {
    let lock = NSLock()
    var nextIndex = 0
    var results: [Result<Output, Error>?]
    init(count: Int) { results = Array(repeating: nil, count: count) }
}

/// Runs `work` over `items` with at most `limit` concurrent isolated workers,
/// returning results in input order. Workers must only touch isolated per-case
/// `ScriptFixture` directories and child-process environments, never `TempHome`
/// or process-wide `setenv`.
func runConcurrently<Item: Sendable, Output: Sendable>(
    _ items: [Item],
    limit: Int = 4,
    _ work: @escaping @Sendable (Item) throws -> Output
) throws -> [Output] {
    guard !items.isEmpty else { return [] }
    let workerCount = min(max(1, limit), items.count)
    if workerCount == 1 {
        return try items.map(work)
    }
    let state = ConcurrentWorkState<Output>(count: items.count)
    let group = DispatchGroup()
    let queue = DispatchQueue(label: "insomnia.test.script.workers", qos: .userInitiated, attributes: .concurrent)
    for _ in 0..<workerCount {
        group.enter()
        queue.async {
            defer { group.leave() }
            while true {
                let index: Int? = state.lock.withLock {
                    guard state.nextIndex < items.count else { return nil }
                    let i = state.nextIndex
                    state.nextIndex += 1
                    return i
                }
                guard let index else { return }
                let result = Result { try work(items[index]) }
                state.lock.withLock {
                    state.results[index] = result
                }
            }
        }
    }
    group.wait()
    return try state.results.enumerated().map { idx, res in
        guard let res else { throw FixtureError("missing concurrent result at index \(idx)") }
        return try res.get()
    }
}

func runConcurrentlyAsync<Item: Sendable, Output: Sendable>(
    _ items: [Item],
    limit: Int = 4,
    _ work: @escaping @Sendable (Item) throws -> Output
) async throws -> [Output] {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async {
            continuation.resume(with: Result { try runConcurrently(items, limit: limit, work) })
        }
    }
}

private enum SharedFakeBinCleanup {
    nonisolated(unsafe) static var directoryPath: UnsafeMutablePointer<CChar>?
    static let toolNames = [
        "sudo", "pmset", "swift", "mv", "rm", "rmdir", "mktemp", "mkdir",
        "csrutil", "codesign", "ps", "kill", "sysctl", "chmod", "Insomnia",
        "date", "defaults", "pgrep", "pkill", "osascript", "launchctl",
    ]
    static func register(_ dir: URL) {
        directoryPath = strdup(dir.path)
        atexit {
            guard let raw = SharedFakeBinCleanup.directoryPath else { return }
            let base = String(cString: raw)
            _ = chmod(raw, 0o755)
            for name in SharedFakeBinCleanup.toolNames {
                _ = unlink("\(base)/\(name)")
            }
            _ = rmdir(raw)
        }
    }
}

/// A throwaway tree:
///   root/home              INSOMNIA_HOME (session.json, state.json, Logs/, LaunchAgents/)
///   shared bin/            read-only recording fakes shared across fixtures via INSOMNIA_FX_ROOT
///   root/repo/scripts      patched copies of backstop.sh and uninstall.sh
///   root/Applications      fake Insomnia.app bundle
///   root/etc/sudoers.d     fake sudoers rule
/// The child gets no HOME at all: every $HOME-derived constant is patched in
/// the copy, and a stray $HOME would fail under `set -u` instead of reaching
/// the real home directory.
final class ScriptFixture {
    let root: URL
    let home: URL
    let bin: URL
    let repoScripts: URL
    let appsDir: URL
    let app: URL
    let sudoers: URL
    let callsLog: URL
    static let defaultBootUUID = "0F0F0F0F-1111-2222-3333-444444444444"
    let bootUUID = ScriptFixture.defaultBootUUID
    static let processUID = String(getuid())
    let uid = ScriptFixture.processUID

    var backstop: URL { repoScripts.appendingPathComponent("backstop.sh") }
    var uninstall: URL { repoScripts.appendingPathComponent("uninstall.sh") }
    var install: URL { repoScripts.appendingPathComponent("install.sh") }
    var installRedirected: URL { repoScripts.appendingPathComponent("install.redirected.sh") }
    /// installRedirected with a 1 s limit for each bounded call.
    var session: URL { home.appendingPathComponent("session.json") }
    var state: URL { home.appendingPathComponent("state.json") }
    var config: URL { home.appendingPathComponent("config.json") }
    var lock: URL { home.appendingPathComponent(".recovery.lock") }
    /// backstop.sh as install.sh seals it into the bundle.
    var installedBackstop: URL { app.appendingPathComponent("Contents/Resources/backstop.sh") }
    /// The writable copy installs before the sealed layout left here.
    var legacyBackstop: URL { home.appendingPathComponent("backstop.sh") }
    /// What the fake codesign prints as the bundle's designated requirement.
    static let requirement = "cdhash H\"0f1e2d3c4b5a69788796a5b4c3d2e1f00f1e2d3c\""
    var requirement: String { Self.requirement }
    var logFile: URL { home.appendingPathComponent("Logs/insomnia.log") }
    var plist: URL { home.appendingPathComponent("LaunchAgents/com.insomnia.backstop.plist") }
    var fakePmset: String { bin.appendingPathComponent("pmset").path }
    /// The fake app binary backstop.sh calls for `--resume-frozen`. Placed
    /// in each fixture's root as a link to the shared read-only fake so tests
    /// that delete or relocate it never mutate the shared template.
    var fakeInsomnia: URL { root.appendingPathComponent("Insomnia") }
    /// The installed bundle's Info.plist. As in production, both scripts
    /// read this one file: uninstall.sh to pick a backstop, and the
    /// backstop copies before they run the fake binary. init makes it
    /// declare InsomniaResumeFrozenVersion 1. The fake binary itself stays
    /// outside the bundle, so installMachinery and install.sh can put their
    /// own Contents/MacOS/Insomnia in the bundle.
    var appInfo: URL { app.appendingPathComponent("Contents/Info.plist") }
    /// The app's own process, which the fake pgrep finds by default when it
    /// exits 0 (see insomniaProcesses).
    let appPid = 7001
    /// The code requirement install.sh and uninstall.sh check a pid pgrep
    /// found against, to tell Kong's Insomnia API client from this app. The
    /// fake codesign accepts no other.
    static let apiClientRequirement = #"anchor apple generic and identifier "com.insomnia.app" and certificate leaf[subject.OU] = "FX44YY62GV""#

    private let fm = FileManager.default

    init() throws {
        bin = try Self.sharedBinResult.get()
        root = fm.temporaryDirectory.appendingPathComponent("insomnia-script-tests-\(UUID().uuidString)", isDirectory: true)
        home = root.appendingPathComponent("home", isDirectory: true)
        repoScripts = root.appendingPathComponent("repo/scripts", isDirectory: true)
        appsDir = root.appendingPathComponent("Applications", isDirectory: true)
        app = appsDir.appendingPathComponent("Insomnia.app", isDirectory: true)
        sudoers = root.appendingPathComponent("etc/sudoers.d/insomnia")
        callsLog = root.appendingPathComponent("calls.log")
        for dir in [home, repoScripts, appsDir] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        // repo/ is a source checkout to install.sh and uninstall.sh: their
        // folder is scripts/, with Package.swift one level up.
        try "// swift-tools-version: 6.2\n".write(to: root.appendingPathComponent("repo/Package.swift"), atomically: true, encoding: .utf8)
        let sharedInsomnia = bin.appendingPathComponent("Insomnia")
        do {
            try fm.linkItem(at: sharedInsomnia, to: fakeInsomnia)
        } catch {
            try fm.copyItem(at: sharedInsomnia, to: fakeInsomnia)
        }
        try fm.createDirectory(at: appInfo.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.infoPlist(resumeFrozenVersion: "1").write(to: appInfo, atomically: true, encoding: .utf8)
        // The app's own process, which pgrep finds by default. Ad hoc
        // signed, as install.sh signs it, it does not meet Kong's client's
        // requirement, so codesign exits 3 for it.
        try insomniaProcesses([(appPid, 3)])
        try writeScriptCopies()
        try bootUUID.write(to: root.appendingPathComponent("boot.uuid"), atomically: true, encoding: .utf8)
    }

    func destroy() {
        releaseCommand()
        // A supervisor still waiting to write its status into a FIFO would
        // wait forever once the FIFO is gone.
        drainStatusFIFOs(within: 1)
        try? fm.removeItem(at: root)
    }

    /// The backstop's files in INSOMNIA_HOME: each bounded call's .pid and
    /// .rc status files, and the app binary's input and answer directory.
    func backstopFiles() throws -> [String] {
        try contents(of: home).filter { $0.hasPrefix(".backstop") }
    }

    /// Opens each FIFO among the backstop's files for reading, without
    /// waiting for a writer, so a supervisor blocked on writing its status
    /// there (see the fake sudo's "status-delayed") can go on. Returns what
    /// was written to each, by file name, once its writer has closed it or
    /// after `seconds`.
    @discardableResult
    func drainStatusFIFOs(within seconds: Double) -> [String: String] {
        var written: [String: String] = [:]
        for name in (try? backstopFiles()) ?? [] {
            let path = home.appendingPathComponent(name).path
            var info = stat()
            guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFIFO else { continue }
            let fd = open(path, O_RDONLY | O_NONBLOCK)
            guard fd >= 0 else { continue }
            defer { close(fd) }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 64)
            let deadline = Date().addingTimeInterval(seconds)
            while Date() < deadline {
                let n = read(fd, &buffer, buffer.count)
                if n > 0 {
                    data.append(contentsOf: buffer[0..<n])
                } else if n == 0 && !data.isEmpty {
                    break   // the writer has closed it
                } else {
                    Thread.sleep(forTimeInterval: 0.05)
                }
            }
            written[name] = String(decoding: data, as: UTF8.self)
        }
        return written
    }

    /// Lets a fake command in mode "ignore-term" / "closes-fd9" finish.
    func releaseCommand() {
        fm.createFile(atPath: root.appendingPathComponent("release").path, contents: nil)
    }

    /// nil while a release-controlled fake command is still running;
    /// "released" or "watchdog" once it has ended, saying what ended it.
    func commandEnded() -> String? {
        (try? String(contentsOf: root.appendingPathComponent("command.ended"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Polls until the recovery lock is free; false after `seconds`.
    func waitUntilLockIsFree(_ seconds: Double = 15) throws -> Bool {
        let deadline = Date(timeIntervalSinceNow: seconds)
        while Date() < deadline {
            if try lockIsFree() { return true }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return try lockIsFree()
    }

    /// What install.sh's build and bundle steps need from the "repo":
    /// Resources/Info.plist, Resources/AppIcon.icns and a binary at the fake
    /// swift's bin path.
    func prepareInstall() throws {
        // An install test starts with nothing at $APP unless it writes a
        // bundle there: the Info.plist written for the backstop's binary
        // check would otherwise leave a bundle with no binary at $APP.
        try fm.removeItem(at: app)
        let resources = repoScripts.deletingLastPathComponent().appendingPathComponent("Resources", isDirectory: true)
        try fm.createDirectory(at: resources, withIntermediateDirectories: true)
        try """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict><key>CFBundleIdentifier</key><string>com.kgarg.insomnia</string>
        <key>CFBundleExecutable</key><string>Insomnia</string>
        <key>InsomniaBackstopCommand</key><string>--backstop</string></dict></plist>
        """.write(to: resources.appendingPathComponent("Info.plist"), atomically: true, encoding: .utf8)
        try "icns".write(to: resources.appendingPathComponent("AppIcon.icns"), atomically: true, encoding: .utf8)
        let binroot = root.appendingPathComponent("binroot", isDirectory: true)
        try fm.createDirectory(at: binroot, withIntermediateDirectories: true)
        let binary = binroot.appendingPathComponent("Insomnia")
        try TestScripts.write("#!/bin/bash\nexit 0\n", to: binary)
        try fm.createDirectory(at: plist.deletingLastPathComponent(), withIntermediateDirectories: true)
    }

    func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }

    /// A bundle from an earlier install at $APP, with a binary whose first
    /// line ("previous") tells it apart from the fake build's ("#!/bin/bash").
    func writePreviousApp(at url: URL? = nil) throws {
        let bundle = url ?? app
        try fm.createDirectory(at: bundle.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        try "previous\n".write(to: bundle.appendingPathComponent("Contents/MacOS/Insomnia"), atomically: true, encoding: .utf8)
    }

    /// First line of the binary installed at $APP.
    func installedBinaryFirstLine() throws -> String {
        let text = try String(contentsOf: app.appendingPathComponent("Contents/MacOS/Insomnia"), encoding: .utf8)
        return String(text.split(separator: "\n", omittingEmptySubsequences: false).first ?? "")
    }

    /// A stand-in backstop that records which copy ran and claims success.
    func writeMarkerBackstop(at url: URL, name: String) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try TestScripts.write("#!/bin/bash\nprintf 'backstop \(name) %s\\n' \"$*\" >> \"\(callsLog.path)\"\nexit 0\n", to: url, executable: false)
    }

    func plistOnDisk() throws -> [String: Any] {
        let data = try Data(contentsOf: plist)
        guard let obj = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw FixtureError("the LaunchAgent plist is not a dictionary")
        }
        return obj
    }

    func contents(of dir: URL) throws -> [String] {
        try fm.contentsOfDirectory(atPath: dir.path).sorted()
    }

    // MARK: Scripts

    static var productionScripts: URL {
        // .../Tests/InsomniaTests/ScriptFixture.swift -> .../scripts
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("scripts", isDirectory: true)
    }

    private struct ProductionScripts: Sendable {
        let install: String
        let backstopSharedPatched: String
        let uninstallSharedPatched: String
        let buildAppPatched: String
        let installSharedPatched: String
    }

    private static let cachedProductionScripts: Result<ProductionScripts, Error> = Result {
        let bin = try sharedBinResult.get()
        let src = productionScripts
        let backstopText = try String(contentsOf: src.appendingPathComponent("backstop.sh"), encoding: .utf8)
        let uninstallText = try String(contentsOf: src.appendingPathComponent("uninstall.sh"), encoding: .utf8)
        let buildText = try String(contentsOf: src.appendingPathComponent("build-app.sh"), encoding: .utf8)
        let installText = try String(contentsOf: src.appendingPathComponent("install.sh"), encoding: .utf8)

        let backstopSharedPatched = try patch(backstopText, [
            "PMSET": bin.appendingPathComponent("pmset").path,
            "SUDO": bin.appendingPathComponent("sudo").path,
            "PS": bin.appendingPathComponent("ps").path,
            "KILL": bin.appendingPathComponent("kill").path,
            "SYSCTL": bin.appendingPathComponent("sysctl").path,
            "CHMOD": bin.appendingPathComponent("chmod").path,
            "DEFAULTS": bin.appendingPathComponent("defaults").path,
            "DATE": bin.appendingPathComponent("date").path,
            "MV": bin.appendingPathComponent("mv").path,
            "LOCK_TIMEOUT_SECONDS": "0",
            "COMMAND_TIMEOUT_SECONDS": "1",
            "KILL_GRACE_SECONDS": "1",
        ])

        let uninstallSharedPatched = try patch(uninstallText, [
            "PGREP": bin.appendingPathComponent("pgrep").path,
            "OSASCRIPT": bin.appendingPathComponent("osascript").path,
            "LAUNCHCTL": bin.appendingPathComponent("launchctl").path,
            "SUDO": bin.appendingPathComponent("sudo").path,
            "CODESIGN": bin.appendingPathComponent("codesign").path,
            "DEFAULTS": bin.appendingPathComponent("defaults").path,
            "KILL": bin.appendingPathComponent("kill").path,
            "LOCK_TIMEOUT_SECONDS": "0",
            "QUIT_WAIT_SECONDS": "1",
            "CALL_TIMEOUT_SECONDS": "5",
        ])

        let buildAppPatched = try patch(buildText, [
            "SWIFT": bin.appendingPathComponent("swift").path,
            "CODESIGN": bin.appendingPathComponent("codesign").path,
        ])

        let installSharedPatched = try patch(installText, [
            "QUIT_WAIT_SECONDS": "1",
            "PGREP": bin.appendingPathComponent("pgrep").path,
            "KILL": bin.appendingPathComponent("kill").path,
            "OSASCRIPT": bin.appendingPathComponent("osascript").path,
            "LAUNCHCTL": bin.appendingPathComponent("launchctl").path,
            "SUDO": bin.appendingPathComponent("sudo").path,
            "CODESIGN": bin.appendingPathComponent("codesign").path,
            "CSRUTIL": bin.appendingPathComponent("csrutil").path,
            "SYSCTL": bin.appendingPathComponent("sysctl").path,
            "MV": bin.appendingPathComponent("mv").path,
            "RM": bin.appendingPathComponent("rm").path,
            "RMDIR": bin.appendingPathComponent("rmdir").path,
            "MKTEMP": bin.appendingPathComponent("mktemp").path,
            "MKDIR": bin.appendingPathComponent("mkdir").path,
            "CHMOD": bin.appendingPathComponent("chmod").path,
            "LOCK_TIMEOUT_SECONDS": "0",
            "CALL_TIMEOUT_SECONDS": "5",
        ])

        return ProductionScripts(
            install: installText,
            backstopSharedPatched: backstopSharedPatched,
            uninstallSharedPatched: uninstallSharedPatched,
            buildAppPatched: buildAppPatched,
            installSharedPatched: installSharedPatched
        )
    }

    private func writeScriptCopies() throws {
        let scripts = try Self.cachedProductionScripts.get()
        try Self.patch(scripts.backstopSharedPatched, [
            "INSOMNIA_BIN": fakeInsomnia.path,
            "INSOMNIA_INFO": appInfo.path,
        ]).write(to: backstop, atomically: true, encoding: .utf8)

        try Self.patch(scripts.uninstallSharedPatched, [
            "APP": app.path,
            "SUDOERS": sudoers.path,
        ]).write(to: uninstall, atomically: true, encoding: .utf8)

        // build-app.sh (run by install.sh from $ROOT/scripts): build and
        // signing go to the fakes.
        let buildApp = repoScripts.appendingPathComponent("build-app.sh")
        try scripts.buildAppPatched.write(to: buildApp, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: buildApp.path)

        try writeInstallCopies(extraConstants: [:])
    }

    /// install.sh: every $HOME-derived path and every tool is redirected
    /// into the fixture (signing, sudo, launchctl included; the build goes
    /// through the patched build-app.sh above). Tests that need another
    /// constant (the real CODESIGN) rewrite both copies with it.
    func writeInstallCopies(extraConstants: [String: String]) throws {
        let scripts = try Self.cachedProductionScripts.get()
        let patchedInstall: String
        if extraConstants.isEmpty {
            patchedInstall = try Self.patch(scripts.installSharedPatched, [
                "APP_DIR": appsDir.path,
                "APP_SUPPORT": home.path,
                "LOG_DIR": home.appendingPathComponent("Logs").path,
                "LAUNCH_AGENTS": home.appendingPathComponent("LaunchAgents").path,
                "SUDOERS": sudoers.path,
            ])
        } else {
            patchedInstall = try Self.patch(scripts.install, [
                "QUIT_WAIT_SECONDS": "1",
                "APP_DIR": appsDir.path,
                "APP_SUPPORT": home.path,
                "LOG_DIR": home.appendingPathComponent("Logs").path,
                "LAUNCH_AGENTS": home.appendingPathComponent("LaunchAgents").path,
                "SUDOERS": sudoers.path,
                "PGREP": bin.appendingPathComponent("pgrep").path,
                "KILL": bin.appendingPathComponent("kill").path,
                "OSASCRIPT": bin.appendingPathComponent("osascript").path,
                "LAUNCHCTL": bin.appendingPathComponent("launchctl").path,
                "SUDO": bin.appendingPathComponent("sudo").path,
                "CODESIGN": bin.appendingPathComponent("codesign").path,
                "CSRUTIL": bin.appendingPathComponent("csrutil").path,
                "SYSCTL": bin.appendingPathComponent("sysctl").path,
                "MV": bin.appendingPathComponent("mv").path,
                "RM": bin.appendingPathComponent("rm").path,
                "RMDIR": bin.appendingPathComponent("rmdir").path,
                "MKTEMP": bin.appendingPathComponent("mktemp").path,
                "MKDIR": bin.appendingPathComponent("mkdir").path,
                "CHMOD": bin.appendingPathComponent("chmod").path,
                "LOCK_TIMEOUT_SECONDS": "0",
                "CALL_TIMEOUT_SECONDS": "5",
            ].merging(extraConstants) { $1 })
        }
        try patchedInstall.write(to: install, atomically: true, encoding: .utf8)
        // The redirected copy runs past the INSOMNIA_HOME refusal: that
        // variable is what makes the backstop copy it installs act on the
        // fixture instead of ~/Library. The plain copy keeps the refusal.
        let redirected = try Self.replaceOnce(patchedInstall, #"if [[ -n "${INSOMNIA_HOME:-}" ]]; then"#, with: "if false; then")
        try redirected.write(to: installRedirected, atomically: true, encoding: .utf8)
    }

    /// A bundle the way a release zip carries it: Info.plist, a marker
    /// executable (or a real Mach-O, a copy of /usr/bin/true, when `machO`
    /// is set so the real codesign can sign the bundle) and the sealed
    /// backstop (the fixture's patched copy, so install.sh's recovery step
    /// acts on the fixture). What the fake codesign says about its signature
    /// is set with `setMode("codesign", ...)` and `setSigning(...)`.
    func writePrebuiltApp(bundleID: String = "com.kgarg.insomnia", version: String = "0.1.0", withBackstop: Bool = true, machO: Bool = false) throws -> URL {
        let app = root.appendingPathComponent("dist/Insomnia.app", isDirectory: true)
        try fm.createDirectory(at: app.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        try fm.createDirectory(at: app.appendingPathComponent("Contents/Resources"), withIntermediateDirectories: true)
        try """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
        <key>CFBundleExecutable</key><string>Insomnia</string>
        <key>CFBundleIdentifier</key><string>\(bundleID)</string>
        <key>CFBundlePackageType</key><string>APPL</string>
        <key>CFBundleShortVersionString</key><string>\(version)</string>
        <key>InsomniaBackstopCommand</key><string>--backstop</string>
        </dict></plist>
        """.write(to: app.appendingPathComponent("Contents/Info.plist"), atomically: true, encoding: .utf8)
        if machO {
            try fm.copyItem(atPath: "/usr/bin/true", toPath: app.appendingPathComponent("Contents/MacOS/Insomnia").path)
        } else {
            try "prebuilt".write(to: app.appendingPathComponent("Contents/MacOS/Insomnia"), atomically: true, encoding: .utf8)
        }
        if withBackstop {
            try fm.copyItem(at: backstop, to: app.appendingPathComponent("Contents/Resources/backstop.sh"))
        }
        return app
    }

    /// What the fake codesign reports for `-dvv`: "adhoc", or
    /// "developer-id:<team>" for a Developer ID Application signature.
    func setSigning(_ value: String) {
        try? value.write(to: root.appendingPathComponent("codesign.signing"), atomically: true, encoding: .utf8)
    }

    /// Rewrites `NAME=...` constant lines. Every name must match exactly one
    /// line, so a renamed constant in the script fails loudly here instead of
    /// letting a test run the real tool.
    static func patch(_ text: String, _ constants: [String: String]) throws -> String {
        var lines = text.components(separatedBy: "\n")
        for (name, value) in constants {
            let hits = lines.indices.filter { lines[$0].hasPrefix("\(name)=") }
            guard hits.count == 1 else {
                throw FixtureError("expected exactly one '\(name)=' line, found \(hits.count)")
            }
            guard !value.contains("'") else { throw FixtureError("fixture path contains a quote: \(value)") }
            lines[hits[0]] = "\(name)='\(value)'"
        }
        return lines.joined(separator: "\n")
    }

    /// Replaces one exact line; fails loudly if the script no longer has it.
    static func replaceOnce(_ text: String, _ exact: String, with replacement: String) throws -> String {
        guard text.components(separatedBy: exact).count == 2 else {
            throw FixtureError("expected exactly one occurrence of '\(exact)'")
        }
        return text.replacingOccurrences(of: exact, with: replacement)
    }

    // MARK: Fakes

    /// An app bundle's Info.plist, with InsomniaResumeFrozenVersion set to
    /// `resumeFrozenVersion` as an integer, or without the key when nil.
    static func infoPlist(resumeFrozenVersion: String?) -> String {
        let key = resumeFrozenVersion.map { "<key>InsomniaResumeFrozenVersion</key><integer>\($0)</integer>" } ?? ""
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict><key>CFBundleExecutable</key><string>Insomnia</string>\(key)</dict></plist>

        """
    }

    private static let sharedBinResult: Result<URL, Error> = Result {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("insomnia-script-fakes-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try writeSharedFakes(to: dir)
        for name in SharedFakeBinCleanup.toolNames {
            try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.appendingPathComponent(name).path)
        }
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        SharedFakeBinCleanup.register(dir)
        return dir
    }

    private static func writeFake(
        _ name: String, _ body: String, in bin: URL,
        file: StaticString = #fileID, line: UInt = #line
    ) throws {
        let url = bin.appendingPathComponent(name)
        try TestScripts.write("#!/bin/bash\n" + body, to: url, file: file, line: line)
    }

    private static func writeSharedFakes(to bin: URL) throws {
        // sudo: `-n <cmd>` is the pmset path and succeeds or fails by mode
        // without running anything. `rm`/`test` run unprivileged, and only
        // on a path inside the fixture.
        // Mode "hang" behaves like a pmset that never returns.
        // Mode "auth-fail": every form that would prompt (visudo, install)
        // fails like a wrong password, and `-n` forms fail as unpermitted.
        // Mode "rule-not-effective": authentication passes and the rule is
        // installed, but `sudo -n -l <pmset ...>` still says no. Mode
        // "rule-gone-under-lock": `sudo -n -l` says yes while nobody holds
        // the recovery lock and no while someone does, the way a rule removed
        // by an uninstall.sh that held the lock first answers to a run that
        // then takes it. In mode "rule-check-hangs" `sudo -n -l` never
        // answers and ignores SIGTERM; in "rule-check-hangs-under-lock" it
        // never answers while the lock is held and stops on SIGTERM; in
        // "rule-check-ignores-term-under-lock" it never answers while the
        // lock is held and ignores SIGTERM (see sudoHangHere).
        // visudo checks the candidate file exists, is non-empty and grants
        // pmset, so an installer that validated the wrong path or an empty
        // heredoc cannot pass here.
        try writeFake("sudo", """
        r="${INSOMNIA_FX_ROOT:?}"
        calls="$r/calls.log"
        printf 'sudo %s\\n' "$*" >> "$calls"
        mode=ok
        if [[ -f "$r/sudo.mode" ]]; then mode=""; IFS= read -r mode < "$r/sudo.mode" || true; fi
        \(sudoHangHere())
        \(lockHeldHere())
        # "ignore-term" and "closes-fd9" behave like a pmset that ignores
        # SIGTERM: they live until the test creates the release file (or the
        # fixture is destroyed, or a 60 s wall-clock watchdog), so a test decides when
        # the command ends instead of racing a wall-clock sleep. On exit they
        # write command.ended = released | watchdog, so a test can tell a
        # command that is still alive (no file) from one that ended, and why.
        case "${1:-}" in
          -n) if [[ "${2:-}" == -l ]]; then
                case "$mode" in
                  auth-fail|rule-not-effective) exit 1 ;;
                  rule-gone-under-lock) if lock_held; then exit 1; fi; exit 0 ;;
                  rule-check-hangs) hang_on_term ignore ;;
                  rule-check-hangs-under-lock) if lock_held; then hang_on_term stop; fi; exit 0 ;;
                  rule-check-ignores-term-under-lock) if lock_held; then hang_on_term ignore; fi; exit 0 ;;
                  *) exit 0 ;;
                esac
              fi
              case "$mode" in
                ok) exit 0 ;;
                hang) exec /bin/sleep 60 ;;
                ignore-term) trap '' TERM; deadline=$(( SECONDS + 60 ))
                  while [[ ! -e "$r/release" && -d "$r" && $SECONDS -lt $deadline ]]; do /bin/sleep 0.1; done
                  if [[ -e "$r/release" ]]; then echo released > "$r/command.ended"
                  elif [[ -d "$r" ]]; then echo watchdog > "$r/command.ended"; fi
                  exit 0 ;;
                closes-fd9) exec 9<&-; trap '' TERM; deadline=$(( SECONDS + 60 ))
                  while [[ ! -e "$r/release" && -d "$r" && $SECONDS -lt $deadline ]]; do /bin/sleep 0.1; done
                  if [[ -e "$r/release" ]]; then echo released > "$r/command.ended"
                  elif [[ -d "$r" ]]; then echo watchdog > "$r/command.ended"; fi
                  exit 0 ;;
                # "logs-term": like "ignore-term", and every SIGTERM it gets
                # is logged as "sudo SIGTERM" (see sudoHangHere).
                logs-term) hang_on_term ignore ;;
                # "drops-fd9-logs-signals": like "logs-term", after closing
                # its fd 9 the way sudo does, and every SIGHUP it gets is
                # logged as "sudo SIGHUP".
                drops-fd9-logs-signals) exec 9<&-; trap 'echo "sudo SIGHUP" >> "$calls"' HUP; hang_on_term ignore ;;
                # "signals-self": for SIGTERM and then SIGHUP, a shell that
                # inherits this command's signal actions sends itself the
                # signal and, if it is still there afterwards, logs "sudo
                # SURVIVED <signal>". Then it exits 0.
                signals-self) for s in TERM HUP; do /bin/bash -c 'kill -"$1" $$; printf "sudo SURVIVED %s\\n" "$1" >> "$2"' bash "$s" "$calls"; done
                  printf 'sudo SIGNALS-CHECKED\\n' >> "$calls"; exit 0 ;;
                # "status-delayed": finds the status files of the backstop
                # call that runs it (the .pid file holding its own pid),
                # changes two of them and exits 0. The .pid file then names
                # the process in sentinel.pid, the way a pid the kernel gave
                # to another process after this one was reaped would, and a
                # FIFO stands where the call's status goes, so the
                # supervisor's status write waits until the test opens the
                # FIFO to read it (see drainStatusFIFOs).
                status-delayed) base=""
                  for (( i = 0; i < 50; i++ )); do
                    for f in "$r/home"/.backstop.*.pid; do
                      pid_val=""
                      if [[ -f "$f" ]]; then IFS= read -r pid_val < "$f" || true; fi
                      if [[ "$pid_val" == "$$" ]]; then base="${f%.pid}"; break 2; fi
                    done
                    /bin/sleep 0.1
                  done
                  [[ -n "$base" ]] || exit 0
                  spid=""
                  IFS= read -r spid < "$r/sentinel.pid" || true
                  printf '%s\\n' "$spid" > "$base.pid"
                  /usr/bin/mkfifo "$base.rc"
                  printf 'sudo STATUS-DELAYED\\n' >> "$calls"
                  exit 0 ;;
                *) exit 1 ;;
              esac ;;
          visudo)
            if [[ "$mode" == auth-fail ]]; then echo "sudo: 3 incorrect password attempts" >&2; exit 1; fi
            # "swap-prebuilt": someone replaces the --app bundle at its path
            # (writePrebuiltApp's dist/Insomnia.app) while the password prompt waits.
            if [[ "$mode" == swap-prebuilt ]]; then printf 'swapped' > "$r/dist/Insomnia.app/Contents/MacOS/Insomnia"; fi
            f=""; for a in "$@"; do f="$a"; done
            # Rejects unless the file is non-empty and has the rule.
            has_rule=0
            if [[ -s "$f" ]]; then
              while IFS= read -r line || [[ -n "$line" ]]; do
                if [[ "$line" == *'NOPASSWD: /usr/bin/pmset'* ]]; then has_rule=1; break; fi
              done < "$f"
            fi
            if (( has_rule == 0 )); then
              printf 'sudo VISUDO-REJECTED %s\\n' "$*" >> "$calls"
              exit 1
            fi
            exit 0 ;;
          install)
            if [[ "$mode" == auth-fail ]]; then echo "sudo: 3 incorrect password attempts" >&2; exit 1; fi
            src=""; dst=""
            for a in "$@"; do src="$dst"; dst="$a"; done
            case "$dst" in "$r"/*) /bin/mkdir -p "${dst%/*}"; /bin/cp "$src" "$dst"; exit 0 ;; esac
            printf 'sudo REFUSED %s\\n' "$*" >> "$calls"; exit 1 ;;
          rm|test)
            for a in "$@"; do
              case "$a" in "$r"/*) exec "$@" ;; esac
            done
            printf 'sudo REFUSED %s\\n' "$*" >> "$calls"; exit 1 ;;
          *) exit 1 ;;
        esac
        """, in: bin)
        try writeFake("pmset", """
        calls="${INSOMNIA_FX_ROOT:?}/calls.log"
        printf 'pmset DIRECT %s\\n' "$*" >> "$calls"
        exit 99
        """, in: bin)
        // swift / codesign: install.sh's build and signing steps, redirected
        // to a fake binary inside the fixture.
        try writeFake("swift", """
        r="${INSOMNIA_FX_ROOT:?}"
        calls="$r/calls.log"
        printf 'swift %s\\n' "$*" >> "$calls"
        for a in "$@"; do [[ "$a" == --show-bin-path ]] && { printf '%s/binroot\\n' "$r"; exit 0; }; done
        exit 0
        """, in: bin)
        // mv: install.sh's and backstop.sh's MV. Runs /bin/mv unless a line
        // of mv.fail, "<from pattern>|<to pattern>" (bash globs), matches the
        // move; then it logs "mv FAILED <from> <to>" and exits 1 like a
        // refused rename, and both paths stay as they were.
        try writeFake("mv", """
        r="${INSOMNIA_FX_ROOT:?}"
        calls="$r/calls.log"
        args=(); for a in "$@"; do [[ "$a" == -* ]] || args+=("$a"); done
        from="${args[0]:-}"; to="${args[1]:-}"
        if [[ -f "$r/mv.fail" ]]; then
          while IFS='|' read -r f t; do
            # The patterns are globs, so they stay unquoted.
            # shellcheck disable=SC2053
            if [[ -n "$f" && "$from" == $f && "$to" == $t ]]; then
              printf 'mv FAILED %s %s\\n' "$from" "$to" >> "$calls"
              echo "mv: rename $from to $to: Permission denied" >&2
              exit 1
            fi
          done < "$r/mv.fail"
        fi
        exec /bin/mv "$@"
        """, in: bin)
        // rm, rmdir, mktemp, mkdir: install.sh's RM, RMDIR, MKTEMP and MKDIR.
        // Each call is logged and then made by the real tool, so a test can
        // tell a file removed or created through the fixed-path variable from
        // one handled by a bare name. (Its CHMOD is the chmod fake below.)
        for (tool, real) in [("rm", "/bin/rm"), ("rmdir", "/bin/rmdir"), ("mktemp", "/usr/bin/mktemp"), ("mkdir", "/bin/mkdir")] {
            try writeFake(tool, """
            calls="${INSOMNIA_FX_ROOT:?}/calls.log"
            printf '\(tool)%s\\n' "${*:+ $*}" >> "$calls"
            exec \(real) "$@"
            """, in: bin)
        }
        try writeFake("csrutil", """
        r="${INSOMNIA_FX_ROOT:?}"
        mode=enabled
        if [[ -f "$r/csrutil.mode" ]]; then mode=""; IFS= read -r mode < "$r/csrutil.mode" || true; fi
        case "$mode" in
          fail) echo 'System Integrity Protection status: enabled.'; exit 1 ;;
          unknown) echo 'System Integrity Protection status: unknown (Custom Configuration).' ;;
          *) echo "System Integrity Protection status: $mode." ;;
        esac
        """, in: bin)
        // codesign: signing is recorded and succeeds. `-d -r-` prints a
        // fixed designated requirement the way codesign does (on stderr,
        // with the "# " an implicit requirement carries). `-dvv` describes
        // the signature per codesign.signing (adhoc | developer-id:<team>).
        // `--verify` passes unless mode "verify-fails"; mode
        // "deep-verify-fails" fails only the `--deep` form install.sh runs
        // on a prebuilt bundle, and "requirement-verify-fails" only the
        // `-R=` form (the agent's pinned check). A path listed in
        // codesign.rejects (see `rejectSignature(of:)`) fails every form.
        // Mode "verify-hangs": `--verify` never answers (see hangHere);
        // "verify-hangs-under-lock": only while someone holds the recovery
        // lock. `--verify -R=<requirement> <pid>`, which install.sh and
        // uninstall.sh run for each pid pgrep printed, answers from
        // codesign.pid/<pid> (see insomniaProcesses): its first line is the
        // exit status, the rest goes to stderr. With no file it says
        // "<pid>: No such process" and exits 1, as codesign does for a
        // process that is gone. Its own codesign-pid.mode: "fail" (exit 1
        // whatever the file says) or "hang" (never answers). A pid check in
        // any other form, or against any requirement but Kong's client's
        // (apiClientRequirement), logs "codesign BAD-REQUIREMENT", which
        // fails the test (see tearDown), and exits 64.
        try writeFake("codesign", """
        r="${INSOMNIA_FX_ROOT:?}"
        calls="$r/calls.log"
        printf 'codesign %s\\n' "$*" >> "$calls"
        mode=ok
        if [[ -f "$r/codesign.mode" ]]; then mode=""; IFS= read -r mode < "$r/codesign.mode" || true; fi
        \(hangHere("codesign"))
        \(lockHeldHere())
        target=""; for a in "$@"; do target="$a"; done
        if [[ "$1" == --verify && "$target" =~ ^[0-9]+$ ]]; then
          if [[ $# != 3 || "$2" != '-R=\(Self.apiClientRequirement)' ]]; then
            echo "codesign BAD-REQUIREMENT" >> "$calls"
            echo "fake codesign: pid $target checked against another requirement: $*" >&2
            exit 64
          fi
          pidmode=ok
          if [[ -f "$r/codesign-pid.mode" ]]; then pidmode=""; IFS= read -r pidmode < "$r/codesign-pid.mode" || true; fi
          if [[ "$pidmode" == hang ]]; then hang_here; fi
          if [[ "$pidmode" == fail ]]; then echo "codesign: internal error in Code Signing subsystem" >&2; exit 1; fi
          if [[ ! -f "$r/codesign.pid/$3" ]]; then echo "$3: No such process" >&2; exit 1; fi
          status=1
          {
            IFS= read -r status || true
            while IFS= read -r line || [[ -n "$line" ]]; do
              printf '%s\\n' "$line" >&2
            done
          } < "$r/codesign.pid/$3"
          exit "$status"
        fi
        signing=adhoc
        if [[ -f "$r/codesign.signing" ]]; then signing=""; IFS= read -r signing < "$r/codesign.signing" || true; fi
        last=""; deep=0; pinned=0; for a in "$@"; do last="$a"; [[ "$a" == --deep ]] && deep=1; [[ "$a" == -R=* ]] && pinned=1; done
        for a in "$@"; do
          case "$a" in
            -r-) echo "Executable=$last/Contents/MacOS/Insomnia" >&2; echo '# designated => \(Self.requirement)' >&2; exit 0 ;;
            -dvv) echo "Executable=$last/Contents/MacOS/Insomnia" >&2; echo "Identifier=com.kgarg.insomnia" >&2
                  case "$signing" in
                    developer-id:*) echo "Authority=Developer ID Application: Tester (${signing#developer-id:})" >&2
                                    echo "Authority=Developer ID Certification Authority" >&2
                                    echo "Authority=Apple Root CA" >&2
                                    echo "TeamIdentifier=${signing#developer-id:}" >&2 ;;
                    *) echo "Signature=adhoc" >&2; echo "TeamIdentifier=not set" >&2 ;;
                  esac
                  exit 0 ;;
            --verify)
              if [[ "$mode" == verify-hangs ]]; then hang_here; fi
              if [[ "$mode" == verify-hangs-under-lock ]] && lock_held; then hang_here; fi
              if [[ -f "$r/codesign.rejects" ]]; then
                while IFS= read -r rej || [[ -n "$rej" ]]; do
                  if [[ "$rej" == "$last" ]]; then
                    echo "$last: does not satisfy its designated Requirement" >&2
                    exit 3
                  fi
                done < "$r/codesign.rejects"
              fi
              if [[ "$mode" == verify-fails || ( "$mode" == deep-verify-fails && $deep == 1 ) || ( "$mode" == requirement-verify-fails && $pinned == 1 ) ]]; then echo "$last: a sealed resource is missing or invalid" >&2; exit 1; fi
              exit 0 ;;
          esac
        done
        exit 0
        """, in: bin)
        // ps: answers from ps.table. Modes: "fail" (exit 2 with an error
        // line, like a broken ps) and "garbage" (exit 0 with nonsense).
        try writeFake("ps", """
        r="${INSOMNIA_FX_ROOT:?}"
        calls="$r/calls.log"
        printf 'ps %s\\n' "$*" >> "$calls"
        mode=ok
        if [[ -f "$r/ps.mode" ]]; then mode=""; IFS= read -r mode < "$r/ps.mode" || true; fi
        if [[ "$mode" == fail ]]; then echo "ps: cannot read process table" >&2; exit 2; fi
        if [[ "$mode" == garbage ]]; then echo "not a process line"; exit 0; fi
        pid=""; for a in "$@"; do pid="$a"; done
        [[ -f "$r/ps.table" ]] || exit 1
        while IFS='|' read -r p lstart stat uid; do
          if [[ "$p" == "$pid" ]]; then printf '%s %s %s\\n' "$lstart" "$stat" "$uid"; exit 0; fi
        done < "$r/ps.table"
        exit 1
        """, in: bin)
        try writeFake("kill", """
        r="${INSOMNIA_FX_ROOT:?}"
        calls="$r/calls.log"
        printf 'kill %s\\n' "$*" >> "$calls"
        fail=""
        if [[ -f "$r/kill.fail.mode" ]]; then IFS= read -r fail < "$r/kill.fail.mode" || true; fi
        for f in $fail; do [[ "$f" == "${2:-}" ]] && exit 1; done
        exit 0
        """, in: bin)
        // sysctl: `-n kern.bootsessionuuid` reads boot.uuid and is not
        // logged (backstop.sh asks on every run; it changes nothing).
        // `-n hw.optional.arm64` is logged and reads 1, an Apple Silicon Mac
        // (also what a shell under Rosetta reads there). Mode "intel-0"
        // reads 0; "intel-missing" fails the way sysctl does for a key the
        // Mac lacks.
        try writeFake("sysctl", """
        r="${INSOMNIA_FX_ROOT:?}"
        calls="$r/calls.log"
        if [[ "$*" == "-n hw.optional.arm64" ]]; then
          printf 'sysctl %s\\n' "$*" >> "$calls"
          mode=ok
          if [[ -f "$r/sysctl.mode" ]]; then mode=""; IFS= read -r mode < "$r/sysctl.mode" || true; fi
          case "$mode" in
            intel-0) echo 0 ;;
            intel-missing) echo "sysctl: unknown oid 'hw.optional.arm64'" >&2; exit 1 ;;
            *) echo 1 ;;
          esac
          exit 0
        fi
        [[ -f "$r/boot.uuid" ]] || exit 1
        boot_uuid=""
        IFS= read -r boot_uuid < "$r/boot.uuid" || true
        printf '%s' "$boot_uuid"
        """, in: bin)
        // chmod: recorded in chmod.calls, apart from calls.log, then run for
        // real so the modes still change. A path listed in chmod.fail fails
        // the way an immutable file does.
        try writeFake("chmod", """
        r="${INSOMNIA_FX_ROOT:?}"
        printf 'chmod %s\\n' "$*" >> "$r/chmod.calls"
        if [[ -f "$r/chmod.fail" ]]; then
          while IFS= read -r p || [[ -n "$p" ]]; do
            if [[ "$p" == "${2:-}" ]]; then
              echo "chmod: ${2:-}: Operation not permitted" >&2
              exit 1
            fi
          done < "$r/chmod.fail"
        fi
        exec /bin/chmod "$@"
        """, in: bin)
        // Insomnia --resume-frozen: reads its entries from standard input,
        // one "<pid> <startedAt> <micros> <boot>" line each, and records the
        // call as "Insomnia <arguments> < <line>; <line>; ...". Answers one
        // "<pid> <word>" line per entry, the word from insomnia.table
        // (pid|word) or "resumed" for a pid without a row; exit 0 when every
        // word is resumed or gone, 1 otherwise. Writes its parent's pid to
        // insomnia.ppid, and the inode of the file open on its fd 9 to
        // insomnia.fd9 (empty without an fd 9). Modes: "raw" prints insomnia.output verbatim and
        // exits with insomnia.status. "hang" prints its answer and then
        // sleeps for 300 s, so only a signal ends it in time. "hold" waits
        // until insomnia.release exists (30 s at most), records "Insomnia
        // released", and then answers as usual. A test that
        // needs SIGTERM ignored runs the backstop with it ignored (see
        // ScriptFixture.run): the fake inherits that from its first
        // instruction, so no trap has to be in place before the signal.
        try writeFake("Insomnia", """
        r="${INSOMNIA_FX_ROOT:?}"
        calls="$r/calls.log"
        input=()
        while IFS= read -r line || [[ -n "$line" ]]; do input+=("$line"); done
        joined=""
        for line in "${input[@]}"; do joined="${joined:+$joined; }$line"; done
        printf 'Insomnia %s < %s\\n' "$*" "$joined" >> "$calls"
        echo "$PPID" > "$r/insomnia.ppid"
        if [[ -e /dev/fd/9 ]]; then stat -f %i /dev/fd/9 > "$r/insomnia.fd9"; else : > "$r/insomnia.fd9"; fi
        mode=ok
        if [[ -f "$r/insomnia.mode" ]]; then mode=""; IFS= read -r mode < "$r/insomnia.mode" || true; fi
        if [[ "$mode" == hold ]]; then
          for (( i = 0; i < 300; i++ )); do
            [[ -f "$r/insomnia.release" ]] && break
            /bin/sleep 0.1
          done
          printf 'Insomnia released\\n' >> "$calls"
        fi
        if [[ "$mode" == raw ]]; then
          cat "$r/insomnia.output"
          raw_status=1
          IFS= read -r raw_status < "$r/insomnia.status" || true
          exit "$raw_status"
        fi
        status=0
        for line in "${input[@]}"; do
          pid="${line%% *}"
          word=resumed
          if [[ -f "$r/insomnia.table" ]]; then
            while IFS='|' read -r p w; do [[ "$p" == "$pid" ]] && word="$w"; done < "$r/insomnia.table"
          fi
          printf '%s %s\\n' "$pid" "$word"
          case "$word" in resumed|gone) ;; *) status=1 ;; esac
        done
        [[ "$mode" == hang ]] && exec /bin/sleep 300
        exit "$status"
        """, in: bin)
        // date: the real tool, except that with date.mode present the stamp
        // a moved-aside session.json is named after (`-u +%Y%m%dT%H%M%SZ`)
        // is the mode's text, so a test can take that exact name first.
        // Not logged: it changes nothing.
        try writeFake("date", """
        r="${INSOMNIA_FX_ROOT:?}"
        if [[ "$*" == "-u +%Y%m%dT%H%M%SZ" && -f "$r/date.mode" ]]; then
          d=""
          IFS= read -r d < "$r/date.mode" || true
          printf '%s\\n' "$d"
          exit 0
        fi
        exec /bin/date "$@"
        """, in: bin)
        // defaults: an NSAppSleepDisabled table per domain (defaults.table,
        // `domain|value` with the value as `defaults read` prints a bool: 1
        // or 0). `read` prints it or fails like the real tool when absent;
        // `write -bool` and `delete` edit the table, and `delete` of an
        // absent key fails like the real tool. Mode "fail" makes every
        // write and delete fail; "fail:<domain>" only that domain's. Mode
        // "unreachable" (or "unreachable:<domain>") fails every command,
        // read included, the way a cfprefsd that does not answer would:
        // non-zero without any absent-key message. Mode "hang" (or
        // "hang:<domain>") never answers; see hangHere. defaults.wording
        // picks the message for an absent key: macOS 26's "does not exist"
        // by default, "27-key" for macOS 27's "Could not find key" (a
        // domain that exists) and "27-domain" for its "Domain ... not
        // found" (a domain with no preferences at all).
        try writeFake("defaults", """
        r="${INSOMNIA_FX_ROOT:?}"
        calls="$r/calls.log"
        printf 'defaults %s\\n' "$*" >> "$calls"
        mode=ok
        if [[ -f "$r/defaults.mode" ]]; then mode=""; IFS= read -r mode < "$r/defaults.mode" || true; fi
        table="$r/defaults.table"
        cmd="${1:-}"; domain="${2:-}"; key="${3:-}"
        [[ "$key" == NSAppSleepDisabled ]] || { echo "fake defaults: unexpected key '$key'" >&2; exit 2; }
        found_val=""
        lookup() {
          [[ -f "$table" ]] || return 1
          local d v
          while IFS='|' read -r d v; do
            if [[ "$d" == "$domain" ]]; then found_val="$v"; return 0; fi
          done < "$table"
          return 1
        }
        drop() {
          [[ -f "$table" ]] || return 0
          local lines=() d v
          while IFS='|' read -r d v; do
            if [[ "$d" != "$domain" ]]; then lines+=("$d|$v"); fi
          done < "$table"
          : > "$table"
          if (( ${#lines[@]} > 0 )); then
            printf '%s\\n' "${lines[@]}" > "$table"
          fi
        }
        failing() { [[ "$mode" == fail || "$mode" == "fail:$domain" ]]; }
        absent() {
          local wording=""
          if [[ -f "$r/defaults.wording" ]]; then IFS= read -r wording < "$r/defaults.wording" || true; fi
          case "$wording" in
            27-key) echo "Error: Could not find key '$key' in domain '$domain'." >&2 ;;
            27-domain) echo "Error: Domain '$domain' not found." >&2 ;;
            ""|26) echo "The domain/default pair of ($domain, $key) does not exist" >&2 ;;
            *) echo "fake defaults: unknown wording" >&2; exit 2 ;;
          esac
          exit 1
        }
        \(hangHere("defaults"))
        if [[ "$mode" == hang || "$mode" == "hang:$domain" ]]; then hang_here; fi
        if [[ "$mode" == unreachable || "$mode" == "unreachable:$domain" ]]; then
          echo "fake defaults: cfprefsd did not answer for $domain" >&2; exit 1
        fi
        case "$cmd" in
          read)
            found_val=""
            lookup || absent
            printf '%s\\n' "$found_val"; exit 0 ;;
          write)
            failing && exit 1
            [[ "${4:-}" == -bool ]] || { echo "fake defaults: expected -bool" >&2; exit 2; }
            case "${5:-}" in true|TRUE|yes|YES|1) v=1 ;; false|FALSE|no|NO|0) v=0 ;; *) echo "fake defaults: bad bool" >&2; exit 2 ;; esac
            drop; printf '%s|%s\\n' "$domain" "$v" >> "$table"; exit 0 ;;
          delete)
            failing && exit 1
            lookup || { echo "Domain ($domain) not found." >&2; exit 1; }
            drop; exit 0 ;;
          *) echo "fake defaults: unexpected command '$cmd'" >&2; exit 2 ;;
        esac
        """, in: bin)
        // pgrep: pgrep.mode holds one exit status per line, consumed in
        // order; the last line repeats. Default 1 (not running). An exit 0
        // prints the pids in pgrep.pids, as pgrep prints what it found: by
        // default the app's own (see insomniaProcesses).
        try writeFake("pgrep", """
        r="${INSOMNIA_FX_ROOT:?}"
        calls="$r/calls.log"
        printf 'pgrep %s\\n' "$*" >> "$calls"
        f="$r/pgrep.mode"
        [[ -f "$f" ]] || exit 1
        first=""
        rest=()
        {
          IFS= read -r first || true
          while IFS= read -r line || [[ -n "$line" ]]; do
            rest+=("$line")
          done
        } < "$f"
        if (( ${#rest[@]} > 0 )); then
          printf '%s\\n' "${rest[@]}" > "$f"
        fi
        \(hangHere("pgrep"))
        if [[ "$first" == hang ]]; then hang_here; fi
        if [[ "${first:-1}" == 0 && -f "$r/pgrep.pids" ]]; then
          while IFS= read -r line || [[ -n "$line" ]]; do
            printf '%s\\n' "$line"
          done < "$r/pgrep.pids"
        fi
        exit "${first:-1}"
        """, in: bin)
        for tool in ["pkill", "osascript"] {
            try writeFake(tool, """
            calls="${INSOMNIA_FX_ROOT:?}/calls.log"
            printf '\(tool) %s\\n' "$*" >> "$calls"
            exit 0
            """, in: bin)
        }
        // launchctl: bootout/bootstrap succeed and `print` reports "not
        // loaded" (113) by default. Whatever the mode, a path argument is
        // only accepted when it ends in `.plist` and exists (real launchctl
        // fails with EIO otherwise, for bootstrap and bootout alike); bootout
        // also takes a service target `gui/<uid>/<label>` with no path.
        // Every bootstrap also records whether the recovery lock was held at
        // that moment (LOCK-HELD / LOCK-FREE), to prove the installer keeps
        // its transaction open across the agent replacement.
        // Modes that keep state like launchd: the job starts loaded, bootout
        // unloads it, bootstrap loads it (and fails with 37 while it is
        // loaded), and print reports which.
        //   "loaded": just that.
        //   "loaded-bootstrap-fails-once": the first bootstrap fails (5).
        //   "loaded-unload-fails-after-bootstrap": a bootout after a
        //     bootstrap fails (5) and the job stays loaded.
        //   "loaded-print-fails-once-after-bootstrap": the first print after
        //     a bootstrap fails with an error (1), later ones report state.
        //   "loaded-print-fails-after-bootstrap": every print after a
        //     bootstrap fails with an error.
        //   "loaded-reload-fails-yet-listed": the first bootstrap fails (5);
        //     the second fails (5) too, but leaves a job listed.
        // Fixed answers:
        //   "bootout-fails-still-loaded": bootout exits 5 and print always
        //     lists the job. "ambiguous": bootout and print fail with errors.
        //   "loaded-then-lost": print says loaded once, then not loaded;
        //     bootstrap always fails. "no-then-error": print says not loaded
        //     once, then fails with an error; bootstrap fails.
        //   "bootstrap-fails": nothing is loaded and every bootstrap fails.
        //   "print-hangs": print never answers (see hangHere); bootout succeeds.
        //   "bootout-hangs": bootout never answers (see hangHere); print
        //     lists the job.
        try writeFake("launchctl", """
        r="${INSOMNIA_FX_ROOT:?}"
        calls="$r/calls.log"
        printf 'launchctl %s\\n' "$*" >> "$calls"
        mode=ok
        if [[ -f "$r/launchctl.mode" ]]; then mode=""; IFS= read -r mode < "$r/launchctl.mode" || true; fi
        if [[ "${1:-}" == bootstrap ]]; then
          [[ "${3:-}" == *.plist && -f "${3:-}" ]] || { echo "Bootstrap failed: 5: Input/output error" >&2; exit 5; }
        elif [[ "${1:-}" == bootout && $# -ge 3 ]]; then
          [[ "${3:-}" == *.plist && -f "${3:-}" ]] || { echo "Boot-out failed: 5: Input/output error" >&2; exit 5; }
        elif [[ "${1:-}" == bootout ]]; then
          [[ "${2:-}" == gui/\(Self.processUID)/com.insomnia.backstop ]] || { echo "Boot-out failed: 5: Input/output error" >&2; exit 5; }
        fi
        if [[ "${1:-}" == bootstrap ]]; then
          if /usr/bin/lockf -k -s -t 0 "$r/home/.recovery.lock" /usr/bin/true 2>/dev/null; then
            echo 'launchctl LOCK-FREE during bootstrap' >> "$calls"
          else
            echo 'launchctl LOCK-HELD during bootstrap' >> "$calls"
          fi
          if [[ -f "$r/Applications/Insomnia.app/Contents/MacOS/Insomnia" ]]; then
            first_line=""
            IFS= read -r first_line < "$r/Applications/Insomnia.app/Contents/MacOS/Insomnia" || true
            printf 'launchctl APP-BINARY=%s during bootstrap\\n' "$first_line" >> "$calls"
          else
            echo 'launchctl APP-ABSENT during bootstrap' >> "$calls"
          fi
        fi
        \(hangHere("launchctl"))
        if [[ "${1:-}:$mode" == print:print-hangs ]]; then hang_here; fi
        if [[ "${1:-}:$mode" == bootout:bootout-hangs ]]; then hang_here; fi
        prints=0
        if [[ "${1:-}" == print ]]; then
          prev=0
          if [[ -f "$r/print.count" ]]; then IFS= read -r prev < "$r/print.count" || true; fi
          prints=$(( ${prev:-0} + 1 ))
          printf '%s\\n' "$prints" > "$r/print.count"
        fi
        case "$mode" in
          loaded|loaded-bootstrap-fails-once|loaded-unload-fails-after-bootstrap|loaded-print-fails-once-after-bootstrap|loaded-print-fails-after-bootstrap|loaded-reload-fails-yet-listed)
            unloaded="$r/launchctl.unloaded"; bootstrapped="$r/launchctl.bootstrapped"
            case "${1:-}" in
              bootout)
                if [[ "$mode" == loaded-unload-fails-after-bootstrap && -e "$bootstrapped" ]]; then
                  echo "Boot-out failed: 5: Input/output error" >&2; exit 5
                fi
                : > "$unloaded"; exit 0 ;;
              bootstrap)
                [[ -e "$unloaded" ]] || { echo "Bootstrap failed: 37: Operation already in progress" >&2; exit 37; }
                if [[ "$mode" == loaded-bootstrap-fails-once || "$mode" == loaded-reload-fails-yet-listed ]] && [[ ! -e "$r/bootstrap.failed" ]]; then
                  : > "$r/bootstrap.failed"; echo "Bootstrap failed: 5: Input/output error" >&2; exit 5
                fi
                if [[ "$mode" == loaded-reload-fails-yet-listed ]]; then
                  rm -f "$unloaded"; echo "Bootstrap failed: 5: Input/output error" >&2; exit 5
                fi
                rm -f "$unloaded"; : > "$bootstrapped"; exit 0 ;;
              print)
                if [[ -e "$bootstrapped" ]] && { [[ "$mode" == loaded-print-fails-after-bootstrap ]] \
                    || { [[ "$mode" == loaded-print-fails-once-after-bootstrap ]] && [[ ! -e "$r/print.failed" ]]; }; }; then
                  : > "$r/print.failed"; echo "Could not print domain: 1: Operation not permitted" >&2; exit 1
                fi
                if [[ -e "$unloaded" ]]; then exit 113; fi; exit 0 ;;
            esac ;;
        esac
        case "${1:-}:$mode" in
          bootout:print-hangs) exit 0 ;;
          bootout:ok|bootout:loaded-then-lost|bootout:no-then-error|bootout:bootstrap-fails) exit 0 ;;
          bootstrap:ok) exit 0 ;;
          bootstrap:loaded-then-lost|bootstrap:no-then-error|bootstrap:bootstrap-fails) echo "Bootstrap failed: 5: Input/output error" >&2; exit 5 ;;
          print:loaded-then-lost) if (( prints == 1 )); then exit 0; fi; exit 113 ;;
          print:no-then-error) if (( prints == 1 )); then exit 113; fi; echo "Could not print domain: 1: Operation not permitted" >&2; exit 1 ;;
          print:ok|print:bootstrap-fails) exit 113 ;;
          bootout:ambiguous) echo "Boot-out failed: 1: Operation not permitted" >&2; exit 1 ;;
          print:ambiguous) echo "Could not print domain: 1: Operation not permitted" >&2; exit 1 ;;
          bootout:*) exit 5 ;;
          print:*) exit 0 ;;
          *) exit 1 ;;
        esac
        """, in: bin)
    }

    /// True when nobody holds the recovery lock right now.
    func lockIsFree() throws -> Bool {
        let probe = Process()
        probe.executableURL = URL(fileURLWithPath: "/usr/bin/lockf")
        probe.arguments = ["-k", "-s", "-t", "0", lock.path, "/usr/bin/true"]
        probe.standardOutput = FileHandle.nullDevice
        probe.standardError = FileHandle.nullDevice
        let probeExit = ProcessExit(probe)
        try probe.run()
        probeExit.wait()
        return probe.terminationStatus == 0
    }

    /// Makes the fake codesign's `--verify` fail for the bundle at `url`
    /// only, the way a bundle that is not the build a requirement pins does.
    func rejectSignature(of url: URL) throws {
        let list = root.appendingPathComponent("codesign.rejects")
        let existing = (try? String(contentsOf: list, encoding: .utf8)) ?? ""
        try (existing + url.path + "\n").write(to: list, atomically: true, encoding: .utf8)
    }

    /// A bundle at `url` whose binary's first line is `marker`.
    func writeBundle(at url: URL, marker: String) throws {
        try fm.createDirectory(at: url.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        try "\(marker)\n".write(to: url.appendingPathComponent("Contents/MacOS/Insomnia"), atomically: true, encoding: .utf8)
    }

    /// The agent plist an install writes for the bundle at $APP, pinning
    /// the fake codesign's requirement.
    func writeAgentPlist() throws {
        let dict = LaunchdBackstop.plistDictionary(label: "com.insomnia.backstop", target: BackstopTarget(bundle: app, requirement: requirement, nativeExecutable: app.appendingPathComponent("Contents/MacOS/Insomnia")))
        let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
        try data.write(to: plist)
    }

    /// Makes the fake mv refuse every move whose source and destination
    /// match one of these bash glob patterns.
    func failMoves(_ rules: [(from: String, to: String)]) throws {
        try rules.map { "\($0.from)|\($0.to)\n" }.joined()
            .write(to: root.appendingPathComponent("mv.fail"), atomically: true, encoding: .utf8)
    }

    func setMode(_ name: String, _ value: String) {
        try? value.write(to: root.appendingPathComponent("\(name).mode"), atomically: true, encoding: .utf8)
    }

    /// Which message the fake `defaults` prints for an absent key (see its
    /// comment): "27-key", "27-domain", or "26" (the default) for macOS
    /// 26's. Any other wording makes the fake fail, so a typo cannot pass
    /// for macOS 26.
    func setDefaultsWording(_ wording: String) throws {
        try wording.write(to: root.appendingPathComponent("defaults.wording"), atomically: true, encoding: .utf8)
    }

    /// The word the fake app binary answers per pid; the exit status follows
    /// from the words.
    func insomniaTable(_ rows: [(pid: Int, word: String)]) throws {
        let text = rows.map { "\($0.pid)|\($0.word)" }.joined(separator: "\n") + "\n"
        try text.write(to: root.appendingPathComponent("insomnia.table"), atomically: true, encoding: .utf8)
    }

    /// Makes the fake app binary print exactly `output` and exit `status`,
    /// whatever it is asked.
    func insomniaRaw(_ output: String, status: Int) throws {
        setMode("insomnia", "raw")
        try output.write(to: root.appendingPathComponent("insomnia.output"), atomically: true, encoding: .utf8)
        try String(status).write(to: root.appendingPathComponent("insomnia.status"), atomically: true, encoding: .utf8)
    }

    func psTable(_ rows: [(pid: Int, lstart: String, stat: String, uid: String)]) throws {
        let text = rows.map { "\($0.pid)|\($0.lstart)|\($0.stat)|\($0.uid)" }.joined(separator: "\n") + "\n"
        try text.write(to: root.appendingPathComponent("ps.table"), atomically: true, encoding: .utf8)
    }

    /// The processes named Insomnia: the pids the fake pgrep prints when it
    /// exits 0, and the status the fake `codesign --verify -R=<Kong's
    /// client's requirement> <pid>` exits with for each, with an error line
    /// like codesign's on stderr: 0 for Kong's client, 3 for code that does
    /// not meet the requirement (macOS 26's wording), 1 for a signature
    /// that does not verify. A nil one gets no file, so codesign answers
    /// "No such process" and exits 1, as for a process that is gone.
    func insomniaProcesses(_ rows: [(pid: Int, verify: Int32?)]) throws {
        try rows.map { "\($0.pid)\n" }.joined()
            .write(to: root.appendingPathComponent("pgrep.pids"), atomically: true, encoding: .utf8)
        let dir = root.appendingPathComponent("codesign.pid", isDirectory: true)
        try? fm.removeItem(at: dir)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for row in rows {
            guard let status = row.verify else { continue }
            let stderr: String
            switch status {
            case 0: stderr = ""
            case 1: stderr = "\(row.pid): invalid signature (code or signature have been modified)\n"
            case 3: stderr = "test-requirement: code failed to satisfy specified code requirement(s)\n"
            default: stderr = "\(row.pid): codesign failed with status \(status)\n"
            }
            try "\(status)\n\(stderr)".write(to: dir.appendingPathComponent(String(row.pid)), atomically: true, encoding: .utf8)
        }
    }

    /// What `TZ=UTC LC_ALL=C ps -o lstart=` prints for a start second.
    func lstart(_ epoch: Int) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "EEE MMM d HH:mm:ss yyyy"
        return f.string(from: Date(timeIntervalSince1970: TimeInterval(epoch)))
    }

    /// Shell function for a fake: a call that never answers. It notes in
    /// the call log if it inherited fd 9 (the recovery lock), records its
    /// pid in `<tool>.hung.pid`, ignores SIGTERM and sleeps 60 s, so only a
    /// SIGKILL ends it before then.
    static func hangHere(_ tool: String) -> String {
        """
        hang_here() {
          if { : >&9; } 2>/dev/null; then echo '\(tool) FD9-OPEN' >> "$calls"; fi
          echo $$ > "$r/\(tool).hung.pid"
          trap '' TERM
          exec /bin/sleep 60
        }
        """
    }

    /// Shell function for the fake sudo: a `sudo -n -l` that never answers.
    /// sudo is never sent SIGKILL, so unlike hangHere this one does not
    /// wait for it. `hang_on_term stop` logs "sudo SIGTERM" and exits on
    /// SIGTERM, the way sudo ends a policy check. `hang_on_term ignore` logs
    /// it and keeps running until the test calls releaseCommand (or the
    /// fixture goes, or a 60 s watchdog), then writes command.ended. Both
    /// note an inherited fd 9 and record the pid in `sudo.hung.pid`, once
    /// the SIGTERM trap and the watchdog's deadline are in place. The
    /// watchdog runs on bash's SECONDS, so the fake forks nothing but
    /// /bin/sleep while it waits. A test may signal the fake's process
    /// group as soon as the pid appears, and a signal that killed a `date`
    /// setting the deadline would leave it at 60, ending the fake at once.
    /// A command substitution would also log one signal twice. Bash 3.2
    /// starts it with the shell's pending traps and trap commands, so a
    /// SIGTERM that lands just before the fork runs the trap in both.
    static func sudoHangHere() -> String {
        """
        hang_on_term() {
          if { : >&9; } 2>/dev/null; then echo 'sudo FD9-OPEN' >> "$calls"; fi
          if [[ "$1" == stop ]]; then
            trap 'echo "sudo SIGTERM" >> "$calls"; exit 143' TERM
          else
            trap 'echo "sudo SIGTERM" >> "$calls"' TERM
          fi
          deadline=$(( SECONDS + 60 ))
          echo $$ > "$r/sudo.hung.pid"
          while [[ ! -e "$r/release" && -d "$r" && $SECONDS -lt $deadline ]]; do /bin/sleep 0.1; done
          if [[ -e "$r/release" ]]; then echo released > "$r/command.ended"
          elif [[ -d "$r" ]]; then echo watchdog > "$r/command.ended"; fi
          exit 0
        }
        """
    }

    /// Shell function for a fake: `lock_held` succeeds while someone holds
    /// the recovery lock. It asks lockf for the lock without waiting and
    /// without creating the file, the way lockIsFree does from the test.
    static func lockHeldHere() -> String {
        """
        lock_held() {
          [[ -e "$r/home/.recovery.lock" ]] && ! /usr/bin/lockf -k -s -t 0 "$r/home/.recovery.lock" /usr/bin/true 2>/dev/null
        }
        """
    }

    /// A TMPDIR inside the fixture for one run, so a test can check that
    /// the script leaves no scratch files behind.
    func privateTmp() throws -> URL {
        let dir = root.appendingPathComponent("tmp", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Whether the hung fake of `tool` ran and has since exited.
    func hungProcessGone(_ tool: String, within seconds: Double = 5) -> Bool {
        guard let text = try? String(contentsOf: root.appendingPathComponent("\(tool).hung.pid"), encoding: .utf8),
              let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
        let deadline = Date().addingTimeInterval(seconds)
        repeat {
            if kill(pid, 0) == -1 && errno == ESRCH { return true }
            Thread.sleep(forTimeInterval: 0.1)
        } while Date() < deadline
        return false
    }

    /// What the fake `defaults` holds: one NSAppSleepDisabled value per
    /// domain, as `defaults read` prints a bool (1 or 0).
    func defaultsTable(_ rows: [(domain: String, value: String)]) throws {
        let text = rows.map { "\($0.domain)|\($0.value)" }.joined(separator: "\n") + "\n"
        try text.write(to: root.appendingPathComponent("defaults.table"), atomically: true, encoding: .utf8)
    }

    /// The fake's table after a run: domain to value; absent means no key.
    func defaultsValues() -> [String: String] {
        guard let text = try? String(contentsOf: root.appendingPathComponent("defaults.table"), encoding: .utf8) else { return [:] }
        var out: [String: String] = [:]
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "|", maxSplits: 1).map(String.init)
            if parts.count == 2 { out[parts[0]] = parts[1] }
        }
        return out
    }

    // MARK: State

    func writeState(_ json: String) throws {
        try json.write(to: state, atomically: true, encoding: .utf8)
    }

    func writeConfig(_ json: String) throws {
        try json.write(to: config, atomically: true, encoding: .utf8)
    }

    func writeSession(endsAt: Date) throws {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        let json = #"{"startedAt":"\#(f.string(from: endsAt.addingTimeInterval(-3600)))","endsAt":"\#(f.string(from: endsAt))","extensions":[]}"#
        try json.write(to: session, atomically: true, encoding: .utf8)
    }

    func stateJSON() throws -> [String: Any] {
        let data = try Data(contentsOf: state)
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw FixtureError("state.json is not a JSON object")
        }
        return obj
    }

    /// Everything uninstall.sh would remove on success.
    func installMachinery() throws {
        try fm.createDirectory(at: app.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        try "binary".write(to: app.appendingPathComponent("Contents/MacOS/Insomnia"), atomically: true, encoding: .utf8)
        try Self.infoPlist(resumeFrozenVersion: "1").write(to: appInfo, atomically: true, encoding: .utf8)
        try fm.createDirectory(at: sudoers.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "rule".write(to: sudoers, atomically: true, encoding: .utf8)
        try fm.createDirectory(at: plist.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "plist".write(to: plist, atomically: true, encoding: .utf8)
        try fm.createDirectory(at: logFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "log\n".write(to: logFile, atomically: true, encoding: .utf8)
        try "{}".write(to: config, atomically: true, encoding: .utf8)
        try fm.createDirectory(at: installedBackstop.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: backstop, to: installedBackstop)
    }

    // MARK: Running

    /// Decoded lossily: the fake launchctl copies the first line of the
    /// installed binary into the log, which is Mach-O bytes, not text, for
    /// the fixture the real codesign signs.
    func calls() -> [String] {
        guard let data = try? Data(contentsOf: callsLog) else { return [] }
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
    }

    /// The calls besides those to the logging mktemp, rm, rmdir and mkdir,
    /// which every install run makes for its own scratch files (see
    /// bounded()) and the folders it installs into.
    func callsBesideScratchFiles() -> [String] {
        calls().filter { call in !["mktemp", "rm", "rmdir", "mkdir"].contains { call == $0 || call.hasPrefix($0 + " ") } }
    }

    func chmodCalls() -> [String] {
        guard let text = try? String(contentsOf: root.appendingPathComponent("chmod.calls"), encoding: .utf8) else { return [] }
        return text.split(separator: "\n").map(String.init)
    }

    func clearCalls() {
        try? fm.removeItem(at: callsLog)
    }

    func log() -> String {
        (try? String(contentsOf: logFile, encoding: .utf8)) ?? ""
    }

    /// Environment for the child: no inheritance, so neither the real HOME
    /// nor a TempHome's INSOMNIA_HOME can leak in. HOME is deliberately
    /// unset (see the class comment). INSOMNIA_FX_ROOT points the shared
    /// read-only fake tools at this fixture's private state directory.
    private var childEnvironment: [String: String] {
        [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "INSOMNIA_HOME": home.path,
            "INSOMNIA_FX_ROOT": root.path,
        ]
    }

    /// POSIX mode bits of a file or directory.
    func mode(_ url: URL) throws -> Int {
        let attrs = try fm.attributesOfItem(atPath: url.path)
        guard let m = attrs[.posixPermissions] as? Int else { throw FixtureError("no mode for \(url.path)") }
        return m
    }

    /// Inode of a file, to prove the lock file was retained rather than replaced.
    func inode(_ url: URL) throws -> UInt64 {
        let attrs = try fm.attributesOfItem(atPath: url.path)
        return (attrs[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
    }

    /// Runs a script copy. `fd9` opens that file on descriptor 9 of the child
    /// first, the way uninstall.sh hands its lock handle to the backstop.
    /// `ignoringTerm` starts the script with SIGTERM ignored, which every
    /// process it starts inherits (not combined with `fd9`).
    /// `extraEnvironment` is for install.sh's refusal test and for a
    /// private TMPDIR (see privateTmp). `lastPid` is the script's pid
    /// afterwards: the wrappers exec it, so it is the pid of the process
    /// started here.
    private(set) var lastPid: Int32 = 0

    func run(_ script: URL, _ args: [String] = [], fd9: URL? = nil, ignoringTerm: Bool = false, extraEnvironment: [String: String] = [:]) throws -> (status: Int32, stdout: String, stderr: String) {
        precondition(fd9 == nil || !ignoringTerm, "fd9 and ignoringTerm are not combined")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        if let fd9 {
            p.arguments = ["-c", #"exec 9<>"$0" && exec /bin/bash "$@""#, fd9.path, script.path] + args
        } else if ignoringTerm {
            p.arguments = ["-c", #"trap '' TERM && exec /bin/bash "$@""#, "bash", script.path] + args
        } else {
            p.arguments = [script.path] + args
        }
        p.environment = childEnvironment.merging(extraEnvironment) { $1 }
        p.currentDirectoryURL = root
        // Capture to files rather than pipes: nothing to drain, nothing to deadlock.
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
        lastPid = p.processIdentifier
        childExit.wait()
        return (p.terminationStatus,
                (try? String(contentsOf: outURL, encoding: .utf8)) ?? "",
                (try? String(contentsOf: errURL, encoding: .utf8)) ?? "")
    }

    /// The pid a hung fake of `tool` recorded (see hangHere), once it has
    /// started; nil if it has not within `seconds`.
    func hungPid(_ tool: String, within seconds: Double) -> pid_t? {
        let deadline = Date().addingTimeInterval(seconds)
        repeat {
            if let text = try? String(contentsOf: root.appendingPathComponent("\(tool).hung.pid"), encoding: .utf8),
               let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                return pid
            }
            Thread.sleep(forTimeInterval: 0.05)
        } while Date() < deadline
        return nil
    }

    /// A PATH whose `sleep` waits a quarter second before the sleep it was
    /// asked for, so every poll install.sh and uninstall.sh make is slow, as
    /// on a loaded machine where each fork takes long. The scripts call sleep
    /// by name; the fakes call /bin/sleep. Each call is counted (slowPolls()).
    func slowPollingPath() throws -> String {
        let dir = root.appendingPathComponent("slow-poll", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stub = dir.appendingPathComponent("sleep")
        try TestScripts.write("""
        #!/bin/bash
        echo "$*" >> "\(root.path)/slow-poll.log"
        /bin/sleep 0.25
        exec /bin/sleep "$@"

        """, to: stub)
        return "\(dir.path):/usr/bin:/bin:/usr/sbin:/sbin"
    }

    /// How many times the scripts called the slow `sleep`.
    func slowPolls() -> Int {
        let text = (try? String(contentsOf: root.appendingPathComponent("slow-poll.log"), encoding: .utf8)) ?? ""
        return text.split(separator: "\n").count
    }

    /// Runs a real tool (not a script) with the fixture's environment: the
    /// real codesign for the one test that signs its fixture, and the shells
    /// that read back a command install.sh prints for pasting.
    func runTool(_ exe: String, _ args: [String]) throws -> (status: Int32, output: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.environment = childEnvironment
        p.currentDirectoryURL = root
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        let toolExit = ProcessExit(p)
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        toolExit.wait()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    /// A script started in the background by `spawn`. Nothing in the test
    /// process reaps it but `wait`: Foundation reaps only the Processes it
    /// started, and nothing else here calls waitpid. Until `wait`, its pid
    /// stays its own even after it exits (as a zombie), so `signal` reaches
    /// this child or nothing, never a process that reused the pid.
    final class Spawned {
        let pid: pid_t
        /// Started as the leader of a process group of its own (see spawn).
        let leadsGroup: Bool
        private(set) var status: Int32?

        init(pid: pid_t, leadsGroup: Bool) {
            self.pid = pid
            self.leadsGroup = leadsGroup
        }

        /// Whether the child has exited, checked without reaping it.
        var hasExited: Bool {
            guard status == nil else { return true }
            var info = siginfo_t()
            return waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT) == 0 && info.si_pid == pid
        }

        /// Sends `sig` to the child. Refuses with -1 once `wait` has reaped
        /// it, since the pid may then belong to another process.
        func signal(_ sig: Int32) -> Int32 {
            guard status == nil else { return -1 }
            return kill(pid, sig)
        }

        /// Sends `sig` to every process in the group the child leads, the
        /// way launchd signals what is left of a job's process group once
        /// its main process has exited. Only for a child spawned with
        /// `ownProcessGroup`, so the group holds nothing but the child and
        /// what it started. Refuses with -1 once `wait` has reaped the
        /// child: until then its pid, the group's id, cannot name another
        /// process or group.
        func signalGroup(_ sig: Int32) -> Int32 {
            guard leadsGroup, status == nil else { return -1 }
            return killpg(pid, sig)
        }

        /// Waits for the child to exit, reaps it, and returns its wait
        /// status (-1 if waitpid failed).
        @discardableResult
        func wait() -> Int32 {
            if let status { return status }
            var raw: Int32 = 0
            var reaped: pid_t
            repeat { reaped = waitpid(pid, &raw, 0) } while reaped == -1 && errno == EINTR
            let result = reaped == pid ? raw : -1
            status = result
            return result
        }
    }

    /// Starts `script` under /bin/bash with the same environment (plus
    /// `extraEnvironment`) and working directory as `run`, standard input and output on /dev/null,
    /// and returns without waiting for it. Like a Process, the child gets
    /// no other descriptor of the test process, an empty signal mask and
    /// default signal actions. With `ownProcessGroup` it leads a new process
    /// group, as launchd starts a job, instead of joining the test's.
    func spawn(_ script: URL, extraEnvironment: [String: String] = [:], ownProcessGroup: Bool = false) throws -> Spawned {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addchdir(&actions, root.path)

        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        var mask = sigset_t()
        sigemptyset(&mask)
        var defaults = sigset_t()
        sigfillset(&defaults)
        sigdelset(&defaults, SIGKILL)
        sigdelset(&defaults, SIGSTOP)
        posix_spawnattr_setsigmask(&attr, &mask)
        posix_spawnattr_setsigdefault(&attr, &defaults)
        var flags = POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF
        if ownProcessGroup {
            posix_spawnattr_setpgroup(&attr, 0)
            flags |= POSIX_SPAWN_SETPGROUP
        }
        posix_spawnattr_setflags(&attr, Int16(flags))

        let arguments = ["/bin/bash", script.path]
        let argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
        let environment = childEnvironment.merging(extraEnvironment) { $1 }.map { "\($0.key)=\($0.value)" }
        let envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup($0) } + [nil]
        defer { (argv + envp).forEach { free($0) } }

        var pid: pid_t = 0
        let spawned = posix_spawn(&pid, "/bin/bash", &actions, &attr, argv, envp)
        guard spawned == 0, pid > 0 else { throw FixtureError("posix_spawn /bin/bash \(script.path) failed: \(spawned)") }
        return Spawned(pid: pid, leadsGroup: ownProcessGroup)
    }

    /// A lockf process that holds the recovery lock.
    struct LockHolder {
        let process: Process
        let exit: ProcessExit

        /// Terminates the holder and returns once it has exited.
        func stop() {
            process.terminate()
            exit.wait()
        }
    }

    /// Holds the recovery lock from another process, the way a running app
    /// or a concurrent backstop would, until stopped.
    func holdLock() throws -> LockHolder {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/lockf")
        // The holder waits (not -t 0): a probe below may briefly own the lock
        // at the same instant, and the holder must outlast that, not give up.
        p.arguments = ["-k", "-t", "10", lock.path, "/bin/sleep", "30"]
        let diagURL = root.appendingPathComponent("lock-holder.log")
        fm.createFile(atPath: diagURL.path, contents: nil)
        let diag = try FileHandle(forWritingTo: diagURL)
        defer { try? diag.close() }
        p.standardOutput = diag
        p.standardError = diag
        let holder = LockHolder(process: p, exit: ProcessExit(p))
        try p.run()
        // Wait until the holder really owns the lock.
        var probes: [Int32] = []
        for _ in 0..<50 {
            let probe = Process()
            probe.executableURL = URL(fileURLWithPath: "/usr/bin/lockf")
            probe.arguments = ["-k", "-s", "-t", "0", lock.path, "/usr/bin/true"]
            probe.standardOutput = diag
            probe.standardError = diag
            let probeExit = ProcessExit(probe)
            try probe.run()
            probeExit.wait()
            probes.append(probe.terminationStatus)
            if probe.terminationStatus == 75 { return holder }
            Thread.sleep(forTimeInterval: 0.05)
        }
        p.terminate()
        let text = (try? String(contentsOf: diagURL, encoding: .utf8)) ?? ""
        throw FixtureError("could not take the recovery lock for the contention test; holder running=\(p.isRunning) probes=\(probes) output=\(text)")
    }
}
