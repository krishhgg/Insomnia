import XCTest
@testable import Insomnia

/// Section 6 of docs/spec.md, one call to FloorRules.evaluate at a time.
/// Cross the 211 valid pairs of standard 5% picker values with 104 battery
/// readings, four thermal states and all seven Boolean inputs (11,235,328 calls).
/// This includes histories the driver may never produce. It excludes off-step
/// config.json values, event ordering and any effects on the Mac.
final class FloorDecisionTests: XCTestCase {
    func testEveryStandardFloorDecision() {
        let readings = allReadings()
        var checked = 0
        for config in configurations() {
            for reading in readings {
                let expected = reading.requiredActions(config)
                for lowPowerSetByUs in [false, true] {
                    let actions = FloorRules.evaluate(
                        battery: reading.battery, isCharging: reading.charging, thermal: reading.thermal,
                        hot: reading.hot, lidClosed: reading.lidClosed, lowPowerSetByUs: lowPowerSetByUs,
                        config: config)
                    let required = lowPowerSetByUs ? expected.whenOwned : expected.whenUnowned
                    guard actions.count <= 1, actions.first == required else {
                        XCTFail("""
                            \(config.floorInputs)
                            battery=\(reading.battery), charging=\(reading.charging), thermal=\(PowerMonitor.name(reading.thermal))
                            hot=\(reading.hot), lidClosed=\(reading.lidClosed), lowPowerSetByUs=\(lowPowerSetByUs)
                            Expected \(required.map { [$0] } ?? []), got \(actions)
                            """)
                        return
                    }
                    checked += 1
                }
            }
        }
        XCTAssertEqual(checked, 211 * 104 * 4 * 128)
    }

    private var booleanTriples: [(Bool, Bool, Bool)] {
        let both = [false, true]
        return both.flatMap { a in both.flatMap { b in both.map { c in (a, b, c) } } }
    }

    private func configurations() -> [Config] {
        var result: [Config] = []
        var config = Config()
        for end in stride(from: 0, through: 95, by: 5) {
            for low in stride(from: 0, through: 100, by: 5) where end == 0 || end < low {
                config.endFloor = end
                config.lowPowerFloor = low
                for (thermalRules, hold, onClose) in booleanTriples {
                    config.thermalRules = thermalRules
                    config.thermalHoldUntilNominal = hold
                    config.lowPowerOnLidClose = onClose
                    result.append(config)
                }
            }
        }
        XCTAssertEqual(result.count, 211 * 8)
        return result
    }

    private func allReadings() -> [Reading] {
        let batteries = (0...100).map(BatteryStatus.percent)
            + [.none, .unreadable(misses: 1), .unreadable(misses: 2)]
        let states: [ProcessInfo.ThermalState] = [.nominal, .fair, .serious, .critical]
        var result: [Reading] = []
        for (charging, hot, lidClosed) in booleanTriples {
            for thermal in states {
                for battery in batteries {
                    result.append(Reading(battery: battery, charging: charging, thermal: thermal, hot: hot, lidClosed: lidClosed))
                }
            }
        }
        return result
    }

    private struct Reading {
        let battery: BatteryStatus
        let charging: Bool
        let thermal: ProcessInfo.ThermalState
        let hot: Bool
        let lidClosed: Bool

        // Collect the requests in section 6 independently. FloorRulesTests
        // specifies which reason wins when several apply at once.
        func requiredActions(_ config: Config) -> (whenUnowned: FloorRules.Action?, whenOwned: FloorRules.Action?) {
            var belowEndFloor = false
            var belowLowPowerFloor = false
            if case let .percent(level) = battery, !charging {
                belowEndFloor = level < config.endFloor
                belowLowPowerFloor = level < config.lowPowerFloor
            }
            let twoMisses = !charging && config.endFloor > 0 && battery == .unreadable(misses: 2)
            let critical = config.thermalRules && thermal == .critical

            // An end overrides all power requests, regardless of ownership.
            let end: EndReason? = switch (belowEndFloor, critical, twoMisses) {
            case (true, _, _): .batteryFloor
            case (_, true, _): .thermalCritical
            case (_, _, true): .batteryUnreadable
            default: nil
            }
            if let end { return (.endSession(end), .endSession(end)) }

            // Insomnia changes the mode only when ownership and need disagree.
            let holding = hot && config.thermalHoldUntilNominal && thermal == .fair
            let heat = config.thermalRules && (thermal == .serious || holding)
            let lid = config.lowPowerOnLidClose && lidClosed
            switch (heat, belowLowPowerFloor, lid) {
            case (true, _, _): return (.enableLowPower(.thermal), nil)
            case (_, true, _): return (.enableLowPower(.battery), nil)
            case (_, _, true): return (.enableLowPower(.lid), nil)
            default: return (nil, .disableLowPower)
            }
        }
    }
}
