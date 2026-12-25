import CoreWLAN
import Foundation

/// A network Wi-Fi is attached to. `ssid` is nil when macOS hides the name,
/// without Location Services access; two hidden names compare equal.
struct AttachedNetwork: Equatable, Sendable {
    let ssid: String?
}

protocol HotspotJoining: Sendable {
    /// The network Wi-Fi is attached to, with or without an address yet.
    func attachedNetwork(interfaceName: String) async -> AttachedNetwork?

    /// Returns false when no SSID-filtered scan finds a matching network:
    /// one for the SSID as given, then one per other spelling of its
    /// apostrophes (`HotspotSSID.scanCandidates`). Throws
    /// `HotspotJoinError.attachedToNetwork` rather than move Wi-Fi off any
    /// network but `replacing`.
    func join(ssid: String, password: String, interfaceName: String, replacing: AttachedNetwork?) async throws -> Bool
}

enum HotspotJoinError: Error, LocalizedError, Equatable {
    case missingInterface(String)
    case attachedToNetwork

    var errorDescription: String? {
        switch self {
        case let .missingInterface(name):
            return "CoreWLAN could not open Wi-Fi interface \(name)"
        case .attachedToNetwork:
            return "Wi-Fi attached to another network during the scan"
        }
    }
}

struct CoreWLANHotspotJoiner: HotspotJoining {
    func attachedNetwork(interfaceName: String) async -> AttachedNetwork? {
        CWWiFiClient.shared().interface(withName: interfaceName).flatMap(Self.attachedNetwork(of:))
    }

    /// The interface mode needs no permission: it is `.station` from the
    /// moment Wi-Fi attaches to a network, before it has an address.
    private static func attachedNetwork(of interface: CWInterface) -> AttachedNetwork? {
        interface.interfaceMode() == .station ? AttachedNetwork(ssid: interface.ssid()) : nil
    }

    func join(ssid: String, password: String, interfaceName: String, replacing: AttachedNetwork?) async throws -> Bool {
        guard let interface = CWWiFiClient.shared().interface(withName: interfaceName) else {
            throw HotspotJoinError.missingInterface(interfaceName)
        }
        // macOS may require Location Services permission for SSID visibility.
        // Keep each scan SSID-filtered: association works with the returned
        // CWNetwork even when its `ssid` property is redacted.
        return try Self.attempt(
            replacing: replacing,
            attachedNetwork: { Self.attachedNetwork(of: interface) },
            scan: {
                try HotspotSSID.firstFound(ssid) { name in
                    try interface.scanForNetworks(withSSID: Data(name.utf8)).first
                }
            },
            associate: { found in
                if found.name != ssid {
                    Log.info("hotspot \(ssid) found as \(found.name), its apostrophe swapped")
                }
                try interface.associate(to: found.network, password: password)
            }
        )
    }

    /// One join, in order. The scan takes seconds: the user or macOS may
    /// join a network meanwhile, and `associate` would take the Mac off it.
    static func attempt<Found>(
        replacing: AttachedNetwork?,
        attachedNetwork: () -> AttachedNetwork?,
        scan: () throws -> Found?,
        associate: (Found) throws -> Void
    ) throws -> Bool {
        guard let found = try scan() else { return false }
        if let attached = attachedNetwork(), attached != replacing { throw HotspotJoinError.attachedToNetwork }
        try associate(found)
        return true
    }

    /// Names of the networks this Mac remembers, in auto-join order: the
    /// hotspot names Settings suggests. A name macOS hides without Location
    /// Services access is left out, so the list can be empty.
    static func rememberedNetworks() -> [String] {
        let profiles = CWWiFiClient.shared().interface()?.configuration()?.networkProfiles.array ?? []
        return profiles.compactMap { ($0 as? CWNetworkProfile)?.ssid }
    }
}
