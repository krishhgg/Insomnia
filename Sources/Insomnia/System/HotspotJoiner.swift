import CoreWLAN
import Foundation

protocol HotspotJoining: Sendable {
    /// Returns false when no SSID-filtered scan finds a matching network:
    /// one for the SSID as given, then one per other spelling of its
    /// apostrophes (`HotspotSSID.scanCandidates`).
    func join(ssid: String, password: String, interfaceName: String) async throws -> Bool

    /// Notifies the joiner of the currently configured hotspot SSID so any
    /// cached spelling for a previous SSID is cleared even when a join skips
    /// scanning (for example, no saved password or a cleared SSID).
    func syncConfiguredSSID(_ ssid: String)

    /// Starts a join task synchronously so implementations can capture cache
    /// state at handoff time before background work begins.
    func startJoin(ssid: String, password: String, interfaceName: String) -> Task<Bool, any Error>
}

extension HotspotJoining {
    func syncConfiguredSSID(_ ssid: String) {}

    func startJoin(ssid: String, password: String, interfaceName: String) -> Task<Bool, any Error> {
        Task.detached(priority: Task.currentPriority) {
            try await self.join(ssid: ssid, password: password, interfaceName: interfaceName)
        }
    }
}

enum HotspotJoinError: Error, LocalizedError {
    case missingInterface(String)

    var errorDescription: String? {
        switch self {
        case let .missingInterface(name):
            return "CoreWLAN could not open Wi-Fi interface \(name)"
        }
    }
}

/// Propagates Swift task cancellation into synchronous work running on a
/// `DispatchQueue`, where `Task.isCancelled` is always `false`.
private final class HotspotCancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool { lock.withLock { cancelled } }

    func cancel() {
        lock.withLock { cancelled = true }
    }
}

/// Runs blocking CoreWLAN scans and joins one at a time on a dedicated serial
/// thread off Swift's cooperative pool, mirroring `KeychainQueue`.
/// `scanForNetworks(withSSID:)` blocks 1.5–4 s per candidate and
/// `associate(to:password:)` blocks 2–10 s; keeping them on a dedicated
/// dispatch queue prevents hotspot failover from starving cooperative threads.
final class HotspotQueue: @unchecked Sendable {
    static let shared = HotspotQueue()

    private let queue: DispatchQueue
    private let specificKey = DispatchSpecificKey<UInt8>()

    init(label: String = "com.kgarg.insomnia.hotspot-join") {
        self.queue = DispatchQueue(label: label)
        self.queue.setSpecific(key: specificKey, value: 1)
    }

    /// True when called synchronously on this queue's thread.
    var isCurrentQueue: Bool {
        DispatchQueue.getSpecific(key: specificKey) != nil
    }

    func run<T: Sendable>(
        _ body: @escaping @Sendable (_ isCancelled: @escaping @Sendable () -> Bool) throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        let flag = HotspotCancellationFlag()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    guard !flag.isCancelled else {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    continuation.resume(with: Result(catching: { try body { flag.isCancelled } }))
                }
            }
        } onCancel: {
            flag.cancel()
        }
    }
}

/// Remembers the last SSID spelling that matched an SSID-filtered scan for the
/// currently configured hotspot SSID. The first attempt for a configured SSID
/// tries `HotspotSSID.scanCandidates(ssid)` in configured-SSID-first order;
/// later retries and outages try the known-working spelling first while still
/// falling back through the remaining candidates. Matching another candidate
/// updates the cache, and changing the configured SSID clears it.
final class HotspotSpellingCache: @unchecked Sendable {
    static let shared = HotspotSpellingCache()

    private let lock = NSLock()
    private var activeConfiguredSSID: String?
    private var cached: (configuredSSID: String, matchedSSID: String)?
    private var generation: UInt64 = 0

    init() {}

    /// Clears any cached spelling and advances the generation when the
    /// configured SSID changes (compared by exact UTF-8 bytes, matching
    /// CoreWLAN's directed scan semantics).
    func syncConfiguredSSID(_ configuredSSID: String) {
        lock.withLock {
            if let active = activeConfiguredSSID, active.utf8.elementsEqual(configuredSSID.utf8) {
                return
            }
            activeConfiguredSSID = configuredSSID
            cached = nil
            generation &+= 1
        }
    }

    /// Captures the cache generation for an upcoming join of `configuredSSID`.
    /// Updates `activeConfiguredSSID` when no SSID is active yet or when a
    /// caller switches SSIDs directly without a prior `syncConfiguredSSID`.
    func captureGeneration(for configuredSSID: String) -> UInt64 {
        lock.withLock {
            if let active = activeConfiguredSSID {
                if !active.utf8.elementsEqual(configuredSSID.utf8) {
                    activeConfiguredSSID = configuredSSID
                    cached = nil
                    generation &+= 1
                }
            } else {
                activeConfiguredSSID = configuredSSID
            }
            return generation
        }
    }

