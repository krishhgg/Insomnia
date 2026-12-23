import Darwin
import Foundation
import XCTest
@testable import Insomnia

final class BrowserThrottleProcArgsTests: XCTestCase {
    private let chrome = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"

    /// Builds a synthetic `KERN_PROCARGS2` byte buffer matching XNU's layout:
    /// `[4-byte little-endian Int32 argc][exec_path][NUL padding][argv...][trailing]`
    private func makeProcArgs2Buffer(
        argc: Int32,
        execPath: String,
        paddingNuls: Int = 1,
        argv: [[UInt8]],
        terminateLastArg: Bool = true,
        trailing: [UInt8] = []
    ) -> [UInt8] {
        var bytes: [UInt8] = []
        let raw = UInt32(bitPattern: argc)
        bytes.append(UInt8(truncatingIfNeeded: raw))
        bytes.append(UInt8(truncatingIfNeeded: raw >> 8))
        bytes.append(UInt8(truncatingIfNeeded: raw >> 16))
        bytes.append(UInt8(truncatingIfNeeded: raw >> 24))
        bytes.append(contentsOf: execPath.utf8)
        if paddingNuls > 0 {
            bytes.append(contentsOf: repeatElement(0 as UInt8, count: paddingNuls))
        }
        for (index, arg) in argv.enumerated() {
            bytes.append(contentsOf: arg)
            if index < argv.count - 1 || terminateLastArg {
                bytes.append(0)
            }
        }
        bytes.append(contentsOf: trailing)
        return bytes
    }

    private func makeProcArgs2Buffer(
        argc: Int32? = nil,
        execPath: String,
        paddingNuls: Int = 1,
        argv: [String],
        terminateLastArg: Bool = true,
        envp: [String] = []
    ) -> [UInt8] {
        var trailing: [UInt8] = []
        for entry in envp {
            trailing.append(contentsOf: entry.utf8)
            trailing.append(0)
        }
        return makeProcArgs2Buffer(
            argc: argc ?? Int32(argv.count),
            execPath: execPath,
            paddingNuls: paddingNuls,
            argv: argv.map { Array($0.utf8) },
            terminateLastArg: terminateLastArg,
            trailing: trailing
        )
    }

    // MARK: Synthetic KERN_PROCARGS2 parser tests

    func testParseNormalArgv() {
        let expected = [
            chrome,
            ChromiumFlags.occluded,
            ChromiumFlags.renderer,
            "--no-first-run",
        ]
        let buffer = makeProcArgs2Buffer(execPath: chrome, paddingNuls: 1, argv: expected)

        let parsed = ProcArgs.parse(buffer)
        XCTAssertEqual(parsed, expected)
        XCTAssertTrue(ChromiumFlags.hasBothFlags(argv: parsed ?? []))
    }

    func testParseMultipleNulPaddingBytesAfterExecPath() {
        let expected = [chrome, "--flag-a", "--flag-b"]
        for padding in [1, 2, 3, 4, 7, 8, 16] {
            let buffer = makeProcArgs2Buffer(execPath: chrome, paddingNuls: padding, argv: expected)
            XCTAssertEqual(ProcArgs.parse(buffer), expected, "padding=\(padding)")
        }
    }

    func testParsePreservesEmptyArgumentsInsideArgv() {
        let expected = [chrome, "", "--first", "", "", "--last", ""]
        let buffer = makeProcArgs2Buffer(execPath: chrome, paddingNuls: 4, argv: expected)

        XCTAssertEqual(ProcArgs.parse(buffer), expected)

        // Single trailing empty argument must also be preserved.
        let trailingEmpty = [chrome, ""]
        let trailingEmptyBuffer = makeProcArgs2Buffer(execPath: chrome, paddingNuls: 2, argv: trailingEmpty)
        XCTAssertEqual(ProcArgs.parse(trailingEmptyBuffer), trailingEmpty)
    }

