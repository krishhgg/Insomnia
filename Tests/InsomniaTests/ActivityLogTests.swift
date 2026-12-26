import XCTest
@testable import Insomnia

@MainActor
final class ActivityLogTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private let noon = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date())!

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func session(_ id: String, _ state: AgentSession.State) -> AgentSession {
        AgentSession(id: id, tool: .claude, title: id, state: state, since: noon)
    }

    private func record(_ log: ActivityLog, _ sessions: [AgentSession], battery: Int = 90, closed: Bool = false, at seconds: TimeInterval) {
        log.record(sessions, battery: battery, charging: false, lidClosed: closed, outage: nil, now: noon + seconds)
    }

    func testTodayAddsUpWorkAndBatteryAndSurvivesARelaunch() {
        let log = ActivityLog(folder: folder, now: noon)
        for i in 0...6 {
            record(log, [session("a", .working), session("b", i < 3 ? .working : .idle)], battery: 90 - i, at: Double(i) * 10)
        }
        XCTAssertEqual(log.today.seconds, 60)
        XCTAssertEqual(log.today.battery, 6)
        XCTAssertEqual(log.today.entries.first { $0.title == "b" }?.seconds, 30)
        record(log, [session("a", .working)], battery: 84, at: 3600)
        XCTAssertEqual(log.today.seconds, 60, "a slept hour is not work")
        log.save()
        XCTAssertEqual(ActivityLog(folder: folder, now: noon).today, log.today)
        XCTAssertEqual(ActivityLog(folder: folder, now: noon + 86400).today.entries, [])
    }

    func testRecapAfterTheLidOpens() throws {
        let log = ActivityLog(folder: folder, now: noon)
        record(log, [session("a", .working)], battery: 84, closed: true, at: 0)
        record(log, [session("a", .working), session("c", .working)], battery: 80, closed: true, at: 30)
        XCTAssertNil(log.recap)
        record(log, [session("a", .idle), session("c", .needsYou)], battery: 71, at: 1400)
        let recap = try XCTUnwrap(log.recap)
        XCTAssertEqual(recap.finished, ["a"])
        XCTAssertEqual(recap.needsYou, ["c"])
        XCTAssertEqual(recap.batteryFrom, 84)
        XCTAssertEqual(recap.batteryTo, 71)
    }

    func testNoRecapForAShortCloseOrWithoutWork() {
        let log = ActivityLog(folder: folder, now: noon)
        record(log, [session("a", .working)], closed: true, at: 0)
        record(log, [session("a", .working)], at: 20)
        record(log, [session("a", .idle)], closed: true, at: 100)
        record(log, [session("a", .idle)], at: 900)
        XCTAssertNil(log.recap)
    }
}
