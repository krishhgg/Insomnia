import Foundation
import XCTest
@testable import Insomnia

/// Synchronous fake CoreWLAN backend for exercising `CoreWLANHotspotJoiner`
/// end-to-end (dedicated `HotspotQueue`, cancellation flag propagation,
/// directed SSID-filtered scans, and `HotspotSpellingCache`) without touching
/// real Wi-Fi hardware.
private final class FakeHotspotBackend: @unchecked Sendable {
    struct ScanEvent: Equatable {
        let ssidData: Data
        let ssid: String
        let onHotspotQueue: Bool
        let onMainThread: Bool
    }

    struct AssociateEvent: Equatable {
        let ssid: String
        let password: String
        let onHotspotQueue: Bool
        let onMainThread: Bool
    }

    private let lock = NSLock()
    private let queue: HotspotQueue
    private var _openCalls: [String] = []
    private var _scans: [ScanEvent] = []
    private var _associations: [AssociateEvent] = []
    private var _matchingSSIDData: Set<Data>
    private var _missingInterface = false
    private var _onScan: (@Sendable (_ ssid: String) throws -> Void)?
    private var _onAssociate: (@Sendable (_ ssid: String, _ password: String) throws -> Void)?

    init(queue: HotspotQueue, matchingSSIDs: Set<String> = []) {
        self.queue = queue
        self._matchingSSIDData = Set(matchingSSIDs.map { Data($0.utf8) })
    }

    var openCalls: [String] { lock.withLock { _openCalls } }
    var scans: [ScanEvent] { lock.withLock { _scans } }
    var scannedSSIDs: [String] { lock.withLock { _scans.map(\.ssid) } }
    var associations: [AssociateEvent] { lock.withLock { _associations } }

    var matchingSSIDs: Set<String> {
        get { lock.withLock { Set(_matchingSSIDData.map { String(decoding: $0, as: UTF8.self) }) } }
        set { lock.withLock { _matchingSSIDData = Set(newValue.map { Data($0.utf8) }) } }
    }

    var missingInterface: Bool {
        get { lock.withLock { _missingInterface } }
        set { lock.withLock { _missingInterface = newValue } }
    }

    func setOnScan(_ handler: (@Sendable (_ ssid: String) throws -> Void)?) {
        lock.withLock { _onScan = handler }
    }

    func setOnAssociate(_ handler: (@Sendable (_ ssid: String, _ password: String) throws -> Void)?) {
        lock.withLock { _onAssociate = handler }
    }

    func resetLog() {
        lock.withLock {
            _openCalls.removeAll()
            _scans.removeAll()
            _associations.removeAll()
        }
    }

    func openInterface(_ interfaceName: String) throws -> HotspotInterfaceSession {
        let missing: Bool = lock.withLock {
            _openCalls.append(interfaceName)
            return _missingInterface
        }
        if missing {
            throw HotspotJoinError.missingInterface(interfaceName)
        }
        return HotspotInterfaceSession { [weak self] ssidData in
            guard let self else { return nil }
            let ssid = String(decoding: ssidData, as: UTF8.self)
            let onQueue = self.queue.isCurrentQueue
            let onMain = Thread.isMainThread
            let (matches, hook): (Bool, (@Sendable (_ ssid: String) throws -> Void)?) = self.lock.withLock {
                self._scans.append(ScanEvent(
                    ssidData: ssidData,
                    ssid: ssid,
                    onHotspotQueue: onQueue,
                    onMainThread: onMain
                ))
                return (self._matchingSSIDData.contains(ssidData), self._onScan)
            }
            try hook?(ssid)
            guard matches else { return nil }
            return { password in
                let assocOnQueue = self.queue.isCurrentQueue
                let assocOnMain = Thread.isMainThread
                let assocHook: (@Sendable (_ ssid: String, _ password: String) throws -> Void)? = self.lock.withLock {
                    self._associations.append(AssociateEvent(
                        ssid: ssid,
                        password: password,
                        onHotspotQueue: assocOnQueue,
                        onMainThread: assocOnMain
                    ))
                    return self._onAssociate
                }
                try assocHook?(ssid, password)
            }
        }
    }
}

private func waitUntilCondition(
    _ what: String,
    timeout: TimeInterval = 5,
    _ condition: @escaping @MainActor () -> Bool
) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if await condition() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    XCTFail("timed out waiting for \(what)")
}

final class HotspotJoinerPerformanceTests: XCTestCase {
    var home: TempHome!

    override func setUp() async throws { home = TempHome() }
    override func tearDown() async throws { home.destroy() }

    // MARK: - Dedicated serial queue off Swift's cooperative thread pool

    func testScanAndAssociateRunOnDedicatedHotspotQueueOffMainThread() async throws {
        let queue = HotspotQueue(label: "test.hotspot.queue")
        let backend = FakeHotspotBackend(queue: queue, matchingSSIDs: ["Name\u{2019}s iPhone"])
        let joiner = CoreWLANHotspotJoiner(queue: queue, openInterface: backend.openInterface)

        let joined = try await joiner.join(ssid: "Name's iPhone", password: "pw", interfaceName: "en0")

        XCTAssertTrue(joined)
        XCTAssertEqual(backend.openCalls, ["en0"])
        XCTAssertEqual(backend.scannedSSIDs, ["Name's iPhone", "Name\u{2019}s iPhone"])
        XCTAssertEqual(backend.scans.map(\.ssidData), [Data("Name's iPhone".utf8), Data("Name\u{2019}s iPhone".utf8)])
        XCTAssertTrue(backend.scans.allSatisfy(\.onHotspotQueue))
        XCTAssertTrue(backend.scans.allSatisfy { !$0.onMainThread })
        XCTAssertEqual(backend.associations.count, 1)
        XCTAssertEqual(backend.associations[0].ssid, "Name\u{2019}s iPhone")
        XCTAssertEqual(backend.associations[0].password, "pw")
        XCTAssertTrue(backend.associations[0].onHotspotQueue)
        XCTAssertFalse(backend.associations[0].onMainThread)
    }