    func testParsePreservesSpacesAndQuotesInProfileArguments() {
        let expected = [
            chrome,
            "--user-data-dir=/Users/foo bar/Profile 1",
            "--profile-directory=Work 'Main' Profile",
            "--no-first-run",
        ]
        let buffer = makeProcArgs2Buffer(execPath: chrome, paddingNuls: 3, argv: expected)

        let parsed = ProcArgs.parse(buffer)
        XCTAssertEqual(parsed, expected)
        XCTAssertEqual(
            ChromiumFlags.preservedArgs(argv: parsed ?? []),
            [
                "--user-data-dir=/Users/foo bar/Profile 1",
                "--profile-directory=Work 'Main' Profile",
            ]
        )

        // A path whose value contains both flag names separated by spaces is
        // still one argument and must not count as having the flags set.
        let pathWithFlags = [
            chrome,
            "--user-data-dir=/tmp/\(ChromiumFlags.occluded) \(ChromiumFlags.renderer)",
        ]
        let parsedPathWithFlags = ProcArgs.parse(makeProcArgs2Buffer(execPath: chrome, argv: pathWithFlags))
        XCTAssertEqual(parsedPathWithFlags, pathWithFlags)
        XCTAssertFalse(ChromiumFlags.hasBothFlags(argv: parsedPathWithFlags ?? []))
    }

    func testParseNeverReadsEnvironmentVariablesAfterArgc() {
        let argv = [chrome, "--user-data-dir=/tmp/real"]
        // Place both anti-throttle flags, a fake profile arg, and invalid UTF-8
        // bytes in `envp` right after `argv[argc - 1]`. None of them may be read.
        var trailing: [UInt8] = []
        for entry in [
            ChromiumFlags.occluded,
            ChromiumFlags.renderer,
            "CHROME_FLAGS=\(ChromiumFlags.occluded)",
            "--user-data-dir=/tmp/from-env",
            "--profile-directory=FromEnv",
        ] {
            trailing.append(contentsOf: entry.utf8)
            trailing.append(0)
        }
        trailing.append(contentsOf: [0xFF, 0xFE, 0x00])

        let buffer = makeProcArgs2Buffer(
            argc: Int32(argv.count),
            execPath: chrome,
            paddingNuls: 5,
            argv: argv.map { Array($0.utf8) },
            trailing: trailing
        )

        let parsed = ProcArgs.parse(buffer)
        XCTAssertEqual(parsed, argv)
        XCTAssertFalse(ChromiumFlags.hasBothFlags(argv: parsed ?? []))
        XCTAssertEqual(ChromiumFlags.preservedArgs(argv: parsed ?? []), ["--user-data-dir=/tmp/real"])
    }

    func testParseRejectsTruncatedBuffers() {
        // Empty and header-only buffers.
        XCTAssertNil(ProcArgs.parse([]))
        XCTAssertNil(ProcArgs.parse([1, 0, 0]))
        XCTAssertNil(ProcArgs.parse([1, 0, 0, 0]))

        // Unterminated exec_path.
        XCTAssertNil(ProcArgs.parse(makeProcArgs2Buffer(argc: 1, execPath: chrome, paddingNuls: 0, argv: [])))

        // Empty exec_path (XNU leaves bytes after argc zeroed when truncated).
        let zeroedAfterArgc: [UInt8] = [1, 0, 0, 0] + Array(repeating: 0, count: 64)
        XCTAssertNil(ProcArgs.parse(zeroedAfterArgc))
        let emptyExecThenArg = makeProcArgs2Buffer(argc: 1, execPath: "", paddingNuls: 2, argv: [chrome])
        XCTAssertNil(ProcArgs.parse(emptyExecThenArg))

        // exec_path + NUL padding only, no argv bytes.
        XCTAssertNil(ProcArgs.parse(makeProcArgs2Buffer(argc: 1, execPath: chrome, paddingNuls: 4, argv: [])))

        // Fewer than argc strings present.
        XCTAssertNil(ProcArgs.parse(makeProcArgs2Buffer(argc: 3, execPath: chrome, paddingNuls: 2, argv: [chrome, "--only-two"])))

        // Last argument missing its terminating NUL.
        XCTAssertNil(ProcArgs.parse(makeProcArgs2Buffer(
            argc: 2,
            execPath: chrome,
            paddingNuls: 2,
            argv: [chrome, "--unterminated"],
            terminateLastArg: false
        )))

        // Trailing empty argument missing its terminating NUL.
        XCTAssertNil(ProcArgs.parse(makeProcArgs2Buffer(
            argc: 2,
            execPath: chrome,
            paddingNuls: 2,
            argv: [chrome, ""],
            terminateLastArg: false
        )))
    }

