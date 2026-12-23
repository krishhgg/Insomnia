import Darwin
import Foundation
import XCTest
@testable import Insomnia

/// The app and the production copy of backstop.sh across restarts, with
/// fake devices and a temporary home: what the agent publishes is what the
/// next launch reads.
@MainActor
final class AgentModeExitInANewBootTests: XCTestCase {
    private var h: Harness!

    override func setUp() async throws { h = Harness() }
    override func tearDown() async throws { h.home.destroy(); h = nil }

    private func lidActions(_ m: SessionManager, sampler: BrightnessSampler) -> LidActions {
        m.config.muteOnLidClose = false
        m.config.freezeList = []
        m.config.freezeAllApps = false
        m.config.darkenDisplayOnLidClose = true
        let freezer = FakeFreezer(apps: [], processes: [], control: h.procs)
        return LidActions(manager: m, freezer: freezer, docker: DockerRule(freezer: freezer, probe: { true }), audio: h.audio, display: h.display, keyboard: h.keyboard, sampler: sampler)
    }

    private func follow(_ m: SessionManager) -> BrightnessSampler {
        let sampler = BrightnessSampler(display: h.display, keyboard: h.keyboard, idleSeconds: { 1 })
        sampler.follow(m)
        return sampler
    }

    private func logText() -> String {
        (try? String(contentsOf: h.home.paths.logFile, encoding: .utf8)) ?? ""
    }