    /// Blocking CoreWLAN calls on dedicated `HotspotQueue`s must never starve
    /// Swift's cooperative thread pool, even when more simultaneous blocking
    /// scans are pinned than the machine has CPU cores.
    func testBlockingCoreWLANWorkDoesNotStarveCooperativeThreadPool() async throws {
        let blockerCount = max(ProcessInfo.processInfo.activeProcessorCount * 2, 16)
        let entered = DispatchGroup()
        let release = DispatchSemaphore(value: 0)

        var joinTasks: [Task<Bool, any Error>] = []
        joinTasks.reserveCapacity(blockerCount)
        for i in 0..<blockerCount {
            let queue = HotspotQueue(label: "test.hotspot.blocker.\(i)")
            let backend = FakeHotspotBackend(queue: queue, matchingSSIDs: [])
            entered.enter()
            backend.setOnScan { _ in
                entered.leave()
                release.wait()
            }
            let joiner = CoreWLANHotspotJoiner(queue: queue, openInterface: backend.openInterface)
            joinTasks.append(Task {
                try await joiner.join(ssid: "Phone \(i)", password: "pw", interfaceName: "en0")
            })
        }

        // Wait until every blocking join is synchronously pinned inside `scan`.
        let allEntered = await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                let result = entered.wait(timeout: .now() + 5)
                continuation.resume(returning: result == .success)
            }
        }
        let releaseLock = NSLock()
        let released = Locked(false)
        @Sendable func releaseAll() {
            let shouldSignal = releaseLock.withLock { () -> Bool in
                guard !released.value else { return false }
                released.value = true
                return true
            }
            guard shouldSignal else { return }
            for _ in 0..<blockerCount { release.signal() }
        }
        defer { releaseAll() }
        XCTAssertTrue(allEntered, "all \(blockerCount) blocking scans should enter concurrently")

        // Independent safety deadline so a cooperative-pool starvation regression
        // fails the timing assertion cleanly instead of deadlocking the test runner.
        DispatchQueue.global().asyncAfter(deadline: .now() + 2.5) {
            releaseAll()
        }

        // While all `blockerCount` scans stay synchronously blocked (2x CPU
        // cores), cooperative-pool tasks must execute immediately with no stall.
        let clock = ContinuousClock()
        let cooperativeCount = blockerCount * 2
        let elapsed = await clock.measure {
            let completed = await withTaskGroup(of: Int.self, returning: Int.self) { group in
                for i in 0..<cooperativeCount {
                    group.addTask {
                        await Task.yield()
                        return i
                    }
                }
                var sum = 0
                for await value in group { sum += value }
                return sum
            }
            XCTAssertEqual(completed, (cooperativeCount * (cooperativeCount - 1)) / 2)
        }

        XCTAssertLessThan(
            elapsed,
            .seconds(2),
            "cooperative pool was starved while \(blockerCount) scans blocked (elapsed: \(elapsed))"
        )

        releaseAll()
        for task in joinTasks {
            let joined = try await task.value
            XCTAssertFalse(joined)
        }
    }

    // MARK: - Mid-scan and pre-associate cancellation

    func testCancellationBetweenCandidatesSkipsCandidateTwoAndAssociate() async throws {
        let queue = HotspotQueue(label: "test.hotspot.cancel-between")
        let backend = FakeHotspotBackend(queue: queue, matchingSSIDs: ["Name\u{2019}s iPhone"])
        let candidate1Entered = DispatchSemaphore(value: 0)
        let releaseCandidate1 = DispatchSemaphore(value: 0)
        backend.setOnScan { ssid in
            if ssid == "Name's iPhone" {
                candidate1Entered.signal()
                releaseCandidate1.wait()
            }
        }
        let joiner = CoreWLANHotspotJoiner(queue: queue, openInterface: backend.openInterface)

        let joinTask = Task {
            try await joiner.join(ssid: "Name's iPhone", password: "pw", interfaceName: "en0")
        }

        let entered = await withCheckedContinuation { cont in
            DispatchQueue.global().async {
                cont.resume(returning: candidate1Entered.wait(timeout: .now() + 5) == .success)
            }
        }
        defer { releaseCandidate1.signal() }
        XCTAssertTrue(entered)

        joinTask.cancel()
        let clock = ContinuousClock()
        let cancelStart = clock.now
        releaseCandidate1.signal()

        do {
            _ = try await joinTask.value
            XCTFail("expected CancellationError when cancelled between candidate 1 and candidate 2")
        } catch is CancellationError {
            let latency = cancelStart.duration(to: clock.now)
            XCTAssertLessThan(latency, .milliseconds(500), "unexpected cancellation latency: \(latency)")
        }

        XCTAssertEqual(backend.scannedSSIDs, ["Name's iPhone"], "candidate 2 must not be scanned after cancellation")
        XCTAssertTrue(backend.associations.isEmpty, "associate() must not be called after cancellation")
    }

    func testCancellationRightAfterScanAbortsBeforeAssociate() async throws {
        let queue = HotspotQueue(label: "test.hotspot.cancel-before-associate")
        let cache = HotspotSpellingCache()
        let backend = FakeHotspotBackend(queue: queue, matchingSSIDs: ["Name\u{2019}s iPhone"])
        let matchScanEntered = DispatchSemaphore(value: 0)
        let releaseMatchScan = DispatchSemaphore(value: 0)
        backend.setOnScan { ssid in
            if ssid == "Name\u{2019}s iPhone" {
                matchScanEntered.signal()
                releaseMatchScan.wait()
            }
        }
        let joiner = CoreWLANHotspotJoiner(
            queue: queue,
            spellingCache: cache,
            openInterface: backend.openInterface
        )

        let joinTask = Task {
            try await joiner.join(ssid: "Name's iPhone", password: "pw", interfaceName: "en0")
        }

        let entered = await withCheckedContinuation { cont in
            DispatchQueue.global().async {
                cont.resume(returning: matchScanEntered.wait(timeout: .now() + 5) == .success)
            }
        }
        defer { releaseMatchScan.signal() }
        XCTAssertTrue(entered)

        // Cancel while the matching scan is about to return its network,
        // immediately before associate() would run.
        joinTask.cancel()
        let clock = ContinuousClock()
        let cancelStart = clock.now
        releaseMatchScan.signal()

        do {
            _ = try await joinTask.value
            XCTFail("expected CancellationError before associate()")
        } catch is CancellationError {
            let latency = cancelStart.duration(to: clock.now)
            XCTAssertLessThan(latency, .milliseconds(500), "unexpected cancellation latency: \(latency)")
        }

        XCTAssertEqual(backend.scannedSSIDs, ["Name's iPhone", "Name\u{2019}s iPhone"])
        XCTAssertTrue(backend.associations.isEmpty, "associate() must never run after cancellation")
        // A cancelled join should not mutate the spelling cache.
        XCTAssertEqual(cache.candidates(for: "Name's iPhone"), ["Name's iPhone", "Name\u{2019}s iPhone"])
    }

    func testPreCancelledTaskSkipsQueueAndOpenInterface() async throws {
        let queue = HotspotQueue(label: "test.hotspot.precancel")
        let backend = FakeHotspotBackend(queue: queue, matchingSSIDs: ["Name's iPhone"])
        let joiner = CoreWLANHotspotJoiner(queue: queue, openInterface: backend.openInterface)

        let task = Task {
            try await withTaskCancellationHandler {
                while !Task.isCancelled { await Task.yield() }
                return try await joiner.join(ssid: "Name's iPhone", password: "pw", interfaceName: "en0")
            } onCancel: {}
        }
        let clock = ContinuousClock()
        let start = clock.now
        task.cancel()

        do {
            _ = try await task.value
            XCTFail("pre-cancelled join should throw CancellationError")
        } catch is CancellationError {
            let latency = start.duration(to: clock.now)
            XCTAssertLessThan(latency, .milliseconds(100), "pre-cancelled latency too high: \(latency)")
        }

        XCTAssertTrue(backend.openCalls.isEmpty)
        XCTAssertTrue(backend.scans.isEmpty)
        XCTAssertTrue(backend.associations.isEmpty)
    }

    func testCancellationWhileQueuedSkipsInterfaceOpenAndScan() async throws {
        let queue = HotspotQueue(label: "test.hotspot.cancel-queued")
        let blockerBackend = FakeHotspotBackend(queue: queue, matchingSSIDs: [])
        let firstEntered = DispatchSemaphore(value: 0)
        let releaseFirst = DispatchSemaphore(value: 0)
        blockerBackend.setOnScan { _ in
            firstEntered.signal()
            releaseFirst.wait()
        }
        let firstJoiner = CoreWLANHotspotJoiner(queue: queue, openInterface: blockerBackend.openInterface)

        let secondBackend = FakeHotspotBackend(queue: queue, matchingSSIDs: ["Second"])
        let secondJoiner = CoreWLANHotspotJoiner(queue: queue, openInterface: secondBackend.openInterface)

        let firstTask = Task { try await firstJoiner.join(ssid: "First", password: "pw", interfaceName: "en0") }
        let entered = await withCheckedContinuation { cont in
            DispatchQueue.global().async {
                cont.resume(returning: firstEntered.wait(timeout: .now() + 5) == .success)
            }
        }
        defer { releaseFirst.signal() }
        XCTAssertTrue(entered)

        let secondTask = Task { try await secondJoiner.join(ssid: "Second", password: "pw", interfaceName: "en0") }
        // Give the second join a moment to enqueue on the busy serial queue.
        try await Task.sleep(for: .milliseconds(30))
        secondTask.cancel()
        releaseFirst.signal()

        _ = try await firstTask.value
        do {
            _ = try await secondTask.value
            XCTFail("queued cancelled join should throw CancellationError")
        } catch is CancellationError {}

        XCTAssertTrue(secondBackend.openCalls.isEmpty)
        XCTAssertTrue(secondBackend.scans.isEmpty)
        XCTAssertTrue(secondBackend.associations.isEmpty)
    }

    // MARK: - NetworkFailover recovery cancels in-flight join before associate()

    @MainActor
    func testWiFiRecoveryCancelsInFlightJoinBeforeAssociate() async throws {
        let queue = HotspotQueue(label: "test.hotspot.recovery-cancel")
        let backend = FakeHotspotBackend(queue: queue, matchingSSIDs: ["Name's iPhone"])
        let scanEntered = DispatchSemaphore(value: 0)
        let releaseScan = DispatchSemaphore(value: 0)
        backend.setOnScan { _ in
            scanEntered.signal()
            releaseScan.wait()
        }
        let joiner = CoreWLANHotspotJoiner(queue: queue, openInterface: backend.openInterface)

        let keychain = FakeKeychainStore()
        try keychain.set(service: KeychainStore.service, account: "Name's iPhone", value: "secret")
        var config = Config()
        config.hotspotSSID = "Name's iPhone"
        let clock = FakeClock(Date(timeIntervalSince1970: 1_800_000_000))
        let driver = NetworkFailover(
            paths: home.paths,
            keychain: keychain,
            hotspotJoiner: joiner,
            notifier: RecordingNotifier(),
            wifiInterface: "en0",
            clock: { clock.now }
        ) { config }

        await driver.simulate(satisfied: false)
        clock.advance(FailoverMachine.initialDelay)
        let tick = driver.fireTimer()

        let entered = await withCheckedContinuation { cont in
            DispatchQueue.global().async {
                cont.resume(returning: scanEntered.wait(timeout: .now() + 5) == .success)
            }
        }
        defer { releaseScan.signal() }
        XCTAssertTrue(entered, "in-flight scan should have started")

        // Wi-Fi recovers while the scan is mid-flight. Recovery must complete
        // immediately without blocking on CoreWLAN and cancel the active join.
        clock.advance(2)
        await driver.simulate(satisfied: true)
        XCTAssertEqual(driver.lastGap, FailoverMachine.initialDelay + 2)
        XCTAssertNil(driver.retryTimer)

        // Release the scan, which returns a matched network; the cancelled
        // join must abort immediately before calling associate().
        releaseScan.signal()
        await tick.value

        XCTAssertEqual(backend.scannedSSIDs, ["Name's iPhone"])
        XCTAssertTrue(
            backend.associations.isEmpty,
            "recovered Mac must never be pulled onto the phone hotspot after scan finishes"
        )
        XCTAssertNil(driver.retryTimer, "recovery must not leave a retry timer scheduled")
        driver.stop()
    }

    @MainActor
    func testWiFiRecoveryViaHandlePathCancelsBetweenScanCandidates() async throws {
        let queue = HotspotQueue(label: "test.hotspot.recovery-between")
        let backend = FakeHotspotBackend(queue: queue, matchingSSIDs: ["Name\u{2019}s iPhone"])
        let scanEntered = DispatchSemaphore(value: 0)
        let releaseScan = DispatchSemaphore(value: 0)
        backend.setOnScan { ssid in
            if ssid == "Name's iPhone" {
                scanEntered.signal()
                releaseScan.wait()
            }
        }
        let joiner = CoreWLANHotspotJoiner(queue: queue, openInterface: backend.openInterface)

        let keychain = FakeKeychainStore()
        try keychain.set(service: KeychainStore.service, account: "Name's iPhone", value: "secret")
        var config = Config()
        config.hotspotSSID = "Name's iPhone"
        let clock = FakeClock(Date(timeIntervalSince1970: 1_800_000_000))
        let driver = NetworkFailover(
            paths: home.paths,
            keychain: keychain,
            hotspotJoiner: joiner,
            notifier: RecordingNotifier(),
            wifiInterface: "en0",
            clock: { clock.now }
        ) { config }

        await driver.simulate(satisfied: false)
        clock.advance(FailoverMachine.initialDelay)
        let tick = driver.fireTimer()

        let entered = await withCheckedContinuation { cont in
            DispatchQueue.global().async {
                cont.resume(returning: scanEntered.wait(timeout: .now() + 5) == .success)
            }
        }
        defer { releaseScan.signal() }
        XCTAssertTrue(entered)

        // Trigger recovery through the NWPathMonitor handler entry point and
        // immediately release the scan with NO Task hop or yield in between:
        // handlePath(satisfied: true) must cancel active joins synchronously
        // so the completed scan never calls associate() or candidate 2.
        clock.advance(3)
        driver.handlePath(satisfied: true)
        releaseScan.signal()

        await tick.value
        try await waitUntilCondition("Wi-Fi recovery to complete") { driver.lastGap != nil }

        XCTAssertEqual(backend.scannedSSIDs, ["Name's iPhone"], "candidate 2 must not run after Wi-Fi recovery")
        XCTAssertTrue(backend.associations.isEmpty, "associate() must not run after Wi-Fi recovery")
        XCTAssertNil(driver.retryTimer)
        driver.stop()
    }

    @MainActor
    func testRecoveryBeforeQueuedTimerTaskRunsDropsStaleJoinAndRetry() async throws {
        let queue = HotspotQueue(label: "test.hotspot.stale-queued-timer")
        let backend = FakeHotspotBackend(queue: queue, matchingSSIDs: ["Name's iPhone"])
        let joiner = CoreWLANHotspotJoiner(queue: queue, openInterface: backend.openInterface)

        let keychain = FakeKeychainStore()
        try keychain.set(service: KeychainStore.service, account: "Name's iPhone", value: "secret")
        var config = Config()
        config.hotspotSSID = "Name's iPhone"
        let clock = FakeClock(Date(timeIntervalSince1970: 1_800_000_000))
        let driver = NetworkFailover(
            paths: home.paths,
            keychain: keychain,
            hotspotJoiner: joiner,
            notifier: RecordingNotifier(),
            wifiInterface: "en0",
            clock: { clock.now }
        ) { config }

        await driver.simulate(satisfied: false)
        clock.advance(FailoverMachine.initialDelay)
        // Queue the timer task without yielding, then recover immediately so
        // recovery runs before the queued apply() starts.
        let tick = driver.fireTimer()
        clock.advance(1)
        await driver.simulate(satisfied: true)
        await tick.value

        XCTAssertTrue(backend.scans.isEmpty, "stale queued timer tick must not scan after recovery")
        XCTAssertTrue(backend.associations.isEmpty, "stale queued timer tick must not associate after recovery")
        XCTAssertNil(driver.retryTimer, "stale queued timer tick must not arm a retry timer after recovery")
        driver.stop()
    }

    @MainActor
    func testHandlePathRecoveryCancelsInFlightMatchSynchronouslyBeforeAssociate() async throws {
        let queue = HotspotQueue(label: "test.hotspot.sync-recovery-cancel")
        let backend = FakeHotspotBackend(queue: queue, matchingSSIDs: ["Name's iPhone"])
        let scanEntered = DispatchSemaphore(value: 0)
        let releaseScan = DispatchSemaphore(value: 0)
        backend.setOnScan { _ in
            scanEntered.signal()
            releaseScan.wait()
        }
        let joiner = CoreWLANHotspotJoiner(queue: queue, openInterface: backend.openInterface)

        let keychain = FakeKeychainStore()
        try keychain.set(service: KeychainStore.service, account: "Name's iPhone", value: "secret")
        var config = Config()
        config.hotspotSSID = "Name's iPhone"
        let clock = FakeClock(Date(timeIntervalSince1970: 1_800_000_000))
        let driver = NetworkFailover(
            paths: home.paths,
            keychain: keychain,
            hotspotJoiner: joiner,
            notifier: RecordingNotifier(),
            wifiInterface: "en0",
            clock: { clock.now }
        ) { config }

        await driver.simulate(satisfied: false)
        clock.advance(FailoverMachine.initialDelay)
        let tick = driver.fireTimer()

        let entered = await withCheckedContinuation { cont in
            DispatchQueue.global().async {
                cont.resume(returning: scanEntered.wait(timeout: .now() + 5) == .success)
            }
        }
        defer { releaseScan.signal() }
        XCTAssertTrue(entered)

        // Synchronously cancel via handlePath(satisfied: true) and immediately
        // unblock the matching scan without awaiting any Task hop.
        clock.advance(2)
        driver.handlePath(satisfied: true)
        releaseScan.signal()

        await tick.value
        try await waitUntilCondition("Wi-Fi recovery to complete") { driver.lastGap != nil }

        XCTAssertEqual(backend.scannedSSIDs, ["Name's iPhone"])
        XCTAssertTrue(backend.associations.isEmpty, "synchronous recovery must prevent associate() without waiting on Task hops")
        XCTAssertNil(driver.retryTimer)
        driver.stop()
    }

    @MainActor
    func testRapidHandlePathFalseThenTrueBlipStillRecoversInOrder() async throws {
        let clock = FakeClock(Date(timeIntervalSince1970: 1_800_000_000))
        let driver = NetworkFailover(
            paths: home.paths,
            keychain: FakeKeychainStore(),
            hotspotJoiner: RecordingHotspotJoiner(),
            notifier: RecordingNotifier(),
            wifiInterface: "en0",
            clock: { clock.now }
        ) { Config() }

        // Deliver unsatisfied then satisfied back-to-back before the queued
        // unsatisfied task runs; recovery must still clear the outage in order.
        driver.handlePath(satisfied: false)
        driver.handlePath(satisfied: true)
        try await waitUntilCondition("rapid blip recovery") { driver.lastGap != nil }

        XCTAssertFalse(driver.machine.inOutage)
        XCTAssertNil(driver.retryTimer)
        driver.stop()
    }

    @MainActor
    func testDuplicateUnsatisfiedFollowedImmediatelyByRecoveryDoesNotRestartOutage() async throws {
        let clock = FakeClock(Date(timeIntervalSince1970: 1_800_000_000))
        let driver = NetworkFailover(
            paths: home.paths,
            keychain: FakeKeychainStore(),
            hotspotJoiner: RecordingHotspotJoiner(),
            notifier: RecordingNotifier(),
            wifiInterface: "en0",
            clock: { clock.now }
        ) { Config() }

        // Enter an outage, then deliver a duplicate unsatisfied update
        // immediately followed by recovery. The duplicate must never queue past
        // recovery and start a fresh outage with a retry timer.
        driver.handlePath(satisfied: false)
        XCTAssertTrue(driver.machine.inOutage)
        clock.advance(2)
        driver.handlePath(satisfied: false)
        driver.handlePath(satisfied: true)

        for _ in 0..<20 { await Task.yield() }
        try await waitUntilCondition("recovery after duplicate unsatisfied") { driver.lastGap != nil }

        XCTAssertFalse(driver.machine.inOutage, "duplicate unsatisfied must not restart an outage after recovery")
        XCTAssertNil(driver.retryTimer, "duplicate unsatisfied must not arm a retry timer after recovery")
        driver.stop()
    }

    @MainActor
    func testStopCancelsInFlightJoinBeforeAssociate() async throws {
        let queue = HotspotQueue(label: "test.hotspot.stop-cancel")
        let backend = FakeHotspotBackend(queue: queue, matchingSSIDs: ["Name's iPhone"])
        let scanEntered = DispatchSemaphore(value: 0)
        let releaseScan = DispatchSemaphore(value: 0)
        backend.setOnScan { _ in
            scanEntered.signal()
            releaseScan.wait()
        }
        let joiner = CoreWLANHotspotJoiner(queue: queue, openInterface: backend.openInterface)

        let keychain = FakeKeychainStore()
        try keychain.set(service: KeychainStore.service, account: "Name's iPhone", value: "secret")
        var config = Config()
        config.hotspotSSID = "Name's iPhone"
        let clock = FakeClock(Date(timeIntervalSince1970: 1_800_000_000))
        let driver = NetworkFailover(
            paths: home.paths,
            keychain: keychain,
            hotspotJoiner: joiner,
            notifier: RecordingNotifier(),
            wifiInterface: "en0",
            clock: { clock.now }
        ) { config }

        await driver.simulate(satisfied: false)
        clock.advance(FailoverMachine.initialDelay)
        let tick = driver.fireTimer()

        let entered = await withCheckedContinuation { cont in
            DispatchQueue.global().async {
                cont.resume(returning: scanEntered.wait(timeout: .now() + 5) == .success)
            }
        }
        defer { releaseScan.signal() }
        XCTAssertTrue(entered)

        driver.stop()
        releaseScan.signal()
        await tick.value

        XCTAssertTrue(backend.associations.isEmpty, "stopped session must never associate")
        XCTAssertNil(driver.retryTimer)
    }

    // MARK: - Configured-SSID-first + last-matched spelling cache

    func testSpellingCachePromotesLastMatchedFallsBackAndClearsOnSSIDChange() async throws {
        let queue = HotspotQueue(label: "test.hotspot.cache")
        let cache = HotspotSpellingCache()
        let backend = FakeHotspotBackend(queue: queue, matchingSSIDs: ["Name\u{2019}s iPhone"])
        let joiner = CoreWLANHotspotJoiner(
            queue: queue,
            spellingCache: cache,
            openInterface: backend.openInterface
        )

        // 1. Initial attempt preserves configured-SSID-first order (2 directed scans).
        let attempt1 = try await joiner.join(ssid: "Name's iPhone", password: "pw", interfaceName: "en0")
        XCTAssertTrue(attempt1)
        XCTAssertEqual(backend.scannedSSIDs, ["Name's iPhone", "Name\u{2019}s iPhone"])
        XCTAssertEqual(backend.associations.map(\.ssid), ["Name\u{2019}s iPhone"])

        // 2. Subsequent retry/outage promotes the last-matched curly spelling (1 directed scan).
        backend.resetLog()
        let attempt2 = try await joiner.join(ssid: "Name's iPhone", password: "pw", interfaceName: "en0")
        XCTAssertTrue(attempt2)
        XCTAssertEqual(backend.scannedSSIDs, ["Name\u{2019}s iPhone"])
        XCTAssertEqual(backend.associations.map(\.ssid), ["Name\u{2019}s iPhone"])

        // 3. Temporary out-of-range miss still falls back through all candidates,
        //    and keeps the cached spelling ready for when the hotspot returns.
        backend.resetLog()
        backend.matchingSSIDs = []
        let attempt3 = try await joiner.join(ssid: "Name's iPhone", password: "pw", interfaceName: "en0")
        XCTAssertFalse(attempt3)
        XCTAssertEqual(backend.scannedSSIDs, ["Name\u{2019}s iPhone", "Name's iPhone"])
        XCTAssertTrue(backend.associations.isEmpty)

        backend.resetLog()
        backend.matchingSSIDs = ["Name\u{2019}s iPhone"]
        let attempt4 = try await joiner.join(ssid: "Name's iPhone", password: "pw", interfaceName: "en0")
        XCTAssertTrue(attempt4)
        XCTAssertEqual(backend.scannedSSIDs, ["Name\u{2019}s iPhone"])

        // 4. Cached spelling misses and another candidate matches: falls back and updates cache.
        backend.resetLog()
        backend.matchingSSIDs = ["Name's iPhone"]
        let attempt5 = try await joiner.join(ssid: "Name's iPhone", password: "pw", interfaceName: "en0")
        XCTAssertTrue(attempt5)
        XCTAssertEqual(backend.scannedSSIDs, ["Name\u{2019}s iPhone", "Name's iPhone"])
        XCTAssertEqual(backend.associations.map(\.ssid), ["Name's iPhone"])

        // Next attempt uses the updated straight spelling first (1 directed scan).
        backend.resetLog()
        let attempt6 = try await joiner.join(ssid: "Name's iPhone", password: "pw", interfaceName: "en0")
        XCTAssertTrue(attempt6)
        XCTAssertEqual(backend.scannedSSIDs, ["Name's iPhone"])

        // 5. Populate curly spelling again, then switch configured SSID:
        //    cache clears so switching back starts configured-SSID-first again.
        backend.resetLog()
        backend.matchingSSIDs = ["Name\u{2019}s iPhone"]
        let attempt7 = try await joiner.join(ssid: "Name's iPhone", password: "pw", interfaceName: "en0")
        XCTAssertTrue(attempt7)
        XCTAssertEqual(cache.candidates(for: "Name's iPhone"), ["Name\u{2019}s iPhone", "Name's iPhone"])

        backend.resetLog()
        backend.matchingSSIDs = []
        let otherAttempt = try await joiner.join(ssid: "Other's iPhone", password: "pw", interfaceName: "en0")
        XCTAssertFalse(otherAttempt)
        XCTAssertEqual(backend.scannedSSIDs, ["Other's iPhone", "Other\u{2019}s iPhone"])

        backend.resetLog()
        backend.matchingSSIDs = ["Name\u{2019}s iPhone"]
        let switchedBack = try await joiner.join(ssid: "Name's iPhone", password: "pw", interfaceName: "en0")
        XCTAssertTrue(switchedBack)
        XCTAssertEqual(
            backend.scannedSSIDs,
            ["Name's iPhone", "Name\u{2019}s iPhone"],
            "changing the configured SSID must clear the cached spelling for the previous SSID"
        )
    }

    @MainActor
    func testSSIDChangeWithoutSavedPasswordClearsCacheBeforeSwitchingBack() async throws {
        let queue = HotspotQueue(label: "test.hotspot.cache-no-pw-switch")
        let cache = HotspotSpellingCache()
        let backend = FakeHotspotBackend(queue: queue, matchingSSIDs: ["Name\u{2019}s iPhone"])
        let joiner = CoreWLANHotspotJoiner(
            queue: queue,
            spellingCache: cache,
            openInterface: backend.openInterface
        )

        let keychain = FakeKeychainStore()
        try keychain.set(service: KeychainStore.service, account: "Name's iPhone", value: "secret")
        let hotspot = Locked("Name's iPhone")
        let driver = NetworkFailover(
            paths: home.paths,
            keychain: keychain,
            hotspotJoiner: joiner,
            notifier: RecordingNotifier(),
            wifiInterface: "en0"
        ) {
            var config = Config()
            config.hotspotSSID = hotspot.value
            return config
        }

        // First join caches curly spelling for A.
        await driver.joinHotspot()
        XCTAssertEqual(backend.scannedSSIDs, ["Name's iPhone", "Name\u{2019}s iPhone"])

        // Switch configured SSID to B (which has no saved password and never scans).
        backend.resetLog()
        hotspot.value = "Other's iPhone"
        await driver.joinHotspot()
        XCTAssertTrue(backend.scans.isEmpty)

        // Switch back to A: must start configured-SSID-first again, not with A's stale cache.
        hotspot.value = "Name's iPhone"
        await driver.joinHotspot()
        XCTAssertEqual(backend.scannedSSIDs, ["Name's iPhone", "Name\u{2019}s iPhone"])
        driver.stop()
    }

    func testStaleScanCannotRestoreCacheAfterConfiguredSSIDChanges() async throws {
        let queue = HotspotQueue(label: "test.hotspot.stale-cache-write")
        let cache = HotspotSpellingCache()
        let backend = FakeHotspotBackend(queue: queue, matchingSSIDs: ["Name\u{2019}s iPhone"])
        let scanEntered = DispatchSemaphore(value: 0)
        let releaseScan = DispatchSemaphore(value: 0)
        backend.setOnScan { ssid in
            if ssid == "Name\u{2019}s iPhone" {
                scanEntered.signal()
                releaseScan.wait()
            }
        }
        let joiner = CoreWLANHotspotJoiner(
            queue: queue,
            spellingCache: cache,
            openInterface: backend.openInterface
        )

        let staleJoin = Task {
            try await joiner.join(ssid: "Name's iPhone", password: "pw", interfaceName: "en0")
        }
        let entered = await withCheckedContinuation { cont in
            DispatchQueue.global().async {
                cont.resume(returning: scanEntered.wait(timeout: .now() + 5) == .success)
            }
        }
        defer { releaseScan.signal() }
        XCTAssertTrue(entered)

        // Configured SSID changes while the scan for A is still in flight.
        joiner.syncConfiguredSSID("Other's iPhone")
        releaseScan.signal()
        _ = try await staleJoin.value

        // Even though A's old scan finished after the change, switching back to
        // A must not see the stale cached spelling.
        backend.setOnScan(nil)
        backend.resetLog()
        let fresh = try await joiner.join(ssid: "Name's iPhone", password: "pw", interfaceName: "en0")
        XCTAssertTrue(fresh)
        XCTAssertEqual(backend.scannedSSIDs, ["Name's iPhone", "Name\u{2019}s iPhone"])
    }

    func testQueuedJoinCannotRestoreStaleCacheAfterConfiguredSSIDChanges() async throws {
        let queue = HotspotQueue(label: "test.hotspot.queued-stale-cache")
        let cache = HotspotSpellingCache()

        // Hold the serial queue with an earlier unrelated join.
        let blockerBackend = FakeHotspotBackend(queue: queue, matchingSSIDs: [])
        let blockerEntered = DispatchSemaphore(value: 0)
        let releaseBlocker = DispatchSemaphore(value: 0)
        blockerBackend.setOnScan { _ in
            blockerEntered.signal()
            releaseBlocker.wait()
        }
        let blockerJoiner = CoreWLANHotspotJoiner(
            queue: queue,
            spellingCache: HotspotSpellingCache(),
            openInterface: blockerBackend.openInterface
        )
        let blockerTask = Task {
            try await blockerJoiner.join(ssid: "Blocker", password: "pw", interfaceName: "en0")
        }
        let entered = await withCheckedContinuation { cont in
            DispatchQueue.global().async {
                cont.resume(returning: blockerEntered.wait(timeout: .now() + 5) == .success)
            }
        }
        defer { releaseBlocker.signal() }
        XCTAssertTrue(entered)

        // Start a join for A (captures generation at handoff) while the queue is
        // still blocked, then switch configured SSID to B before A even runs.
        let backend = FakeHotspotBackend(queue: queue, matchingSSIDs: ["Name\u{2019}s iPhone"])
        let joiner = CoreWLANHotspotJoiner(
            queue: queue,
            spellingCache: cache,
            openInterface: backend.openInterface
        )
        let queuedA = joiner.startJoin(ssid: "Name's iPhone", password: "pw", interfaceName: "en0")
        joiner.syncConfiguredSSID("Other's iPhone")
        releaseBlocker.signal()

        _ = try await blockerTask.value
        _ = try await queuedA.value

        // Even though queuedA ran after syncConfiguredSSID("Other's iPhone"),
        // it must not switch the cache back to A or populate A's cached spelling.
        XCTAssertEqual(cache.candidates(for: "Name's iPhone"), ["Name's iPhone", "Name\u{2019}s iPhone"])
        backend.resetLog()
        let freshA = try await joiner.join(ssid: "Name's iPhone", password: "pw", interfaceName: "en0")
        XCTAssertTrue(freshA)
        XCTAssertEqual(backend.scannedSSIDs, ["Name's iPhone", "Name\u{2019}s iPhone"])
    }

    @MainActor
    func testSessionManagerConfigSSIDChangeClearsSharedSpellingCacheWithoutJoin() async throws {
        defer { HotspotSpellingCache.shared.syncConfiguredSSID("") }
        HotspotSpellingCache.shared.syncConfiguredSSID("")

        let harness = Harness()
        defer { harness.home.destroy() }
        let manager = harness.makeManager()
        manager.config.hotspotSSID = "Name's iPhone"

        let queue = HotspotQueue(label: "test.hotspot.shared-cache-config")
        let backend = FakeHotspotBackend(queue: queue, matchingSSIDs: ["Name\u{2019}s iPhone"])
        let joiner = CoreWLANHotspotJoiner(
            queue: queue,
            spellingCache: .shared,
            openInterface: backend.openInterface
        )

        let first = try await joiner.join(ssid: "Name's iPhone", password: "pw", interfaceName: "en0")
        XCTAssertTrue(first)
        XCTAssertEqual(HotspotSpellingCache.shared.candidates(for: "Name's iPhone"), ["Name\u{2019}s iPhone", "Name's iPhone"])

        // Settings edits A -> B -> A with no password save or join in between.
        manager.config.hotspotSSID = "Other's iPhone"
        manager.config.hotspotSSID = "Name's iPhone"

        backend.resetLog()
        let second = try await joiner.join(ssid: "Name's iPhone", password: "pw", interfaceName: "en0")
        XCTAssertTrue(second)
        XCTAssertEqual(
            backend.scannedSSIDs,
            ["Name's iPhone", "Name\u{2019}s iPhone"],
            "editing hotspotSSID from A to B and back to A in Settings must clear A's cached spelling"
        )
    }

    func testSpellingCacheComparesByExactUTF8BytesForCanonicalEquivalents() async throws {
        let nfcConfigured = "Caf\u{00E9}'s iPhone"
        let nfcCurly = "Caf\u{00E9}\u{2019}s iPhone"
        let nfdConfigured = "Cafe\u{0301}'s iPhone"
        let nfdCurly = "Cafe\u{0301}\u{2019}s iPhone"
        XCTAssertEqual(nfcConfigured, nfdConfigured, "Swift String equality treats NFC and NFD as equal")
        XCTAssertNotEqual(Data(nfcConfigured.utf8), Data(nfdConfigured.utf8))

        let queue = HotspotQueue(label: "test.hotspot.utf8-bytes")
        let backend = FakeHotspotBackend(queue: queue, matchingSSIDs: [nfcCurly])
        let joiner = CoreWLANHotspotJoiner(queue: queue, openInterface: backend.openInterface)

        // Cache NFC curly spelling.
        let nfcJoined = try await joiner.join(ssid: nfcConfigured, password: "pw", interfaceName: "en0")
        XCTAssertTrue(nfcJoined)
        XCTAssertEqual(backend.scans.map(\.ssidData), [Data(nfcConfigured.utf8), Data(nfcCurly.utf8)])

        // Switching to NFD-encoded configured SSID must not reuse NFC bytes.
        backend.resetLog()
        backend.matchingSSIDs = [nfdCurly]
        let nfdJoined = try await joiner.join(ssid: nfdConfigured, password: "pw", interfaceName: "en0")
        XCTAssertTrue(nfdJoined)
        XCTAssertEqual(backend.scans.map(\.ssidData), [Data(nfdConfigured.utf8), Data(nfdCurly.utf8)])
    }

    func testSpellingCachePreservesRemainingOrderForThreeCandidateSSID() async throws {
        let queue = HotspotQueue(label: "test.hotspot.three-candidates")
        let backend = FakeHotspotBackend(queue: queue, matchingSSIDs: ["A's B's"])
        let joiner = CoreWLANHotspotJoiner(queue: queue, openInterface: backend.openInterface)

        // Initial attempt tries configured-SSID-first order (3 scans).
        let first = try await joiner.join(ssid: "A's B\u{2019}s", password: "pw", interfaceName: "en0")
        XCTAssertTrue(first)
        XCTAssertEqual(backend.scannedSSIDs, ["A's B\u{2019}s", "A\u{2019}s B\u{2019}s", "A's B's"])

        // Second attempt promotes the 3rd candidate to first (1 scan).
        backend.resetLog()
        let second = try await joiner.join(ssid: "A's B\u{2019}s", password: "pw", interfaceName: "en0")
        XCTAssertTrue(second)
        XCTAssertEqual(backend.scannedSSIDs, ["A's B's"])

        // When the cached candidate misses, remaining candidates stay in their original order.
        backend.resetLog()
        backend.matchingSSIDs = ["A\u{2019}s B\u{2019}s"]
        let third = try await joiner.join(ssid: "A's B\u{2019}s", password: "pw", interfaceName: "en0")
        XCTAssertTrue(third)
        XCTAssertEqual(backend.scannedSSIDs, ["A's B's", "A's B\u{2019}s", "A\u{2019}s B\u{2019}s"])
    }

    func testMissingInterfaceThrowsHotspotJoinError() async throws {
        let queue = HotspotQueue(label: "test.hotspot.missing-iface")
        let backend = FakeHotspotBackend(queue: queue)
        backend.missingInterface = true
        let joiner = CoreWLANHotspotJoiner(queue: queue, openInterface: backend.openInterface)

        do {
            _ = try await joiner.join(ssid: "Name's iPhone", password: "pw", interfaceName: "en9")
            XCTFail("expected HotspotJoinError.missingInterface")
        } catch let error as HotspotJoinError {
            XCTAssertEqual(error.localizedDescription, "CoreWLAN could not open Wi-Fi interface en9")
        }
        XCTAssertTrue(backend.scans.isEmpty)
        XCTAssertTrue(backend.associations.isEmpty)
    }
}