    func testParseRejectsInvalidArgc() {
        let validArgs = [chrome, "--flag"]
        XCTAssertNil(ProcArgs.parse(makeProcArgs2Buffer(argc: 0, execPath: chrome, argv: validArgs)))
        XCTAssertNil(ProcArgs.parse(makeProcArgs2Buffer(argc: -1, execPath: chrome, argv: validArgs)))
        XCTAssertNil(ProcArgs.parse(makeProcArgs2Buffer(argc: Int32.min, execPath: chrome, argv: validArgs)))
        XCTAssertNil(ProcArgs.parse(makeProcArgs2Buffer(argc: Int32.max, execPath: chrome, argv: validArgs)))

        // argc larger than remaining byte count after exec_path and padding.
        XCTAssertNil(ProcArgs.parse(makeProcArgs2Buffer(argc: 50, execPath: chrome, paddingNuls: 2, argv: ["a", "b"])))
    }

    func testParseRejectsNonUTF8BytesInArgvAndAcceptsValidUnicode() {
        let badArg1 = makeProcArgs2Buffer(
            argc: 2,
            execPath: chrome,
            paddingNuls: 2,
            argv: [Array(chrome.utf8), [0x2D, 0x2D, 0xFF, 0xFE]]
        )
        XCTAssertNil(ProcArgs.parse(badArg1))

        let truncatedMultibyte = makeProcArgs2Buffer(
            argc: 1,
            execPath: chrome,
            paddingNuls: 2,
            argv: [[0xE2, 0x82]]
        )
        XCTAssertNil(ProcArgs.parse(truncatedMultibyte))

        let unicodeArgs = [chrome, "--profile-directory=Caf\u{00E9} \u{1F680}"]
        let unicodeBuffer = makeProcArgs2Buffer(execPath: chrome, paddingNuls: 2, argv: unicodeArgs)
        XCTAssertEqual(ProcArgs.parse(unicodeBuffer), unicodeArgs)
    }

    // MARK: Live sysctl(KERN_PROCARGS2) tests

    func testLiveSelfProcessSysctlReadsTestRunnerArgv() {
        let pid = getpid()
        let expected = ProcessInfo.processInfo.arguments
        XCTAssertFalse(expected.isEmpty)

        let actual = ProcArgs.read(pid: pid)
        XCTAssertEqual(actual, expected)

        // Force the buffer-growth retry path from a tiny initial buffer (16 B)
        // on our real process, exercising XNU's silent-truncation recovery.
        let grown = ProcArgs.read(pid: pid, initialBufferSize: 16)
        XCTAssertEqual(grown, expected)

        // Verify the maximum buffer cap itself is accepted by XNU (not EINVAL).
        let atMax = ProcArgs.read(pid: pid, initialBufferSize: ProcArgs.maxBufferSize)
        XCTAssertEqual(atMax, expected)

        // Invalid or unreadable pids fail closed with nil.
        XCTAssertNil(ProcArgs.read(pid: 0))
        XCTAssertNil(ProcArgs.read(pid: -1))
        XCTAssertNil(ProcArgs.read(pid: 999_999))
    }

    // MARK: BrowserThrottle integration & fallback tests

    @MainActor
    func testProcArgsPathPreservesSpacesInScanAndRelaunchWithoutCallingFallback() async {
        let processes = FakeBrowserProcesses(pids: [42])
        let fallbackCalled = Locked(0)
        let throttle = BrowserThrottle(
            readArgs: { _ in
                fallbackCalled.value += 1
                throw BrowserProcessError(detail: "fallback must not be called")
            },
            processes: processes,
            readProcArgs: { [chrome] pid in
                switch pid {
                case 42:
                    return [
                        chrome,
                        "--user-data-dir=/Users/foo bar/Profile 1",
                        "--profile-directory=Work Profile",
                    ]
                case 43:
                    return [
                        chrome,
                        ChromiumFlags.occluded,
                        ChromiumFlags.renderer,
                        "--user-data-dir=/Users/foo bar/Profile 2",
                    ]
                default:
                    return nil
                }
            }
        )

        let scanned = await throttle.scan(candidates: [
            BrowserCandidate(bundleId: "com.google.Chrome", name: "Chrome Throttled", pid: 42),
            BrowserCandidate(bundleId: "org.chromium.Chromium", name: "Chromium Unthrottled", pid: 43),
        ])
        XCTAssertEqual(scanned, [
            BrowserStatus(bundleId: "com.google.Chrome", name: "Chrome Throttled", pid: 42, unthrottled: false),
            BrowserStatus(bundleId: "org.chromium.Chromium", name: "Chromium Unthrottled", pid: 43, unthrottled: true),
        ])
        XCTAssertEqual(fallbackCalled.value, 0)

        let outcome = await throttle.relaunchUnthrottled(bundleId: "com.google.Chrome")
        XCTAssertEqual(outcome, .relaunched)
        XCTAssertEqual(
            processes.launches.first?.arguments,
            ChromiumFlags.required + [
                "--user-data-dir=/Users/foo bar/Profile 1",
                "--profile-directory=Work Profile",
            ]
        )
        XCTAssertEqual(fallbackCalled.value, 0)
    }