    /// In boot A the app switches Low Power Mode on over a kept 0.8, and
    /// an open reads it at 0.4: the journal records that reading and the
    /// mode over the entry, in boot A. The Mac restarts, and in boot B the
    /// agent switches the mode off before the app launches. The app's
    /// first reading in boot B, 0.4 again while the panel comes back from
    /// the mode, is not taken as the user's level: the entry waits and
    /// nothing is sampled. The user's 0.6 then reads the same way, so a
    /// close and an open leave the panel at 0.6 and never write 0.4. A
    /// launch in boot C reads 0.6 and leaves it as set.
    func testAReadingAfterTheAgentSwitchedTheModeOffInANewBootWaitsForTheNextBoot() async throws {
        var seeded = RuntimeState()
        seeded.savedDisplayBrightness = 0.8
        seeded.displayRestoreRefused = true
        try h.store.saveState(seeded)
        h.clamshell.closed = false
        h.display.brightness = 0.4
        let first = h.makeManager(bootSession: "boot A")
        await first.start(duration: 3600)
        let on = await first.setLowPower(true)
        XCTAssertTrue(on)
        await lidActions(first, sampler: follow(first)).onOpen()
        let bootA = try XCTUnwrap(try h.store.loadState())
        XCTAssertTrue(bootA.lowPowerSetByUs)
        XCTAssertEqual(bootA.keptDisplayReadLit, 0.8)
        XCTAssertEqual(bootA.keptDisplayUnderLowPowerBoot, "boot A")

        let f = try ScriptFixture()
        defer { f.destroy() }
        try f.writeSession(endsAt: Date(timeIntervalSinceNow: -60))
        try f.writeState(try String(contentsOf: h.home.paths.stateFile, encoding: .utf8))
        let r = try f.run(f.backstop)
        XCTAssertEqual(r.status, 0, r.stderr + f.log())
        XCTAssertTrue(f.calls().contains("sudo -n \(f.fakePmset) -b lowpowermode 0"), "\(f.calls())")
        try Data(contentsOf: f.state).write(to: h.home.paths.stateFile)
        try FileManager.default.removeItem(at: h.home.paths.sessionFile)
        h.guardFake.lowPowerOn = false
        let published = try XCTUnwrap(try h.store.loadState())
        XCTAssertFalse(published.lowPowerSetByUs)
        XCTAssertEqual(published.keptDisplayUnderLowPowerBoot, f.bootUUID)

        let m = h.makeManager(bootSession: f.bootUUID)
        let sampler = follow(m)
        let actions = lidActions(m, sampler: sampler)
        await m.reconcile()

        let waiting = try XCTUnwrap(try h.store.loadState())
        XCTAssertEqual(waiting.savedDisplayBrightness, 0.8, "0.4 is not taken as the user's level")
        XCTAssertTrue(waiting.displayRestoreRefused)
        XCTAssertNil(sampler.last?.display, "nothing sampled")
        XCTAssertTrue(logText().contains("display brightness 0.8, kept after a refused restore, reads 0.4 after our low power mode was or may have been on over it since the Mac last started, which rescales it until some time after it goes off; that is not taken as a level set since"), logText())

        await m.start(duration: 3600)
        h.display.brightness = 0.6
        h.clamshell.closed = true
        await actions.onClose()
        h.clamshell.closed = false
        await actions.onOpen()

        XCTAssertFalse(h.display.sets.contains(0.4), "\(h.display.sets)")
        XCTAssertEqual(h.display.brightness, 0.6)
        XCTAssertEqual(try h.store.loadState()?.savedDisplayBrightness, 0.8)
        XCTAssertNil(sampler.last?.display)
        _ = await m.end(reason: .user)

        let later = h.makeManager(bootSession: "boot C")
        let laterSampler = follow(later)
        await later.reconcile()

        XCTAssertNil(try h.store.loadState()?.savedDisplayBrightness)
        XCTAssertEqual(laterSampler.last?.display, 0.6)
        XCTAssertFalse(h.display.sets.contains(0.4), "\(h.display.sets)")
        XCTAssertEqual(h.display.brightness, 0.6)
    }
    /// The same journal from boot A, and in boot B the agent switches the
    /// mode off, but the journal of its undo cannot be published: the
    /// file still claims the mode and the session. The record was given
    /// boot B before the mode went off, so the app reads the claim as its
    /// own mode on in this boot: the first reading, 0.4 while the panel
    /// comes back, is not taken as the user's level, and a close and an
    /// open never write it. A launch in boot C decides on the user's 0.6.
    func testAReadingAfterTheAgentSwitchedTheModeOffWaitsWhenItsJournalIsNotPublished() async throws {
        var seeded = RuntimeState()
        seeded.savedDisplayBrightness = 0.8
        seeded.displayRestoreRefused = true
        seeded.lowPowerSetByUs = true
        seeded.keptDisplayUnderLowPower = 0.8
        seeded.keptDisplayUnderLowPowerBoot = "boot A"
        seeded.keptDisplayReadLit = 0.8
        let f = try ScriptFixture()
        defer { f.destroy() }
        try Store.makeEncoder().encode(seeded).write(to: f.state)
        try f.writeSession(endsAt: Date(timeIntervalSinceNow: -60))
        try f.failMoves([("*/.state.json.backstop.*", "*")])

        let r = try f.run(f.backstop)

        XCTAssertNotEqual(r.status, 0)
        XCTAssertTrue(f.calls().contains("sudo -n \(f.fakePmset) -b lowpowermode 0"), "\(f.calls())")
        XCTAssertTrue(f.exists(f.session))
        let onDisk = try Store.makeDecoder().decode(RuntimeState.self, from: Data(contentsOf: f.state))
        XCTAssertTrue(onDisk.lowPowerSetByUs, "the undo's journal was not published")
        XCTAssertEqual(onDisk.keptDisplayUnderLowPowerBoot, f.bootUUID)
        try Data(contentsOf: f.state).write(to: h.home.paths.stateFile)
        // The session the agent kept, expired by the app's clock too.
        try h.store.saveSession(Session(startedAt: h.clock.now.addingTimeInterval(-7200), endsAt: h.clock.now.addingTimeInterval(-60)))
        h.guardFake.lowPowerOn = false
        h.clamshell.closed = false
        h.display.brightness = 0.4

        let m = h.makeManager(bootSession: f.bootUUID)
        let sampler = follow(m)
        let actions = lidActions(m, sampler: sampler)
        await m.reconcile()

        let waiting = try XCTUnwrap(try h.store.loadState())
        XCTAssertEqual(waiting.savedDisplayBrightness, 0.8, "0.4 is not taken as the user's level")
        XCTAssertTrue(waiting.displayRestoreRefused)
        XCTAssertFalse(waiting.lowPowerSetByUs)
        XCTAssertEqual(m.effectiveState.savedDisplayBrightness, 0.8)
        XCTAssertNil(sampler.last?.display, "nothing sampled")
        XCTAssertEqual(h.display.sets, [])

        await m.start(duration: 3600)
        h.display.brightness = 0.6
        h.clamshell.closed = true
        await actions.onClose()
        h.clamshell.closed = false
        await actions.onOpen()

        XCTAssertFalse(h.display.sets.contains(0.4), "\(h.display.sets)")
        XCTAssertEqual(h.display.brightness, 0.6)
        XCTAssertNil(sampler.last?.display)
        _ = await m.end(reason: .user)

        let later = h.makeManager(bootSession: "boot C")
        let laterSampler = follow(later)
        await later.reconcile()

        XCTAssertNil(try h.store.loadState()?.savedDisplayBrightness)
        XCTAssertEqual(laterSampler.last?.display, 0.6)
        XCTAssertFalse(h.display.sets.contains(0.4), "\(h.display.sets)")
        XCTAssertEqual(h.display.brightness, 0.6)
    }

