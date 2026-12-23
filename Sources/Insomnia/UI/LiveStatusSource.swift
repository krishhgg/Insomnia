import Foundation
import Observation

/// Adapts the live system integration layer to the UI-facing status protocol.
@MainActor
@Observable
final class LiveStatusSource: StatusSource {
    @ObservationIgnored private let services: AppServices
    @ObservationIgnored private var instantRefreshGeneration: UInt64 = 0
    @ObservationIgnored private var pendingInstantRefreshGeneration: UInt64?

    init(services: AppServices) {
        self.services = services
    }

    var lidClosed: Bool { services.status.lidClosed }
    var batteryPercent: Int? { services.status.batteryPercent }
    var isCharging: Bool { services.status.isCharging }
    var thermalState: ProcessInfo.ThermalState { services.status.thermalState }
    var wifiSSID: String? { services.status.wifiSSID }
    var lastGap: TimeInterval? { services.status.lastGap }
    var frozenCount: Int { services.status.frozenCount }
    var dockerPaused: Bool { services.status.dockerPaused }
    var throttledBrowsers: [ThrottledBrowser] { services.status.throttledBrowsers }
    var relaunchProblems: [String] {
        services.status.relaunchProblems.sorted { $0.key < $1.key }.map(\.value)
    }
    var hotspotPasswordReport: HotspotPasswordReport? { services.status.hotspotPasswordReport }
    var locationPermission: LocationPermission { services.locationPermission }

    func refreshOnDemand() {
        _ = performRefreshOnDemand()
    }

    @discardableResult
    func performRefreshOnDemand() -> Task<Void, Never> {
        let includeInstant = pendingInstantRefreshGeneration == nil
        pendingInstantRefreshGeneration = nil
        return Task { @MainActor [services] in
            await services.refreshOnDemand(includeInstant: includeInstant)
        }
    }

    func refreshInstant() {
        services.refreshInstant()
        instantRefreshGeneration &+= 1
        let generation = instantRefreshGeneration
        pendingInstantRefreshGeneration = generation
        // Expire after the current main-actor turn so a later standalone
        // refreshOnDemand() still refreshes instant fields.
        Task { @MainActor [weak self] in
            guard let self, self.pendingInstantRefreshGeneration == generation else { return }
            self.pendingInstantRefreshGeneration = nil
        }
    }

    func instantWatts() -> Double? {
        services.instantWatts()
    }

    func batteryTimeRemaining() -> BatteryTimeRemaining? {
        services.batteryTimeRemaining()
    }

    func instantThermalState() -> ProcessInfo.ThermalState {
        ProcessInfo.processInfo.thermalState
    }

    func relaunchUnthrottled(_ browser: ThrottledBrowser) {
        Task { @MainActor [services] in
            await services.relaunchUnthrottled(browser)
        }
    }
}
