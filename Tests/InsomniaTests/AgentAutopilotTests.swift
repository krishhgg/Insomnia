import XCTest
@testable import Insomnia

/// The autopilot's rules, against a fake session and a fake clock.
@MainActor
final class AgentAutopilotTests: XCTestCase {
    @MainActor
    private final class FakeControl: AgentSessionControlling {
        var session: Session?
        var isEnding = false
        var workHoldsScreen = false
        var refuses = false
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        var calls: [String] = []

        func tryStart(duration: TimeInterval) async -> Bool {
            calls.append("start")
            guard !refuses else { return false }
            session = Session(startedAt: now, endsAt: now + duration)
            return true
        }

        func tryExtend(by extra: TimeInterval) async -> Bool {
            calls.append("extend")
            session?.endsAt += extra
            return true
        }

        func end(reason: EndReason) async -> EndOutcome {
            calls.append("end \(reason.rawValue)")
            session = nil
            return .restored
        }
    }

    private var control = FakeControl()
    private var working = 0
    private var enabled = true
    private var power = true

    private func makePilot(marker: URL? = nil) -> AgentAutopilot {
        AgentAutopilot(
            control: control, isEnabled: { self.enabled }, workingCount: { self.working }, refresh: {},
            powerAllows: { self.power }, clock: { self.control.now }, marker: marker)
    }

    private func pass(_ seconds: TimeInterval, _ pilot: AgentAutopilot) async {
        control.now += seconds
        await pilot.evaluate()
    }

    func testNothingStartsWithoutWork() async {
        await makePilot().evaluate()
        XCTAssertEqual(control.calls, [])
    }

    func testWorkHoldsAShortLeaseThatIsRenewed() async throws {
        let pilot = makePilot()
        working = 1
        await pilot.evaluate()
        XCTAssertEqual(control.calls, ["start"])
        XCTAssertTrue(pilot.ownsSession)
        for _ in 0..<600 {
            await pass(30, pilot)
            let left = try XCTUnwrap(control.session).remaining(at: control.now)
            XCTAssertGreaterThan(left, 14 * 60)
            XCTAssertLessThanOrEqual(left, AgentAutopilot.lease)
        }
    }

    func testTheSessionEndsAMinuteAfterTheLastWork() async {
        let pilot = makePilot()
        working = 1
        await pilot.evaluate()
        working = 0
        await pilot.evaluate()
        await pass(30, pilot)
        working = 1
        await pass(5, pilot)
        working = 0
        await pilot.evaluate()
        await pass(59, pilot)
        XCTAssertNotNil(control.session, "new work restarts the grace")
        await pass(2, pilot)
        XCTAssertEqual(control.calls, ["start", "end agentsDone"])
    }

    func testAnEndByTheUserHoldsUntilTheWorkStops() async {
        let pilot = makePilot()
        working = 1
        await pilot.evaluate()
        control.session = nil
        for _ in 0..<5 { await pass(30, pilot) }
        XCTAssertEqual(control.calls, ["start"])
        working = 0
        await pilot.evaluate()
        working = 1
        await pilot.evaluate()
        XCTAssertEqual(control.calls, ["start", "start"])
    }

    func testSwitchingOffEndsOurSessionAndOnAgainStarts() async {
        let pilot = makePilot()
        working = 1
        await pilot.evaluate()
        enabled = false
        await pilot.evaluate()
        XCTAssertEqual(control.calls, ["start", "end agentsDone"])
        enabled = true
        await pilot.evaluate()
        XCTAssertNotNil(control.session)
    }

    func testAManualSessionIsOnlyTakenOverAsItRunsOut() async {
        let pilot = makePilot()
        control.session = Session(startedAt: control.now, endsAt: control.now + 3600)
        await pilot.evaluate()
        await pass(600, pilot)
        working = 1
        await pass(600, pilot)
        XCTAssertEqual(control.calls, [])
        XCTAssertFalse(pilot.ownsSession)
        await pass(2000, pilot)
        XCTAssertEqual(control.calls, ["extend"])
        XCTAssertTrue(pilot.ownsSession)
    }

    func testNoStartBelowTheFloorAndARefusalIsNotRepeated() async {
        working = 1
        power = false
        let pilot = makePilot()
        await pilot.evaluate()
        XCTAssertEqual(control.calls, [])
        power = true
        control.refuses = true
        for _ in 0..<4 { await pass(30, pilot) }
        XCTAssertEqual(control.calls, ["start"])
    }

    func testARelaunchKnowsItsSession() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let marker = folder.appendingPathComponent("agent-session")
        working = 1
        await makePilot(marker: marker).evaluate()
        XCTAssertTrue(makePilot(marker: marker).ownsSession)
    }

    func testTheScreenIsHeldForWorkWithTheLidOpenOnly() async {
        let pilot = makePilot()
        var lidOpen = true
        pilot.wantsScreen = { lidOpen }
        working = 1
        await pilot.evaluate()
        XCTAssertTrue(control.workHoldsScreen)
        lidOpen = false
        pilot.syncScreen()
        XCTAssertFalse(control.workHoldsScreen)
        lidOpen = true
        working = 0
        pilot.syncScreen()
        XCTAssertFalse(control.workHoldsScreen)
    }
}
