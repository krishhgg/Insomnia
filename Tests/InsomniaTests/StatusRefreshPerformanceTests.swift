import CoreLocation
import IOKit.ps
import Observation
import XCTest
@testable import Insomnia

/// Regression tests and microbenchmarks for:
/// 1. Native CoreWLAN / SystemConfiguration Wi-Fi SSID reads with interface caching and networksetup fallback.
/// 2. `AppServices` shared Wi-Fi reader, concurrent `refreshOnDemand`, deduplicated `refreshInstant`, and task pruning.
/// 3. `PowerMonitor` single `IOPSCopyPowerSourcesInfo()` snapshot pass.
/// 4. `SystemStatus` / `LiveStatusSource` `@Observable` equality guards.
@MainActor
final class StatusRefreshPerformanceTests: XCTestCase {
    private final class Box<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var _value: T
        init(_ value: T) { _value = value }
        var value: T {
            get { lock.withLock { _value } }
            set { lock.withLock { _value = newValue } }
        }
        func modify<R>(_ body: (inout T) -> R) -> R {
            lock.withLock { body(&_value) }
        }
    }

    private final class DeallocationProbe: @unchecked Sendable {}

    private func batteryDescription(
        current: Int = 64,
        max: Int = 100,
        state: String = kIOPSBatteryPowerValue,
        charging: Bool = false,
        timeToEmpty: Int? = 152,
        timeToFull: Int? = nil
    ) -> [String: Any] {
        var d: [String: Any] = [
            kIOPSTypeKey: kIOPSInternalBatteryType,
            kIOPSPowerSourceStateKey: state,
            kIOPSIsChargingKey: charging,
            kIOPSCurrentCapacityKey: current,
            kIOPSMaxCapacityKey: max,
        ]
        if let timeToEmpty { d[kIOPSTimeToEmptyKey] = timeToEmpty }
        if let timeToFull { d[kIOPSTimeToFullChargeKey] = timeToFull }
        return d
    }

    // MARK: 1. Native Wi-Fi SSID reader & fallback

    func testNativeCoreWLANSSIDRunsOffMainThreadCachesInterfaceAndSkipsNetworksetup() async {
        let hints = Box<[String?]>([])
        let onMain = Box<[Bool]>([])
        let subprocessCalls = Box<[[String]]>([])

        let reader = WiFiStatusReader(
            discoverInterface: { XCTFail("resolveInterface should not be called directly"); return nil },
            readNativeSSID: { hint in
                hints.modify { $0.append(hint) }
                onMain.modify { $0.append(Thread.isMainThread) }
                return .ssid("Office-5G", interface: hint ?? "en0")
            },
            runNetworksetup: { args in
                subprocessCalls.modify { $0.append(args) }
                return ShellResult(status: 0, stdout: "", stderr: "")
            }
        )

        let first = await reader.currentSSID()
        let second = await reader.currentSSID()

        XCTAssertEqual(first, "Office-5G")
        XCTAssertEqual(second, "Office-5G")
        XCTAssertEqual(reader.cachedInterface, "en0")
        XCTAssertEqual(hints.value, [nil, "en0"])
        XCTAssertEqual(onMain.value, [false, false], "CoreWLAN calls must run off @MainActor")
        XCTAssertEqual(subprocessCalls.value, [], "native CoreWLAN path must spawn zero networksetup subprocesses")
    }

    /// Guardrail: whenever CoreWLAN returns nil (Location denied or Wi-Fi
    /// disconnected), fall back to `/usr/sbin/networksetup -getairportnetwork`
    /// using the cached interface (zero `-listallhardwareports` calls),
    /// matching `main` 100% and preserving `WiFiStatusName` labels.
    func testCoreWLANNilFallsBackToNetworksetupAndPreservesWiFiStatusNameLabels() async {
        let subprocessCalls = Box<[[String]]>([])
        let stdout = Box("Current Wi-Fi Network: Office-Fallback\n")

        let reader = WiFiStatusReader(
            readNativeSSID: { hint in .fallback(interface: hint ?? "en0") },
            runNetworksetup: { args in
                subprocessCalls.modify { $0.append(args) }
                return ShellResult(status: 0, stdout: stdout.value, stderr: "")
            }
        )

        let fallbackSSID = await reader.currentSSID()
        XCTAssertEqual(fallbackSSID, "Office-Fallback")
        XCTAssertEqual(reader.cachedInterface, "en0")
        XCTAssertEqual(subprocessCalls.value, [["-getairportnetwork", "en0"]])

        // Disconnected or redacted networksetup output yields nil while keeping the interface cached.
        stdout.value = "You are not associated with an AirPort network.\n"
        let hidden = await reader.currentSSID()
        XCTAssertNil(hidden)
        XCTAssertEqual(reader.cachedInterface, "en0")
        XCTAssertEqual(subprocessCalls.value, [
            ["-getairportnetwork", "en0"],
            ["-getairportnetwork", "en0"],
        ])

        // Verify WiFiStatusName labels remain identical to main.
        XCTAssertEqual(
            WiFiStatusName.display(ssid: hidden, locationAuthorized: false),
            "on (name hidden until Location is allowed)"
        )
        XCTAssertEqual(
            WiFiStatusName.row(ssid: hidden, locationAuthorized: false),
            WiFiStatusName.Display(text: "On", help: WiFiStatusName.hiddenHelp)
        )
        XCTAssertNil(WiFiStatusName.display(ssid: hidden, locationAuthorized: true))
        XCTAssertNil(WiFiStatusName.row(ssid: hidden, locationAuthorized: true))
    }

    func testNoNativeInterfaceFallsBackToNetworksetupHardwarePorts() async {
        let subprocessCalls = Box<[[String]]>([])
        let reader = WiFiStatusReader(
            readNativeSSID: { _ in .noInterface },
            runNetworksetup: { args in
                subprocessCalls.modify { $0.append(args) }
                if args == ["-listallhardwareports"] {
                    return ShellResult(status: 0, stdout: "Hardware Port: Wi-Fi\nDevice: en1\n", stderr: "")
                }
                return ShellResult(status: 0, stdout: "Current Wi-Fi Network: LabNet\n", stderr: "")
            }
        )

        let ssid = await reader.currentSSID()

        XCTAssertEqual(ssid, "LabNet")
        XCTAssertEqual(reader.cachedInterface, "en1")
        XCTAssertEqual(subprocessCalls.value, [
            ["-listallhardwareports"],
            ["-getairportnetwork", "en1"],
        ])
    }

    func testCachedInterfaceInvalidatesAndRediscoversOnNetworksetupError() async {
        let subprocessCalls = Box<[[String]]>([])
        let reader = WiFiStatusReader(
            initialInterface: "en0",
            readNativeSSID: { hint in .fallback(interface: hint ?? "en0") },
            runNetworksetup: { args in
                subprocessCalls.modify { $0.append(args) }
                switch args {
                case ["-getairportnetwork", "en0"]:
                    return ShellResult(status: 10, stdout: "en0 is not a Wi-Fi interface.\n", stderr: "")
                case ["-listallhardwareports"]:
                    return ShellResult(status: 0, stdout: "Hardware Port: Wi-Fi\nDevice: en1\n", stderr: "")
                case ["-getairportnetwork", "en1"]:
                    return ShellResult(status: 0, stdout: "Current Wi-Fi Network: SwitchedNet\n", stderr: "")
                default:
                    XCTFail("Unexpected networksetup args: \(args)")
                    return ShellResult(status: 1, stdout: "", stderr: "")
                }
            }
        )

        let ssid = await reader.currentSSID()

        XCTAssertEqual(ssid, "SwitchedNet")
        XCTAssertEqual(reader.cachedInterface, "en1")
        XCTAssertEqual(subprocessCalls.value, [
            ["-getairportnetwork", "en0"],
            ["-listallhardwareports"],
            ["-getairportnetwork", "en1"],
        ])
    }

    func testCachedInterfaceInvalidatesWhenNetworksetupThrows() async {
        let exe = NetworkFailover.networksetup
        let reader = WiFiStatusReader(
            initialInterface: "en0",
            readNativeSSID: { hint in .fallback(interface: hint ?? "en0") },
            runNetworksetup: { _ in throw ShellTimeoutError.timedOut(exe: exe, seconds: 5) }
        )

        let ssid = await reader.currentSSID()

        XCTAssertNil(ssid)
        XCTAssertNil(reader.cachedInterface)
    }

    func testNativeInterfaceChangeUpdatesCacheWithoutSubprocess() async {
        let subprocessCalls = Box<[[String]]>([])
        let reader = WiFiStatusReader(
            initialInterface: "en0",
            readNativeSSID: { hint in
                XCTAssertEqual(hint, "en0")
                return .ssid("USB-WiFi", interface: "en5")
            },
            runNetworksetup: { args in
                subprocessCalls.modify { $0.append(args) }
                return ShellResult(status: 0, stdout: "", stderr: "")
            }
        )

        let ssid = await reader.currentSSID()

        XCTAssertEqual(ssid, "USB-WiFi")
        XCTAssertEqual(reader.cachedInterface, "en5")
        XCTAssertEqual(subprocessCalls.value, [])
    }

    func testResolveInterfaceUsesCacheAndNativeDiscoveryBeforeNetworksetup() async {
        let nativeCalls = Box(0)
        let onMain = Box(true)
        let subprocessCalls = Box<[[String]]>([])

        let reader = WiFiStatusReader(
            discoverInterface: {
                nativeCalls.modify { $0 += 1 }
                onMain.value = Thread.isMainThread
                return "en1"
            },
            runNetworksetup: { args in
                subprocessCalls.modify { $0.append(args) }
                return ShellResult(status: 0, stdout: "", stderr: "")
            }
        )

        let first = await reader.resolveInterface()
        let second = await reader.resolveInterface()

        XCTAssertEqual(first, "en1")
        XCTAssertEqual(second, "en1")
        XCTAssertFalse(onMain.value)
        XCTAssertEqual(nativeCalls.value, 1, "second resolveInterface must hit cache")
        XCTAssertEqual(subprocessCalls.value, [])
    }

    func testNetworkFailoverUsesSharedWiFiReaderAndUpdatesWifiInterface() async {
        let home = TempHome()
        defer { home.destroy() }
        let reader = WiFiStatusReader(
            readNativeSSID: { _ in .ssid("SessionNet", interface: "en1") },
            runNetworksetup: { _ in
                XCTFail("networksetup should not run when CoreWLAN returns SSID")
                return ShellResult(status: 0, stdout: "", stderr: "")
            }
        )
        let failover = NetworkFailover(
            paths: home.paths,
            keychain: FakeKeychainStore(),
            wifiReader: reader,
            notifier: RecordingNotifier()
        ) { Config() }

        let ssid = await failover.currentSSID()

        XCTAssertEqual(ssid, "SessionNet")
        XCTAssertEqual(failover.wifiInterface, "en1")
        XCTAssertEqual(reader.cachedInterface, "en1")
    }

    func testNetworkFailoverPreservesWifiInterfaceAcrossSSIDTimeoutAndUpdatesOnDiscovery() async throws {
        let home = TempHome()
        defer { home.destroy() }
        let exe = NetworkFailover.networksetup
        let shouldTimeout = Box(true)
        let reader = WiFiStatusReader(
            initialInterface: "en0",
            readNativeSSID: { hint in
                if shouldTimeout.value {
                    return .fallback(interface: hint ?? "en0")
                }
                return .ssid("MovedNet", interface: "en1")
            },
            runNetworksetup: { _ in
                throw ShellTimeoutError.timedOut(exe: exe, seconds: 5)
            }
        )
        let keychain = FakeKeychainStore()
        try keychain.set(service: KeychainStore.service, account: "Phone", value: "secret")
        let joiner = RecordingHotspotJoiner()
        var config = Config()
        config.hotspotSSID = "Phone"
        let failover = NetworkFailover(
            paths: home.paths,
            keychain: keychain,
            hotspotJoiner: joiner,
            wifiReader: reader,
            notifier: RecordingNotifier(),
            wifiInterface: "en0"
        ) { config }

        let failedSSID = await failover.currentSSID()
        XCTAssertNil(failedSSID)
        XCTAssertNil(reader.cachedInterface, "reader cache should still invalidate on timeout")
        XCTAssertEqual(failover.wifiInterface, "en0", "failover must preserve last known interface for hotspot retries")

        await failover.joinHotspot()
        XCTAssertEqual(joiner.calls, [.init(ssid: "Phone", password: "secret", interfaceName: "en0")])

        shouldTimeout.value = false
        let recoveredSSID = await failover.currentSSID()
        XCTAssertEqual(recoveredSSID, "MovedNet")
        XCTAssertEqual(failover.wifiInterface, "en1", "confirmed discovery must replace failover interface")
    }

    /// If startup interface discovery times out after a concurrent SSID read
    /// already confirmed `en1`, startup must not overwrite `wifiInterface`
    /// with `nil`.
    func testSlowStartupDiscoveryTimeoutDoesNotClearInterfaceConfirmedByConcurrentSSIDRead() async {
        let home = TempHome()
        defer { home.destroy() }
        let exe = NetworkFailover.networksetup
        let discoveryEntered = expectation(description: "startup discovery entered networksetup")
        let releaseDiscovery = Box<CheckedContinuation<ShellResult, any Error>?>(nil)

        let reader = WiFiStatusReader(
            discoverInterface: { nil },
            readNativeSSID: { _ in .ssid("ConfirmedNet", interface: "en1") },
            runNetworksetup: { args in
                XCTAssertEqual(args, ["-listallhardwareports"])
                return try await withCheckedThrowingContinuation { continuation in
                    releaseDiscovery.value = continuation
                    discoveryEntered.fulfill()
                }
            }
        )
        let failover = NetworkFailover(
            paths: home.paths,
            keychain: FakeKeychainStore(),
            wifiReader: reader,
            notifier: RecordingNotifier()
        ) { Config() }

        let startTask = Task { await failover.start() }
        await fulfillment(of: [discoveryEntered], timeout: 5)

        let ssid = await failover.currentSSID()
        XCTAssertEqual(ssid, "ConfirmedNet")
        XCTAssertEqual(failover.wifiInterface, "en1")

        releaseDiscovery.value?.resume(throwing: ShellTimeoutError.timedOut(exe: exe, seconds: 5))
        await startTask.value
        defer { failover.stop() }

        XCTAssertEqual(failover.wifiInterface, "en1", "startup discovery timeout must not clear confirmed wifiInterface")
        XCTAssertEqual(reader.cachedInterface, "en1")
    }

    /// A slower fallback lookup for `en0` finishing after a newer lookup
    /// confirmed `en1` must not overwrite `wifiInterface` or the reader cache
    /// back to `en0`.
    func testStaleFallbackSSIDLookupDoesNotOverwriteNewerConfirmedInterface() async {
        let home = TempHome()
        defer { home.destroy() }
        let fallbackEntered = expectation(description: "slow fallback entered networksetup")
        let releaseFallback = Box<CheckedContinuation<ShellResult, Never>?>(nil)
        let nativeCall = Box(0)

        let reader = WiFiStatusReader(
            initialInterface: "en0",
            readNativeSSID: { _ in
                let call = nativeCall.modify { count -> Int in
                    count += 1
                    return count
                }
                if call == 1 {
                    return .fallback(interface: "en0")
                }
                return .ssid("NewerNet", interface: "en1")
            },
            runNetworksetup: { args in
                XCTAssertEqual(args, ["-getairportnetwork", "en0"])
                return await withCheckedContinuation { continuation in
                    releaseFallback.value = continuation
                    fallbackEntered.fulfill()
                }
            }
        )
        let failover = NetworkFailover(
            paths: home.paths,
            keychain: FakeKeychainStore(),
            wifiReader: reader,
            notifier: RecordingNotifier(),
            wifiInterface: "en0"
        ) { Config() }

        let slowTask = Task { await failover.currentSSID() }
        await fulfillment(of: [fallbackEntered], timeout: 5)

        let newerSSID = await failover.currentSSID()
        XCTAssertEqual(newerSSID, "NewerNet")
        XCTAssertEqual(failover.wifiInterface, "en1")
        XCTAssertEqual(reader.cachedInterface, "en1")

        releaseFallback.value?.resume(returning: ShellResult(status: 0, stdout: "Current Wi-Fi Network: OldNet\n", stderr: ""))
        _ = await slowTask.value

        XCTAssertEqual(failover.wifiInterface, "en1", "stale fallback lookup must not overwrite newer confirmed interface")
        XCTAssertEqual(reader.cachedInterface, "en1", "stale fallback lookup must not overwrite newer cached interface")
    }

    /// Startup reading a cached `en0` while an SSID lookup is already in flight
    /// must preserve the cache entry's original generation so that when the
    /// in-flight lookup rediscovers `en1`, the driver accepts `en1`.
    func testStartupCacheHitDoesNotBlockInFlightSSIDRediscoveryFromUpdatingWifiInterface() async throws {
        let home = TempHome()
        defer { home.destroy() }
        let fallbackEntered = expectation(description: "in-flight SSID lookup entered networksetup")
        let releaseFallback = Box<CheckedContinuation<ShellResult, Never>?>(nil)

        let reader = WiFiStatusReader(
            initialInterface: "en0",
            readNativeSSID: { hint in .fallback(interface: hint ?? "en0") },
            runNetworksetup: { args in
                switch args {
                case ["-getairportnetwork", "en0"]:
                    return await withCheckedContinuation { continuation in
                        releaseFallback.value = continuation
                        fallbackEntered.fulfill()
                    }
                case ["-listallhardwareports"]:
                    return ShellResult(status: 0, stdout: "Hardware Port: Wi-Fi\nDevice: en1\n", stderr: "")
                case ["-getairportnetwork", "en1"]:
                    return ShellResult(status: 0, stdout: "Current Wi-Fi Network: RediscoveredNet\n", stderr: "")
                default:
                    XCTFail("Unexpected networksetup args: \(args)")
                    return ShellResult(status: 1, stdout: "", stderr: "")
                }
            }
        )
        let keychain = FakeKeychainStore()
        try keychain.set(service: KeychainStore.service, account: "Phone", value: "secret")
        let joiner = RecordingHotspotJoiner()
        var config = Config()
        config.hotspotSSID = "Phone"
        let failover = NetworkFailover(
            paths: home.paths,
            keychain: keychain,
            hotspotJoiner: joiner,
            wifiReader: reader,
            notifier: RecordingNotifier()
        ) { config }

        // Start an SSID lookup that will fail on cached `en0` and rediscover `en1`.
        let ssidTask = Task { await failover.currentSSID() }
        await fulfillment(of: [fallbackEntered], timeout: 5)

        // Startup hits the cache while `en0` is still cached.
        await failover.start()
        defer { failover.stop() }
        XCTAssertEqual(failover.wifiInterface, "en0")

        // In-flight lookup fails on `en0` and rediscovers `en1`.
        releaseFallback.value?.resume(returning: ShellResult(status: 10, stdout: "en0 is not a Wi-Fi interface.\n", stderr: ""))
        let ssid = await ssidTask.value

        XCTAssertEqual(ssid, "RediscoveredNet")
        XCTAssertEqual(reader.cachedInterface, "en1")
        XCTAssertEqual(failover.wifiInterface, "en1", "driver must accept rediscovered en1 after startup cache hit on en0")

        await failover.joinHotspot()
        XCTAssertEqual(joiner.calls, [.init(ssid: "Phone", password: "secret", interfaceName: "en1")])
    }

    /// If an older SSID lookup confirms `en0` while a newer startup discovery
    /// is pending, startup discovery must still replace `wifiInterface` with
    /// `en1` once it finishes with a newer generation.
    func testNewerStartupDiscoveryReplacesInterfaceFromOlderSSIDLookup() async throws {
        let home = TempHome()
        defer { home.destroy() }
        let ssidEntered = expectation(description: "older SSID lookup entered networksetup")
        let discoveryEntered = expectation(description: "newer startup discovery entered networksetup")
        let releaseSSID = Box<CheckedContinuation<ShellResult, Never>?>(nil)
        let releaseDiscovery = Box<CheckedContinuation<ShellResult, Never>?>(nil)
        let listCalls = Box(0)

        let reader = WiFiStatusReader(
            discoverInterface: { nil },
            readNativeSSID: { _ in .noInterface },
            runNetworksetup: { args in
                switch args {
                case ["-listallhardwareports"]:
                    let call = listCalls.modify { count -> Int in
                        count += 1
                        return count
                    }
                    if call == 1 {
                        return ShellResult(status: 0, stdout: "Hardware Port: Wi-Fi\nDevice: en0\n", stderr: "")
                    }
                    return await withCheckedContinuation { continuation in
                        releaseDiscovery.value = continuation
                        discoveryEntered.fulfill()
                    }
                case ["-getairportnetwork", "en0"]:
                    return await withCheckedContinuation { continuation in
                        releaseSSID.value = continuation
                        ssidEntered.fulfill()
                    }
                default:
                    XCTFail("Unexpected networksetup args: \(args)")
                    return ShellResult(status: 1, stdout: "", stderr: "")
                }
            }
        )
        let keychain = FakeKeychainStore()
        try keychain.set(service: KeychainStore.service, account: "Phone", value: "secret")
        let joiner = RecordingHotspotJoiner()
        var config = Config()
        config.hotspotSSID = "Phone"
        let failover = NetworkFailover(
            paths: home.paths,
            keychain: keychain,
            hotspotJoiner: joiner,
            wifiReader: reader,
            notifier: RecordingNotifier()
        ) { config }

        // Start older SSID lookup (gen 1) and pause it before it confirms en0.
        let ssidTask = Task { await failover.currentSSID() }
        await fulfillment(of: [ssidEntered], timeout: 5)

        // Clear the reader cache so startup discovery starts a newer discovery (gen 2).
        reader.invalidateCachedInterface()
        let startTask = Task { await failover.start() }
        await fulfillment(of: [discoveryEntered], timeout: 5)

        // Complete older SSID lookup first: confirms en0 at gen 1.
        releaseSSID.value?.resume(returning: ShellResult(status: 0, stdout: "Current Wi-Fi Network: OldNet\n", stderr: ""))
        let ssid = await ssidTask.value
        XCTAssertEqual(ssid, "OldNet")
        XCTAssertEqual(failover.wifiInterface, "en0")

        // Complete newer startup discovery: confirms en1 at gen 2.
        releaseDiscovery.value?.resume(returning: ShellResult(status: 0, stdout: "Hardware Port: Wi-Fi\nDevice: en1\n", stderr: ""))
        await startTask.value
        defer { failover.stop() }

        XCTAssertEqual(reader.cachedInterface, "en1")
        XCTAssertEqual(failover.wifiInterface, "en1", "newer startup discovery must replace older SSID interface")

        await failover.joinHotspot()
        XCTAssertEqual(joiner.calls, [.init(ssid: "Phone", password: "secret", interfaceName: "en1")])
    }

    // MARK: 2. PowerMonitor single snapshot

    func testPowerMonitorReadSnapshotPerformsSinglePowerSourcesPass() {
        var calls = 0
        let desc = batteryDescription(current: 64, max: 100, state: kIOPSBatteryPowerValue, charging: false, timeToEmpty: 152)

        let snap = PowerMonitor.readSnapshot(
            powerSources: {
                calls += 1
                return [desc]
            },
            hasBatteryService: {
                XCTFail("service should not be queried when internal battery entry is present")
                return true
            },
            externalPowerConnected: {
                XCTFail("charger should not be queried when internal battery entry is present")
                return false
            }
        )

        XCTAssertEqual(calls, 1)
        XCTAssertEqual(snap.battery, .percent(64))
        XCTAssertFalse(snap.charging)
        XCTAssertEqual(snap.timeRemaining, .untilEmpty(minutes: 152))
    }

    func testPowerMonitorReusesFreshSnapshotWithinWindowThenReadsFreshOnTick() {
        let now = Box(ContinuousClock.now)
        let snapshotCalls = Box(0)
        let nextSnap = Box(PowerSnapshot(battery: .percent(64), charging: false, timeRemaining: .untilEmpty(minutes: 152)))

        let monitor = PowerMonitor(
            snapshotReader: {
                snapshotCalls.modify { $0 += 1 }
                return nextSnap.value
            },
            recheckDelay: .seconds(3600),
            clock: { now.value }
        )

        monitor.refreshBattery()
        XCTAssertEqual(snapshotCalls.value, 1)
        XCTAssertEqual(monitor.battery, .percent(64))

        // Both immediate reads (openPopover + observePopoverPower) reuse the fresh snapshot.
        XCTAssertEqual(monitor.batteryTimeRemaining(), .untilEmpty(minutes: 152))
        now.value = now.value.advanced(by: .milliseconds(50))
        XCTAssertEqual(monitor.batteryTimeRemaining(), .untilEmpty(minutes: 152))
        XCTAssertEqual(snapshotCalls.value, 1, "reads within reuse window must reuse refreshBattery snapshot")

        // Advancing past the reuse window forces a fresh snapshot on the periodic tick.
        now.value = now.value.advanced(by: .seconds(10))
        nextSnap.value = PowerSnapshot(battery: .percent(62), charging: false, timeRemaining: .untilEmpty(minutes: 145))
        XCTAssertEqual(monitor.batteryTimeRemaining(), .untilEmpty(minutes: 145))
        XCTAssertEqual(snapshotCalls.value, 2)

        // Subsequent direct calls after expiry read fresh snapshots without mutating battery.
        nextSnap.value = PowerSnapshot(battery: .percent(61), charging: false, timeRemaining: .untilEmpty(minutes: 141))
        XCTAssertEqual(monitor.batteryTimeRemaining(), .untilEmpty(minutes: 141))
        XCTAssertEqual(snapshotCalls.value, 3)
    }

    func testBatteryTimeRemainingDoesNotMutateUnreadableMissCount() {
        let now = Box(ContinuousClock.now)
        let snapshotCalls = Box(0)
        let monitor = PowerMonitor(
            snapshotReader: {
                snapshotCalls.modify { $0 += 1 }
                return PowerSnapshot(battery: .unreadable(misses: 1), charging: false, timeRemaining: nil)
            },
            recheckDelay: .seconds(3600),
            clock: { now.value }
        )

        monitor.refreshBattery()
        XCTAssertEqual(monitor.battery, .unreadable(misses: 1))

        now.value = now.value.advanced(by: .seconds(10))
        XCTAssertNil(monitor.batteryTimeRemaining())
        XCTAssertEqual(snapshotCalls.value, 2)
        XCTAssertEqual(monitor.battery, .unreadable(misses: 1), "batteryTimeRemaining must never increment unreadable misses")
    }

    // MARK: 3. AppServices refresh consolidation, concurrency & task pruning

    func testOpenPopoverAndMenuRefreshEliminateDuplicateInstantRefreshAndPowerSnapshot() async {
        let home = TempHome()
        defer { home.destroy() }

        let snapshotCalls = Box(0)
        let wifiCalls = Box(0)
        let browserScanCalls = Box(0)

        let power = PowerMonitor(
            snapshotReader: {
                snapshotCalls.modify { $0 += 1 }
                return PowerSnapshot(battery: .percent(48), charging: false, timeRemaining: .untilEmpty(minutes: 152))
            },
            recheckDelay: .seconds(3600)
        )
        let wifiReader = WiFiStatusReader(
            readNativeSSID: { hint in
                wifiCalls.modify { $0 += 1 }
                return .ssid("Studio", interface: hint ?? "en0")
            },
            runNetworksetup: { _ in
                XCTFail("unexpected networksetup call")
                return ShellResult(status: 0, stdout: "", stderr: "")
            }
        )
        let services = AppServices(
            paths: home.paths,
            notifier: RecordingNotifier(),
            audio: FakeAudioControl(),
            processControl: FakeProcessControl(),
            locationPermission: LocationPermission(authorizationStatus: .authorizedAlways),
            power: power,
            wifiReader: wifiReader,
            browserScanner: { _ in
                browserScanCalls.modify { $0 += 1 }
                return (statuses: [], throttled: [])
            }
        )
        let source = LiveStatusSource(services: services)

        // Simulate StatusItemController.openPopover() after a battery change,
        // including observePopoverPower() waking once popoverShown turns true:
        // status.refreshInstant() -> readPopoverPower() -> status.refreshOnDemand()
        // -> queued observePopoverPower() -> readPopoverPower()
        let observerFired = expectation(description: "observePopoverPower ran")
        let observedRemaining = Box<BatteryTimeRemaining?>(nil)
        withObservationTracking {
            _ = source.batteryPercent
            _ = source.isCharging
            _ = source.thermalState
        } onChange: {
            Task { @MainActor in
                observedRemaining.value = source.batteryTimeRemaining()
                observerFired.fulfill()
            }
        }
        source.refreshInstant()
        let remaining = source.batteryTimeRemaining()
        await source.performRefreshOnDemand().value
        await fulfillment(of: [observerFired], timeout: 5)

        XCTAssertEqual(snapshotCalls.value, 1, "openPopover + observePopoverPower must execute only 1 IOKit snapshot (was 3)")
        XCTAssertEqual(remaining, .untilEmpty(minutes: 152))
        XCTAssertEqual(observedRemaining.value, .untilEmpty(minutes: 152))
        XCTAssertEqual(source.batteryPercent, 48)
        XCTAssertEqual(source.wifiSSID, "Studio")
        XCTAssertEqual(wifiCalls.value, 1)
        XCTAssertEqual(browserScanCalls.value, 1)

        // Simulate StatusItemController.refreshMenuStatus():
        // status.refreshInstant() -> status.refreshOnDemand()
        source.refreshInstant()
        await source.performRefreshOnDemand().value

        XCTAssertEqual(snapshotCalls.value, 2, "refreshMenuStatus must execute only 1 refreshInstant (was 2)")
        XCTAssertEqual(wifiCalls.value, 2)
        XCTAssertEqual(browserScanCalls.value, 2)

        // A standalone refreshInstant() without refreshOnDemand() expires on the next turn,
        // so a later standalone refreshOnDemand() still refreshes instant fields.
        source.refreshInstant()
        XCTAssertEqual(snapshotCalls.value, 3)
        await Task.yield()
        await Task.yield()
        await source.performRefreshOnDemand().value
        XCTAssertEqual(snapshotCalls.value, 4, "standalone refreshOnDemand on a later turn must run instant reads")
    }

    func testRefreshOnDemandRunsSSIDAndBrowserScanConcurrently() async {
        let home = TempHome()
        defer { home.destroy() }

        let ssidArrived = DispatchSemaphore(value: 0)
        let browserArrived = DispatchSemaphore(value: 0)
        let ssidSawBrowserConcurrently = Box(false)
        let browserSawSSIDConcurrently = Box(false)

        let wifiReader = WiFiStatusReader(
            readNativeSSID: { _ in
                ssidArrived.signal()
                let matched = browserArrived.wait(timeout: .now() + .seconds(2)) == .success
                ssidSawBrowserConcurrently.value = matched
                return .ssid("ConcurrentNet", interface: "en0")
            },
            runNetworksetup: { _ in ShellResult(status: 0, stdout: "", stderr: "") }
        )

        let chrome = BrowserStatus(bundleId: "com.google.Chrome", name: "Chrome", pid: 42, unthrottled: false)
        let throttled = ThrottledBrowser(bundleId: "com.google.Chrome", name: "Chrome")
        let services = AppServices(
            paths: home.paths,
            notifier: RecordingNotifier(),
            audio: FakeAudioControl(),
            processControl: FakeProcessControl(),
            locationPermission: LocationPermission(authorizationStatus: .authorizedAlways),
            power: PowerMonitor(snapshotReader: { PowerSnapshot(battery: .none, charging: false, timeRemaining: nil) }),
            wifiReader: wifiReader,
            browserScanner: { _ in
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    DispatchQueue.global(qos: .userInitiated).async {
                        browserArrived.signal()
                        let matched = ssidArrived.wait(timeout: .now() + .seconds(2)) == .success
                        browserSawSSIDConcurrently.value = matched
                        continuation.resume()
                    }
                }
                return (statuses: [chrome], throttled: [throttled])
            }
        )

        await services.refreshOnDemand(includeInstant: false)

        XCTAssertTrue(ssidSawBrowserConcurrently.value, "SSID lookup and browser scan must overlap via async let")
        XCTAssertTrue(browserSawSSIDConcurrently.value, "browser scan and SSID lookup must overlap via async let")
        XCTAssertEqual(services.status.wifiSSID, "ConcurrentNet")
        XCTAssertEqual(services.status.browsers, [chrome])
        XCTAssertEqual(services.status.throttledBrowsers, [throttled])
    }

    func testTaskDictionariesPruneAfterOneThousandEventsPreserveFIFOAndDeallocateCompletedTasks() async {
        let home = TempHome()
        defer { home.destroy() }

        let services = AppServices(
            paths: home.paths,
            notifier: RecordingNotifier(),
            audio: FakeAudioControl(),
            processControl: FakeProcessControl(),
            locationPermission: LocationPermission(authorizationStatus: .notDetermined),
            power: PowerMonitor(snapshotReader: { PowerSnapshot(battery: .none, charging: false, timeRemaining: nil) }),
            wifiReader: WiFiStatusReader(readNativeSSID: { _ in .ssid("Test", interface: "en0") }),
            browserScanner: { _ in ([], []) }
        )

        let eventCount = 1_000
        var lidOrder: [Int] = []
        lidOrder.reserveCapacity(eventCount)
        var lastLidTask: Task<Void, Never>?
        for i in 0..<eventCount {
            lastLidTask = services.enqueueLidTask {
                if i % 100 == 0 { await Task.yield() }
                lidOrder.append(i)
            }
        }
        await lastLidTask?.value

        XCTAssertEqual(lidOrder, Array(0..<eventCount), "lid tasks must preserve exact FIFO order")
        XCTAssertEqual(services.activeLidTaskCount, 0, "lidTasks must prune all completed tasks")
        XCTAssertFalse(services.hasLidTail, "lidTail must clear once queue drains")

        var floorOrder: [Int] = []
        floorOrder.reserveCapacity(eventCount)
        var lastFloorTask: Task<Void, Never>?
        for i in 0..<eventCount {
            lastFloorTask = services.enqueueFloorTask {
                if i % 100 == 0 { await Task.yield() }
                floorOrder.append(i)
            }
        }
        await lastFloorTask?.value

        XCTAssertEqual(floorOrder, Array(0..<eventCount), "floor tasks must preserve exact FIFO order")
        XCTAssertEqual(services.activeFloorTaskCount, 0, "floorTasks must prune all completed tasks")
        XCTAssertFalse(services.hasFloorTail, "floorTail must clear once queue drains")

        var browserCompleted = 0
        var browserHandles: [Task<Void, Never>] = []
        browserHandles.reserveCapacity(eventCount)
        for _ in 0..<eventCount {
            browserHandles.append(services.trackBrowserTask {
                browserCompleted += 1
            })
        }
        for handle in browserHandles { await handle.value }
        XCTAssertEqual(browserCompleted, eventCount)
        XCTAssertEqual(services.activeBrowserTaskCount, 0, "browserTasks must prune all completed tasks")

        // Verify completed predecessor task closures deallocate immediately once the next task starts.
        weak var weakProbe: DeallocationProbe?
        var releaseSecond: CheckedContinuation<Void, Never>?
        let secondStarted = expectation(description: "second task started")

        do {
            let probe = DeallocationProbe()
            weakProbe = probe
            services.enqueueLidTask {
                _ = probe
            }
        }
        let secondTask = services.enqueueLidTask {
            secondStarted.fulfill()
            await withCheckedContinuation { continuation in
                releaseSecond = continuation
            }
        }
        await fulfillment(of: [secondStarted], timeout: 5)
        await Task.yield()
        XCTAssertNil(weakProbe, "completed predecessor task must deallocate as soon as successor starts")
        releaseSecond?.resume()
        await secondTask.value
        XCTAssertEqual(services.activeLidTaskCount, 0)
        XCTAssertFalse(services.hasLidTail)

        // Verify cancellation clears in-flight dictionaries and cancels queued tasks.
        var lidCancelled = false
        var floorCancelled = false
        var browserCancelled = false
        let lidBlocked = expectation(description: "lid blocked")
        let floorBlocked = expectation(description: "floor blocked")
        let browserBlocked = expectation(description: "browser blocked")

        let lidTask = services.enqueueLidTask {
            lidBlocked.fulfill()
            try? await Task.sleep(for: .seconds(60))
            lidCancelled = Task.isCancelled
        }
        let floorTask = services.enqueueFloorTask {
            floorBlocked.fulfill()
            try? await Task.sleep(for: .seconds(60))
            floorCancelled = Task.isCancelled
        }
        let browserTask = services.trackBrowserTask {
            browserBlocked.fulfill()
            try? await Task.sleep(for: .seconds(60))
            browserCancelled = Task.isCancelled
        }

        await fulfillment(of: [lidBlocked, floorBlocked, browserBlocked], timeout: 5)
        XCTAssertEqual(services.activeLidTaskCount, 1)
        XCTAssertEqual(services.activeFloorTaskCount, 1)
        XCTAssertEqual(services.activeBrowserTaskCount, 1)

        services.cancelLidTasks()
        services.cancelFloorTasks()
        services.cancelBrowserTasks()

        XCTAssertEqual(services.activeLidTaskCount, 0)
        XCTAssertEqual(services.activeFloorTaskCount, 0)
        XCTAssertEqual(services.activeBrowserTaskCount, 0)
        XCTAssertFalse(services.hasLidTail)
        XCTAssertFalse(services.hasFloorTail)

        await lidTask.value
        await floorTask.value
        await browserTask.value
        XCTAssertTrue(lidCancelled)
        XCTAssertTrue(floorCancelled)
        XCTAssertTrue(browserCancelled)
    }

    // MARK: 4. @Observable equality guards

    func testNoOpRefreshTriggersZeroObservableInvalidations() async {
        let home = TempHome()
        defer { home.destroy() }

        let currentThermal = ProcessInfo.processInfo.thermalState
        let currentLid = LidObserver.readClamshellState() ?? false
        let chrome = BrowserStatus(bundleId: "com.google.Chrome", name: "Chrome", pid: 42, unthrottled: false)
        let throttled = ThrottledBrowser(bundleId: "com.google.Chrome", name: "Chrome")
        let snapshot = Box(PowerSnapshot(battery: .percent(72), charging: true, timeRemaining: .untilFull(minutes: 40)))

        let services = AppServices(
            paths: home.paths,
            notifier: RecordingNotifier(),
            audio: FakeAudioControl(),
            processControl: FakeProcessControl(),
            locationPermission: LocationPermission(authorizationStatus: .authorizedAlways),
            power: PowerMonitor(snapshotReader: { snapshot.value }),
            wifiReader: WiFiStatusReader(readNativeSSID: { _ in .ssid("SteadyNet", interface: "en0") }),
            browserScanner: { _ in ([chrome], [throttled]) }
        )
        let source = LiveStatusSource(services: services)

        // Prime initial values.
        services.status.lidClosed = currentLid
        services.status.lastGap = 15
        services.status.relaunchProblems = ["com.google.Chrome": "problem"]
        services.status.hotspotPasswordReport = HotspotPasswordReport(ssid: "Phone", problem: .missing)
        await services.refreshOnDemand()
        XCTAssertEqual(source.batteryPercent, 72)
        XCTAssertEqual(source.isCharging, true)
        XCTAssertEqual(source.thermalState, currentThermal)
        XCTAssertEqual(source.wifiSSID, "SteadyNet")
        XCTAssertEqual(source.throttledBrowsers, [throttled])

        // Observe every status property through LiveStatusSource and SystemStatus.
        let invalidations = Box(0)
        withObservationTracking {
            _ = source.lidClosed
            _ = source.batteryPercent
            _ = source.isCharging
            _ = source.thermalState
            _ = source.wifiSSID
            _ = source.lastGap
            _ = source.frozenCount
            _ = source.dockerPaused
            _ = source.throttledBrowsers
            _ = source.relaunchProblems
            _ = source.hotspotPasswordReport
            _ = services.status.browsers
        } onChange: {
            invalidations.modify { $0 += 1 }
        }

        // Run repeated no-op refreshes and equal property assignments.
        for _ in 0..<5 {
            services.refreshInstant()
            await services.refreshOnDemand()
            services.status.lidClosed = currentLid
            services.status.batteryPercent = 72
            services.status.isCharging = true
            services.status.thermalState = currentThermal
            services.status.wifiSSID = "SteadyNet"
            services.status.lastGap = 15
            services.status.frozenCount = 0
            services.status.dockerPaused = false
            services.status.browsers = [chrome]
            services.status.throttledBrowsers = [throttled]
            services.status.relaunchProblems = ["com.google.Chrome": "problem"]
            services.status.hotspotPasswordReport = HotspotPasswordReport(ssid: "Phone", problem: .missing)
        }

        XCTAssertEqual(invalidations.value, 0, "unchanged refreshes must trigger zero @Observable invalidations")

        // A real change must still trigger invalidation immediately.
        snapshot.value = PowerSnapshot(battery: .percent(71), charging: true, timeRemaining: .untilFull(minutes: 42))
        services.refreshInstant()
        XCTAssertEqual(invalidations.value, 1, "changed batteryPercent must still notify observers")
    }

    /// Synchronous Observation `onChange` callbacks fire during `willSet`
    /// inside `withMutation`. Reading the mutating property inside `onChange`
    /// must not trigger a Swift exclusivity trap.
    func testSynchronousObservationCallbackReadingMutatedPropertyDoesNotTrap() {
        let status = SystemStatus()
        status.batteryPercent = 80
        var observedDuringChange: Int?
        var callbackCount = 0

        withObservationTracking {
            _ = status.batteryPercent
        } onChange: {
            MainActor.assumeIsolated {
                callbackCount += 1
                observedDuringChange = status.batteryPercent
            }
        }

        status.batteryPercent = 79

        XCTAssertEqual(callbackCount, 1)
        XCTAssertEqual(observedDuringChange, 80, "willSet observer reads previous value without exclusivity crash")
        XCTAssertEqual(status.batteryPercent, 79)
    }
}