    /// The same journal from boot A, and in boot B state.json refuses
    /// every change, so the agent cannot publish boot B before the mode
    /// goes off and leaves the mode on. The app launches with the claim
    /// from boot A and reads the mode on, so the switch-off is the mode's
    /// end in this boot: 0.4 is not taken as the user's level, and a close
    /// and an open never write it.
    func testAReadingWaitsWhenTheAgentLeftTheModeOnForWantOfAJournal() async throws {
        var seeded = RuntimeState()
        seeded.savedDisplayBrightness = 0.8
        seeded.displayRestoreRefused = true
        seeded.lowPowerSetByUs = true
        seeded.keptDisplayUnderLowPower = 0.8
        seeded.keptDisplayUnderLowPowerBoot = "boot A"
        seeded.keptDisplayReadLit = 0.8
        let original = try Store.makeEncoder().encode(seeded)
        let f = try ScriptFixture()
        defer {
            try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: f.state.path)
            f.destroy()
        }
        try original.write(to: f.state)
        try f.writeSession(endsAt: Date(timeIntervalSinceNow: -60))
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: f.state.path)

        let r = try f.run(f.backstop)
        try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: f.state.path)

        XCTAssertNotEqual(r.status, 0)
        XCTAssertFalse(f.calls().contains { $0.contains("lowpowermode") }, "\(f.calls())")
        XCTAssertEqual(try Data(contentsOf: f.state), original)
        try original.write(to: h.home.paths.stateFile)
        try h.store.saveSession(Session(startedAt: h.clock.now.addingTimeInterval(-7200), endsAt: h.clock.now.addingTimeInterval(-60)))
        h.guardFake.lowPowerOn = true
        h.clamshell.closed = false
        h.display.brightness = 0.4

        let m = h.makeManager(bootSession: f.bootUUID)
        let sampler = follow(m)
        let actions = lidActions(m, sampler: sampler)
        await m.reconcile()

        XCTAssertFalse(h.guardFake.lowPowerOn, "the app switches its mode off itself")
        let waiting = try XCTUnwrap(try h.store.loadState())
        XCTAssertEqual(waiting.savedDisplayBrightness, 0.8, "0.4 is not taken as the user's level")
        XCTAssertEqual(waiting.keptDisplayUnderLowPowerBoot, f.bootUUID)
        XCTAssertNil(sampler.last?.display, "nothing sampled")
        XCTAssertTrue(logText().contains("low power mode, journaled as ours before the Mac last started, reads on; it is switched off as ours in this boot"), logText())

        await m.start(duration: 3600)
        h.display.brightness = 0.6
        h.clamshell.closed = true
        await actions.onClose()
        h.clamshell.closed = false
        await actions.onOpen()

        XCTAssertFalse(h.display.sets.contains(0.4), "\(h.display.sets)")
        XCTAssertEqual(h.display.brightness, 0.6)
        XCTAssertNil(sampler.last?.display)
        _ = await m.end(reason: .user)
    }

    /// The same journal from boot A. In boot B the user or another tool
    /// switches Low Power Mode off a moment before the app launches: with
    /// no agent run before it, or after the agent could not publish this
    /// boot and so left the mode on. The app reads the mode off, which
    /// does not show the panel is back: 0.4 is not taken as the user's
    /// level, nothing is sampled, and a close and an open leave the
    /// user's 0.6 as set and never write 0.4. A launch in boot C decides
    /// on 0.6.
    private func checkARecentSwitchOffByHandIsNotTakenAsTheUsersLevel(failedPreparation: Bool) async throws {
        var seeded = RuntimeState()
        seeded.savedDisplayBrightness = 0.8
        seeded.displayRestoreRefused = true
        seeded.lowPowerSetByUs = true
        seeded.keptDisplayUnderLowPower = 0.8
        seeded.keptDisplayUnderLowPowerBoot = "boot A"
        seeded.keptDisplayReadLit = 0.8
        let original = try Store.makeEncoder().encode(seeded)
        let f = try ScriptFixture()
        defer {
            try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: f.state.path)
            f.destroy()
        }
        if failedPreparation {
            try original.write(to: f.state)
            try f.writeSession(endsAt: Date(timeIntervalSinceNow: -60))
            try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: f.state.path)
            let r = try f.run(f.backstop)
            try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: f.state.path)
            XCTAssertNotEqual(r.status, 0)
            XCTAssertFalse(f.calls().contains { $0.contains("lowpowermode") }, "\(f.calls())")
            XCTAssertEqual(try Data(contentsOf: f.state), original)
        }
        try original.write(to: h.home.paths.stateFile)
        try h.store.saveSession(Session(startedAt: h.clock.now.addingTimeInterval(-7200), endsAt: h.clock.now.addingTimeInterval(-60)))
        // Switched off by hand a moment ago: the panel is on its way back
        // to the user's 0.6.
        h.guardFake.lowPowerOn = false
        h.clamshell.closed = false
        h.display.brightness = 0.4

        let m = h.makeManager(bootSession: f.bootUUID)
        let sampler = follow(m)
        let actions = lidActions(m, sampler: sampler)
        await m.reconcile()

        let after = try XCTUnwrap(try h.store.loadState())
        XCTAssertEqual(after.savedDisplayBrightness, 0.8, "a mode off a moment ago does not show the panel is back")
        XCTAssertFalse(after.lowPowerSetByUs)
        XCTAssertEqual(after.keptDisplayUnderLowPowerBoot, f.bootUUID)
        XCTAssertNil(sampler.last?.display, "0.4 is not the user's sample")
        XCTAssertEqual(h.display.sets, [])
        XCTAssertTrue(logText().contains("low power mode, journaled as ours before the Mac last started, reads off; it may have gone off only a moment ago, with the panel still on its way back, so it is switched off as ours in this boot"), logText())

        await m.start(duration: 3600)
        h.display.brightness = 0.6
        h.clamshell.closed = true
        await actions.onClose()
        h.clamshell.closed = false
        await actions.onOpen()

        XCTAssertFalse(h.display.sets.contains(0.4), "the next close and open do not write over the user's 0.6: \(h.display.sets)")
        XCTAssertEqual(h.display.brightness, 0.6)
        XCTAssertNil(sampler.last?.display)
        _ = await m.end(reason: .user)

        let later = h.makeManager(bootSession: "boot C")
        let laterSampler = follow(later)
        await later.reconcile()

        XCTAssertNil(try h.store.loadState()?.savedDisplayBrightness)
        XCTAssertEqual(laterSampler.last?.display, 0.6)
        XCTAssertFalse(h.display.sets.contains(0.4), "\(h.display.sets)")
        XCTAssertEqual(h.display.brightness, 0.6)
    }

    func testARecentSwitchOffByHandWithNoAgentIsNotTakenAsTheUsersLevel() async throws {
        try await checkARecentSwitchOffByHandIsNotTakenAsTheUsersLevel(failedPreparation: false)
    }

    func testARecentSwitchOffByHandAfterAFailedAgentPreparationIsNotTakenAsTheUsersLevel() async throws {
        try await checkARecentSwitchOffByHandIsNotTakenAsTheUsersLevel(failedPreparation: true)
    }
}