    /// Read-only candidate spellings to try for `configuredSSID`, in scan order.
    /// Never mutates `activeConfiguredSSID` or `generation`, so a queued or
    /// stale join cannot overwrite a newer configured SSID.
    func candidates(for configuredSSID: String) -> [String] {
        let base = HotspotSSID.scanCandidates(configuredSSID)
        let preferred: String? = lock.withLock {
            guard let active = activeConfiguredSSID,
                  active.utf8.elementsEqual(configuredSSID.utf8),
                  let entry = cached,
                  entry.configuredSSID.utf8.elementsEqual(configuredSSID.utf8) else {
                return nil
            }
            return entry.matchedSSID
        }
        guard let preferred,
              let index = base.firstIndex(where: { $0.utf8.elementsEqual(preferred.utf8) }),
              index > 0 else {
            return base
        }
        var ordered = base
        let promoted = ordered.remove(at: index)
        ordered.insert(promoted, at: 0)
        return ordered
    }

    func recordMatch(configuredSSID: String, matchedSSID: String, generation expectedGeneration: UInt64) {
        lock.withLock {
            guard generation == expectedGeneration,
                  let active = activeConfiguredSSID,
                  active.utf8.elementsEqual(configuredSSID.utf8) else {
                return
            }
            cached = (configuredSSID: configuredSSID, matchedSSID: matchedSSID)
        }
    }
}

/// Synchronous CoreWLAN operations for a single opened interface, confined to
/// `HotspotQueue`. Accepting a non-optional `Data` SSID makes unfiltered scans
/// (`withSSID: nil`, disallowed by spec section 7) impossible, and returning an
/// associate closure keeps `CWInterface` and `CWNetwork` on the serial queue.
struct HotspotInterfaceSession {
    typealias Associate = (_ password: String) throws -> Void

    let scan: (_ ssidData: Data) throws -> Associate?
}

struct CoreWLANHotspotJoiner: HotspotJoining {
    typealias InterfaceOpener = @Sendable (_ interfaceName: String) throws -> HotspotInterfaceSession

    private let queue: HotspotQueue
    private let spellingCache: HotspotSpellingCache
    private let openInterface: InterfaceOpener

    init() {
        self.queue = .shared
        self.spellingCache = .shared
        self.openInterface = Self.openLiveInterface
    }

    init(
        queue: HotspotQueue = HotspotQueue(),
        spellingCache: HotspotSpellingCache = HotspotSpellingCache(),
        openInterface: @escaping InterfaceOpener
    ) {
        self.queue = queue
        self.spellingCache = spellingCache
        self.openInterface = openInterface
    }

    func syncConfiguredSSID(_ ssid: String) {
        spellingCache.syncConfiguredSSID(ssid)
    }

    func startJoin(ssid: String, password: String, interfaceName: String) -> Task<Bool, any Error> {
        let generation = spellingCache.captureGeneration(for: ssid)
        return Task.detached(priority: Task.currentPriority) {
            try await self.runJoin(
                ssid: ssid,
                password: password,
                interfaceName: interfaceName,
                generation: generation
            )
        }
    }

    func join(ssid: String, password: String, interfaceName: String) async throws -> Bool {
        try Task.checkCancellation()
        let generation = spellingCache.captureGeneration(for: ssid)
        return try await runJoin(
            ssid: ssid,
            password: password,
            interfaceName: interfaceName,
            generation: generation
        )
    }

    private func runJoin(
        ssid: String,
        password: String,
        interfaceName: String,
        generation: UInt64
    ) async throws -> Bool {
        try Task.checkCancellation()
        let cache = spellingCache
        let openInterface = self.openInterface
        return try await queue.run { isCancelled in
            if isCancelled() { throw CancellationError() }
            let session = try openInterface(interfaceName)
            let candidates = cache.candidates(for: ssid)

            var matched: (name: String, associate: HotspotInterfaceSession.Associate)?
            for candidate in candidates {
                if isCancelled() { throw CancellationError() }
                if let associate = try session.scan(Data(candidate.utf8)) {
                    matched = (candidate, associate)
                    break
                }
            }

            if isCancelled() { throw CancellationError() }
            guard let matched else { return false }

            cache.recordMatch(configuredSSID: ssid, matchedSSID: matched.name, generation: generation)
            if !matched.name.utf8.elementsEqual(ssid.utf8) {
                Log.info("hotspot \(ssid) found as \(matched.name), its apostrophe swapped")
            }
            if isCancelled() { throw CancellationError() }
            try matched.associate(password)
            return true
        }
    }

    private static func openLiveInterface(named interfaceName: String) throws -> HotspotInterfaceSession {
        guard let interface = CWWiFiClient.shared().interface(withName: interfaceName) else {
            throw HotspotJoinError.missingInterface(interfaceName)
        }
        // macOS may require Location Services permission for SSID visibility.
        // Keep each scan SSID-filtered: association works with the returned
        // CWNetwork even when its `ssid` property is redacted.
        return HotspotInterfaceSession { ssidData in
            guard let network = try interface.scanForNetworks(withSSID: ssidData).first else {
                return nil
            }
            return { password in
                try interface.associate(to: network, password: password)
            }
        }
    }

    /// Names of the networks this Mac remembers, in auto-join order: the
    /// hotspot names Settings suggests. A name macOS hides without Location
    /// Services access is left out, so the list can be empty.
    static func rememberedNetworks() -> [String] {
        let profiles = CWWiFiClient.shared().interface()?.configuration()?.networkProfiles.array ?? []
        return profiles.compactMap { ($0 as? CWNetworkProfile)?.ssid }
    }
}