    @MainActor
    func testFallbackToLivePsOnSysctlFailure() async {
        // Returning nil from readProcArgs simulates a sysctl error (EPERM/EINVAL/ESRCH)
        // and exercises the real `/bin/ps -o args= -p <pid>` fallback on our own pid.
        let pid = getpid()
        let throttle = BrowserThrottle(readProcArgs: { _ in nil })

        let scanned = await throttle.scan(candidates: [
            BrowserCandidate(bundleId: "com.google.Chrome", name: "Self", pid: pid),
        ])
        XCTAssertEqual(scanned, [
            BrowserStatus(bundleId: "com.google.Chrome", name: "Self", pid: pid, unthrottled: false),
        ])
    }

    @MainActor
    func testRelaunchFallsBackToPsReaderOnSysctlFailure() async {
        let processes = FakeBrowserProcesses(pids: [42])
        let fallbackCalls = Locked(0)
        let throttle = BrowserThrottle(
            readArgs: { [chrome] pid in
                fallbackCalls.value += 1
                XCTAssertEqual(pid, 42)
                return "\(chrome) --user-data-dir=/tmp/fallback --profile-directory=\"Profile 3\""
            },
            processes: processes,
            readProcArgs: { _ in nil }
        )

        let outcome = await throttle.relaunchUnthrottled(bundleId: "com.google.Chrome")
        XCTAssertEqual(outcome, .relaunched)
        XCTAssertEqual(fallbackCalls.value, 1)
        XCTAssertEqual(
            processes.launches.first?.arguments,
            ChromiumFlags.required + ["--user-data-dir=/tmp/fallback", "--profile-directory=Profile 3"]
        )
    }

    @MainActor
    func testFallbackCallsRunConcurrentlyAndPreserveBrowserOrder() async {
        // Gate proves both fallback readers (pids 20 and 30) are in flight at the
        // same time: neither returns until both have entered the fallback reader.
        let gate = ConcurrencyGate(requiredParticipants: 2)
        let throttle = BrowserThrottle(
            readArgs: { [chrome] pid in
                switch pid {
                case 20:
                    await gate.arriveAndWait()
                    return "\(chrome) \(ChromiumFlags.occluded) \(ChromiumFlags.renderer)"
                case 30:
                    await gate.arriveAndWait()
                    return chrome
                case 40:
                    throw BrowserProcessError(detail: "ps failed for pid 40")
                default:
                    throw BrowserProcessError(detail: "unexpected fallback pid \(pid)")
                }
            },
            readProcArgs: { [chrome] pid in
                switch pid {
                case 10:
                    return [chrome]
                case 50:
                    return [chrome, ChromiumFlags.occluded, ChromiumFlags.renderer]
                default:
                    return nil
                }
            }
        )

        let candidates = [
            BrowserCandidate(bundleId: "com.google.Chrome", name: "First-Sysctl", pid: 10),
            BrowserCandidate(bundleId: "company.thebrowser.Browser", name: "Second-Fallback", pid: 20),
            BrowserCandidate(bundleId: "org.chromium.Chromium", name: "Third-Fallback", pid: 30),
            BrowserCandidate(bundleId: "ai.perplexity.comet", name: "Fourth-Error", pid: 40),
            BrowserCandidate(bundleId: "com.example.chrome", name: "Fifth-Sysctl", pid: 50),
        ]

        let scanned = await throttle.scan(candidates: candidates)

        XCTAssertTrue(gate.observedOverlap, "fallback readers did not run concurrently")
        XCTAssertEqual(scanned, [
            BrowserStatus(bundleId: "com.google.Chrome", name: "First-Sysctl", pid: 10, unthrottled: false),
            BrowserStatus(bundleId: "company.thebrowser.Browser", name: "Second-Fallback", pid: 20, unthrottled: true),
            BrowserStatus(bundleId: "org.chromium.Chromium", name: "Third-Fallback", pid: 30, unthrottled: false),
            BrowserStatus(bundleId: "com.example.chrome", name: "Fifth-Sysctl", pid: 50, unthrottled: true),
        ])
        XCTAssertEqual(throttle.statuses, scanned)
        XCTAssertEqual(throttle.throttledBrowsers, [
            ThrottledBrowser(bundleId: "com.google.Chrome", name: "First-Sysctl"),
            ThrottledBrowser(bundleId: "org.chromium.Chromium", name: "Third-Fallback"),
        ])
    }

