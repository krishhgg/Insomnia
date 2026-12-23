import Foundation
import XCTest
@testable import Insomnia

/// Native `IOPMrootDomain` `SleepDisabled` poll decoding, fallback to
/// `/usr/bin/pmset -g`, call-site routing, and latency microbenchmark.
final class SleepGuardPollPerformanceTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("insomnia-sleep-poll-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: CFBoolean decoding

    func testDecodeRootDomainSleepDisabledAcceptsOnlyCFBoolean() {
        XCTAssertEqual(PmsetSleepGuard.decodeRootDomainSleepDisabled(kCFBooleanTrue), true)
        XCTAssertEqual(PmsetSleepGuard.decodeRootDomainSleepDisabled(kCFBooleanFalse), false)
        XCTAssertEqual(
            PmsetSleepGuard.decodeRootDomainSleepDisabled(NSNumber(value: true)),
            true,
            "a BOOL NSNumber is toll-free bridged to CFBoolean"
        )
        XCTAssertEqual(
            PmsetSleepGuard.decodeRootDomainSleepDisabled(NSNumber(value: false)),
            false,
            "a BOOL NSNumber is toll-free bridged to CFBoolean"
        )
        XCTAssertNil(PmsetSleepGuard.decodeRootDomainSleepDisabled(nil))

        let nonBooleans: [(String, CFTypeRef)] = [
            ("int 0", NSNumber(value: 0)),
            ("int 1", NSNumber(value: 1)),
            ("int 2", NSNumber(value: 2)),
            ("float 1.0", NSNumber(value: 1.0)),
            ("string 1", "1" as CFString),
            ("string 0", "0" as CFString),
            ("string YES", "YES" as CFString),
            ("string true", "true" as CFString),
            ("array", [kCFBooleanTrue] as CFArray),
            ("dictionary", ["SleepDisabled": kCFBooleanTrue] as CFDictionary),
            ("data", Data([1]) as CFData),
        ]
        for (label, value) in nonBooleans {
            XCTAssertNil(
                PmsetSleepGuard.decodeRootDomainSleepDisabled(value),
                "\(label) must not decode as a CFBoolean"
            )
        }
    }

    // MARK: Native hit vs pmset fallback

    func testPollUsesNativeBooleanWithoutLaunchingPmset() async throws {
        let cases: [(String, @Sendable () -> CFTypeRef?, Bool)] = [
            ("kCFBooleanTrue", { kCFBooleanTrue }, true),
            ("kCFBooleanFalse", { kCFBooleanFalse }, false),
        ]
        for (label, makeRaw, expected) in cases {
            let launches = Counter()
            let runner = CancellableCommand(beforeLaunch: { launches.increment() })
            let sleepGuard = PmsetSleepGuard(
                runner: runner,
                rootDomainSleepDisabled: { PmsetSleepGuard.decodeRootDomainSleepDisabled(makeRaw()) }
            )
            let actual = try await sleepGuard.isSleepDisabledForPoll()
            XCTAssertEqual(actual, expected, label)
            XCTAssertEqual(launches.value, 0, "\(label): native CFBoolean hit must not spawn pmset")
        }
    }

    func testPollFallsBackToPmsetOnMissingOrNonBooleanProperty() async throws {
        let fallbackInputs: [(String, @Sendable () -> CFTypeRef?)] = [
            ("missing property", { nil }),
            ("CFNumber 1", { NSNumber(value: 1) }),
            ("CFNumber 0", { NSNumber(value: 0) }),
            ("CFString 1", { "1" as CFString }),
        ]
        for (label, makeRaw) in fallbackInputs {
            let launches = Counter()
            let runner = CancellableCommand(beforeLaunch: { launches.increment() })
            let sleepGuard = PmsetSleepGuard(
                runner: runner,
                rootDomainSleepDisabled: { PmsetSleepGuard.decodeRootDomainSleepDisabled(makeRaw()) }
            )
            _ = try await sleepGuard.isSleepDisabledForPoll()
            XCTAssertEqual(launches.value, 1, "\(label): must fall back to /usr/bin/pmset -g")
        }
    }

    func testIsSleepDisabledAlwaysUsesPmsetSubprocess() async throws {
        let launches = Counter()
        let nativeReads = Counter()
        let runner = CancellableCommand(beforeLaunch: { launches.increment() })
        let sleepGuard = PmsetSleepGuard(
            runner: runner,
            rootDomainSleepDisabled: {
                nativeReads.increment()
                return true
            }
        )
        _ = try await sleepGuard.isSleepDisabled()
        XCTAssertEqual(nativeReads.value, 0, "isSleepDisabled() must never consult the native poll reader")
        XCTAssertEqual(launches.value, 1, "isSleepDisabled() must spawn /usr/bin/pmset -g")
    }

    func testCustomPmsetPathAlwaysUsesSubprocessPath() async throws {
        let callsFile = dir.appendingPathComponent("calls")
        let fakePmset = dir.appendingPathComponent("pmset")
        FileManager.default.createFile(atPath: callsFile.path, contents: nil)
        try TestScripts.write("""
        #!/bin/sh
        printf '%s\\n' "$*" >> '\(callsFile.path)'
        printf 'System-wide power settings:\\n SleepDisabled\\t\\t1\\n'
        """, to: fakePmset)

        let nativeReads = Counter()
        let sleepGuard = PmsetSleepGuard(
            pmset: fakePmset.path,
            timeout: 5,
            stopGrace: 1,
            rootDomainSleepDisabled: {
                nativeReads.increment()
                return false
            }
        )
        let actual = try await sleepGuard.isSleepDisabledForPoll()
        XCTAssertTrue(actual, "custom pmsetPath must read from the injected pmset script")
        XCTAssertEqual(nativeReads.value, 0, "custom pmsetPath must bypass the native root-domain reader")
        let recorded = try String(contentsOf: callsFile, encoding: .utf8)
            .split(separator: "\n")
            .map(String.init)
        XCTAssertEqual(recorded, ["-g"])
    }

    // MARK: SessionManager call-site routing

    @MainActor
    func testSessionManagerRoutesOnlyCheckSleepHeldThroughPollMethod() async throws {
        let h = Harness()
        defer { h.home.destroy() }
        let spy = PollRoutingSleepGuard(h.guardFake)
        let manager = h.makeManager(sleepGuard: spy)

        // 1. reconcile() post-restore check with no session must use isSleepDisabled().
        var state = RuntimeState()
        state.sleepDisabledByUs = true
        try h.store.saveState(state)
        h.guardFake.sleepDisabled = true
        await manager.reconcile()
        XCTAssertEqual(spy.readCalls, ["isSleepDisabled"], "reconcile post-restore must use pmset via isSleepDisabled()")

        // 2. reconcile() foreign-sleep detection and recheckForeignSleep() must use isSleepDisabled().
        spy.clearReadCalls()
        h.guardFake.sleepDisabled = true
        await manager.reconcile()
        XCTAssertNotNil(manager.foreignSleepWarning)
        XCTAssertEqual(spy.readCalls, ["isSleepDisabled"], "reconcile foreign-sleep check must use isSleepDisabled()")

        spy.clearReadCalls()
        h.guardFake.sleepDisabled = false
        await manager.recheckForeignSleep()
        XCTAssertNil(manager.foreignSleepWarning)
        XCTAssertEqual(spy.readCalls, ["isSleepDisabled"], "recheckForeignSleep() must use isSleepDisabled()")

        // 3. checkSleepHeld() during an active session must use isSleepDisabledForPoll() for both reads.
        await manager.start(duration: 3600)
        XCTAssertTrue(manager.isActive)

        spy.clearReadCalls()
        await manager.checkSleepHeld()
        XCTAssertEqual(spy.readCalls, ["isSleepDisabledForPoll"], "held checkSleepHeld() must use isSleepDisabledForPoll()")

        spy.clearReadCalls()
        h.guardFake.sleepDisabled = false
        await manager.checkSleepHeld()
        XCTAssertEqual(
            spy.readCalls,
            ["isSleepDisabledForPoll", "isSleepDisabledForPoll"],
            "dropped checkSleepHeld() unlocked and locked re-checks must both use isSleepDisabledForPoll()"
        )
        XCTAssertTrue(h.guardFake.sleepDisabled, "checkSleepHeld() must re-enable SleepDisabled when dropped")

        _ = await manager.end(reason: .user)
    }

    // MARK: Microbenchmark

    func testNativeRootDomainPollMicrobenchmarkVsPmset() async throws {
        let iterations = 100
        let pollLaunches = Counter()
        let pmsetLaunches = Counter()
        let pollGuard = PmsetSleepGuard(runner: CancellableCommand(beforeLaunch: { pollLaunches.increment() }))
        let pmsetGuard = PmsetSleepGuard(runner: CancellableCommand(beforeLaunch: { pmsetLaunches.increment() }))

        // Warmup both paths once before timing.
        let pmsetWarmup = try await pmsetGuard.isSleepDisabled()
        let nativeWarmup = PmsetSleepGuard.readRootDomainSleepDisabled()
        let pollWarmup = try await pollGuard.isSleepDisabledForPoll()
        let warmupPollLaunches = pollLaunches.value
        let warmupPmsetLaunches = pmsetLaunches.value

        let clock = ContinuousClock()

        let nativeStart = clock.now
        var nativeResults: [Bool?] = []
        nativeResults.reserveCapacity(iterations)
        for _ in 0..<iterations {
            nativeResults.append(PmsetSleepGuard.readRootDomainSleepDisabled())
        }
        let nativeDuration = nativeStart.duration(to: clock.now)

        let pollStart = clock.now
        var pollResults: [Bool] = []
        pollResults.reserveCapacity(iterations)
        for _ in 0..<iterations {
            pollResults.append(try await pollGuard.isSleepDisabledForPoll())
        }
        let pollDuration = pollStart.duration(to: clock.now)

        let pmsetStart = clock.now
        var pmsetResults: [Bool] = []
        pmsetResults.reserveCapacity(iterations)
        for _ in 0..<iterations {
            pmsetResults.append(try await pmsetGuard.isSleepDisabled())
        }
        let pmsetDuration = pmsetStart.duration(to: clock.now)

        let nativeMs = Self.milliseconds(nativeDuration)
        let pollMs = Self.milliseconds(pollDuration)
        let pmsetMs = Self.milliseconds(pmsetDuration)
        let nativePerCall = nativeMs / Double(iterations)
        let pollPerCall = pollMs / Double(iterations)
        let pmsetPerCall = pmsetMs / Double(iterations)
        let nativeSpeedup = nativeMs > 0 ? pmsetMs / nativeMs : 0
        let pollSpeedup = pollMs > 0 ? pmsetMs / pollMs : 0

        print(String(
            format: "[SleepGuardBenchmark] %d iterations | IOPMrootDomain raw: %.3f ms total (%.4f ms/call, %.1fx faster) | isSleepDisabledForPoll(): %.3f ms total (%.4f ms/call, %.1fx faster) | pmset -g: %.3f ms total (%.4f ms/call) | nativeAvailable=%@ | warmup(native=%@, poll=%@, pmset=%@)",
            iterations,
            nativeMs,
            nativePerCall,
            nativeSpeedup,
            pollMs,
            pollPerCall,
            pollSpeedup,
            pmsetMs,
            pmsetPerCall,
            nativeWarmup == nil ? "false" : "true",
            nativeWarmup.map(String.init(describing:)) ?? "nil",
            String(describing: pollWarmup),
            String(describing: pmsetWarmup)
        ))

        XCTAssertEqual(pmsetResults.count, iterations)
        XCTAssertEqual(pollResults.count, iterations)
        XCTAssertEqual(pmsetLaunches.value - warmupPmsetLaunches, iterations, "isSleepDisabled() must spawn pmset on every iteration")
        if nativeWarmup != nil, nativeResults.allSatisfy({ $0 != nil }) {
            XCTAssertEqual(pollLaunches.value - warmupPollLaunches, 0, "isSleepDisabledForPoll() must not spawn pmset when IOPMrootDomain exposes SleepDisabled")
        }
    }

    private static func milliseconds(_ duration: Duration) -> Double {
        let comps = duration.components
        return Double(comps.seconds) * 1_000.0 + Double(comps.attoseconds) / 1e15
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = 0

    var value: Int { lock.withLock { _value } }

    func increment() {
        lock.withLock { _value += 1 }
    }
}

private final class PollRoutingSleepGuard: SleepGuarding, @unchecked Sendable {
    private let lock = NSLock()
    private var _readCalls: [String] = []
    let inner: FakeSleepGuard

    init(_ inner: FakeSleepGuard) {
        self.inner = inner
    }

    var readCalls: [String] { lock.withLock { _readCalls } }

    func clearReadCalls() {
        lock.withLock { _readCalls.removeAll() }
    }

    func setSleepDisabled(_ disabled: Bool) async throws {
        try await inner.setSleepDisabled(disabled)
    }

    func isSleepDisabled() async throws -> Bool {
        lock.withLock { _readCalls.append("isSleepDisabled") }
        return try await inner.isSleepDisabled()
    }

    func isSleepDisabledForPoll() async throws -> Bool {
        lock.withLock { _readCalls.append("isSleepDisabledForPoll") }
        return try await inner.isSleepDisabled()
    }

    func setLowPowerMode(_ on: Bool) async throws {
        try await inner.setLowPowerMode(on)
    }

    func isLowPowerModeOn() async throws -> Bool {
        try await inner.isLowPowerModeOn()
    }
}
