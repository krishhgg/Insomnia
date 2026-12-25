import XCTest
@testable import Insomnia

/// The scan of a join takes seconds. What Wi-Fi is attached to when it ends
/// decides whether the join goes on.
final class HotspotJoinerTests: XCTestCase {
    private let dead = AttachedNetwork(ssid: "Dead")
    private let picked = AttachedNetwork(ssid: "Picked")

    /// What was associated, or nil when no association was made.
    private func associated(
        replacing: AttachedNetwork?,
        attachedAfterScan: AttachedNetwork?,
        found: String? = "Phone"
    ) throws -> String? {
        var scanned = false
        var result: String?
        let joined = try CoreWLANHotspotJoiner.attempt(
            replacing: replacing,
            attachedNetwork: {
                XCTAssertTrue(scanned, "asked before the scan ended")
                return attachedAfterScan
            },
            scan: { scanned = true; return found },
            associate: { (name: String) in result = name }
        )
        XCTAssertEqual(joined, result != nil)
        return result
    }

    func testJoinsWhenWiFiIsNotAttached() throws {
        XCTAssertEqual(try associated(replacing: nil, attachedAfterScan: nil), "Phone")
    }

    func testNoHotspotFoundJoinsNothing() throws {
        XCTAssertNil(try associated(replacing: nil, attachedAfterScan: nil, found: nil))
    }

    func testANetworkAttachedDuringTheScanIsNotReplaced() {
        for hidden in [picked, AttachedNetwork(ssid: nil)] {
            XCTAssertThrowsError(try associated(replacing: nil, attachedAfterScan: hidden)) {
                XCTAssertEqual($0 as? HotspotJoinError, .attachedToNetwork)
            }
        }
    }

    func testOnlyTheNetworkTheCallerNamedIsReplaced() {
        XCTAssertEqual(try associated(replacing: dead, attachedAfterScan: dead), "Phone")
        XCTAssertThrowsError(try associated(replacing: dead, attachedAfterScan: picked)) {
            XCTAssertEqual($0 as? HotspotJoinError, .attachedToNetwork)
        }
    }
}