    // MARK: Microbenchmark (100x KERN_PROCARGS2 vs 100x /bin/ps)

    func testMicrobenchmarkProcArgsVsPs() async throws {
        let pid = getpid()
        let iterations = 100
        let expected = ProcessInfo.processInfo.arguments
        let clock = ContinuousClock()

        var procResults: [[String]?] = []
        procResults.reserveCapacity(iterations)
        let procStart = clock.now
        for _ in 0..<iterations {
            procResults.append(ProcArgs.read(pid: pid))
        }
        let procElapsed = clock.now - procStart

        var psResults: [String] = []
        psResults.reserveCapacity(iterations)
        let psStart = clock.now
        for _ in 0..<iterations {
            psResults.append(try await BrowserThrottle.psArgs(pid))
        }
        let psElapsed = clock.now - psStart

        for argv in procResults {
            XCTAssertEqual(argv, expected)
        }
        for output in psResults {
            XCTAssertFalse(output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }

        let procSeconds = Double(procElapsed.components.seconds) + Double(procElapsed.components.attoseconds) * 1e-18
        let psSeconds = Double(psElapsed.components.seconds) + Double(psElapsed.components.attoseconds) * 1e-18
        let procUsPerCall = (procSeconds * 1_000_000) / Double(iterations)
        let psMsPerCall = (psSeconds * 1_000) / Double(iterations)
        let speedup = procSeconds > 0 ? psSeconds / procSeconds : .infinity

        print(String(
            format: "[Benchmark] 100x KERN_PROCARGS2: %.3f ms (%.2f us/call) vs 100x /bin/ps: %.1f ms (%.2f ms/call) -> %.0fx speedup",
            procSeconds * 1000,
            procUsPerCall,
            psSeconds * 1000,
            psMsPerCall,
            speedup
        ))

        XCTAssertLessThan(procElapsed, psElapsed, "KERN_PROCARGS2 should be faster than spawning /bin/ps")
    }
}

/// Synchronizes N concurrent async tasks so a test can prove they overlap
/// without relying on sleeps, releasing waiters after a timeout if concurrency
/// regresses so the test fails instead of hanging.
private final class ConcurrencyGate: @unchecked Sendable {
    private let lock = NSLock()
    private let required: Int
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Void, Never>)] = []
    private var overlapped = false

    init(requiredParticipants: Int) {
        self.required = requiredParticipants
    }

    var observedOverlap: Bool {
        lock.lock()
        defer { lock.unlock() }
        return overlapped
    }

    func arriveAndWait(timeout: Duration = .seconds(5)) async {
        let waiterId = UUID()
        await withCheckedContinuation { continuation in
            lock.lock()
            // Only record overlap when `required - 1` other participants are
            // still actively waiting; a timed-out serial participant has
            // already been removed from `waiters`.
            if waiters.count + 1 >= required {
                overlapped = true
                let toResume = waiters
                waiters.removeAll()
                lock.unlock()
                for waiter in toResume {
                    waiter.continuation.resume()
                }
                continuation.resume()
            } else {
                waiters.append((waiterId, continuation))
                lock.unlock()
                Task { [weak self] in
                    try? await Task.sleep(for: timeout)
                    self?.timeoutWaiter(id: waiterId)
                }
            }
        }
    }

    private func timeoutWaiter(id: UUID) {
        lock.lock()
        guard let index = waiters.firstIndex(where: { $0.id == id }) else {
            lock.unlock()
            return
        }
        let waiter = waiters.remove(at: index)
        lock.unlock()
        waiter.continuation.resume()
    }
}
