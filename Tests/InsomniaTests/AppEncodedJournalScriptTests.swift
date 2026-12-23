import Darwin
import Foundation
import XCTest
@testable import Insomnia

private let backslash = scriptTestBackslash

/// Journals the app writes itself, through LidActions and the Store, over
/// an output device whose name or UID holds a backslash with "u0041" after
/// it. The app's encoder writes that backslash as \\, so the text holds
/// "\\u0041": a string with a backslash in it, not a \u escape. The
/// scripts read it as the app does and undo the rest of the journal, and
/// the app then restores the device.
@MainActor
final class AppEncodedJournalScriptTests: XCTestCase {
    private static let escapedName = "Headset \(backslash)u0041"
    private static let escapedUID = "Device-\(backslash)u0041"

    /// The journal the app writes as the lid closes with muting on, with
    /// sleep, Low Power Mode and a frozen process journaled beside it,
    /// and, with `record`, a kept display entry and its records from boot
    /// A. `legacy` drops the save ID, as builds before it wrote the entry.
    private func appJournal(uid: String, name: String, record: Bool, legacy: Bool, boot: String) async throws -> Data {
        let h = Harness()
        defer { h.home.destroy() }
        h.audio.connect(uid, name: name, volume: 0.6)
        let m = h.makeManager(bootSession: boot)
        m.config.muteOnLidClose = true
        m.config.darkenDisplayOnLidClose = false
        m.config.freezeList = []
        m.config.freezeAllApps = false
        await m.start(duration: 3600)
        let freezer = FakeFreezer(apps: [], processes: [], control: h.procs)
        let actions = LidActions(manager: m, freezer: freezer, docker: DockerRule(freezer: freezer, probe: { true }), audio: h.audio, display: h.display, keyboard: h.keyboard)
        await actions.onClose()
        XCTAssertEqual(h.audio.mutes, 1)
        var s = try XCTUnwrap(try h.store.loadState())
        XCTAssertEqual(s.savedAudioOutputs.map(\.deviceUID), [uid])
        XCTAssertEqual(s.savedAudioOutputs.map(\.name), [name])
        if legacy {
            s.savedAudioOutputs = s.savedAudioOutputs.map { SavedAudioOutput(deviceUID: $0.deviceUID, name: $0.name, volume: $0.volume, muted: $0.muted, saveID: nil) }
        }
        s.sleepDisabledByUs = true
        s.lowPowerSetByUs = true
        s.frozenProcesses = [FrozenProcess(pid: 4242, identity: ProcessIdentity(startedAt: 1_789_388_423, startedAtMicros: 17, bootSession: boot))]
        if record {
            s.savedDisplayBrightness = 0.8
            s.displayRestoreRefused = true
            s.keptDisplayUnderLowPower = 0.8
            s.keptDisplayUnderLowPowerBoot = "boot A"
            s.keptDisplayReadLit = 0.8
        }
        try h.store.saveState(s)
        let data = try Data(contentsOf: h.home.paths.stateFile)
        XCTAssertEqual(try Store.makeDecoder().decode(RuntimeState.self, from: data), s)
        return data
    }

    private static func variants() -> [(label: String, uid: String, name: String)] {
        [("name", "Device-A", escapedName), ("uid", escapedUID, "Headset A"), ("plain", "Device-A", "Headset A")]
    }

    private struct ScriptOutcome: Sendable {
        let label: String
        let status: Int32
        let stdout: String
        let stderr: String
        let calls: [String]
        let fakePmset: String
        let bootUUID: String
        let log: String
        let sessionExists: Bool
        let appExists: Bool
        let plistExists: Bool
        let sudoersExists: Bool
        let stateData: Data
    }

    /// Sleep, Low Power Mode and the frozen process are undone, the session
    /// goes, and the saved output stays in the journal as the app wrote it.
    private func checkUndone(_ o: ScriptOutcome, before: Data) throws {
        XCTAssertFalse(o.calls.contains("codesign BAD-REQUIREMENT"), "\(o.label): \(o.calls)")
        XCTAssertTrue(o.calls.contains("sudo -n \(o.fakePmset) -a disablesleep 0"), "\(o.label): \(o.calls)")
        XCTAssertTrue(o.calls.contains("sudo -n \(o.fakePmset) -b lowpowermode 0"), "\(o.label): \(o.calls)")
        XCTAssertTrue(o.calls.contains { $0.hasPrefix("Insomnia --resume-frozen") && $0.contains("4242 1789388423 17") }, "\(o.label): \(o.calls)")
        XCTAssertFalse(o.log.contains("malformed"), "\(o.label): \(o.log)")
        let wrote = try Store.makeDecoder().decode(RuntimeState.self, from: before)
        let after = try Store.makeDecoder().decode(RuntimeState.self, from: o.stateData)
        XCTAssertFalse(after.sleepDisabledByUs, o.label)
        XCTAssertFalse(after.lowPowerSetByUs, o.label)
        XCTAssertEqual(after.frozenProcesses, [], o.label)
        XCTAssertEqual(after.savedAudioOutputs, wrote.savedAudioOutputs, o.label)
        XCTAssertEqual(after.keptDisplayUnderLowPowerBoot, wrote.keptDisplayUnderLowPower == nil ? nil : o.bootUUID, o.label)
    }

    /// The agent on an expired session: the same outcome for each name or
    /// UID as for a plain one, with or without a kept display record, in
    /// the current entry form and the legacy one. The app then restores
    /// the device from the journal the agent published.
    func testAnEscapedNameOrUIDDoesNotStopTheAgentAndTheAppRestoresIt() async throws {
        struct Case: Sendable {
            let label: String
            let uid: String
            let name: String
            let before: Data
        }
        // Build journals sequentially on @MainActor (Harness uses TempHome/setenv).
        var cases: [Case] = []
        for v in Self.variants() {
            for record in [false, true] {
                for legacy in [false, true] {
                    let label = "\(v.label) record \(record) legacy \(legacy)"
                    let before = try await appJournal(uid: v.uid, name: v.name, record: record, legacy: legacy, boot: ScriptFixture.defaultBootUUID)
                    if v.label != "plain" {
                        XCTAssertTrue(String(decoding: before, as: UTF8.self).contains("\(backslash)\(backslash)u0041"), label)
                    }
                    cases.append(Case(label: label, uid: v.uid, name: v.name, before: before))
                }
            }
        }
        // Run only isolated ScriptFixture subprocesses concurrently.
        let outcomes = try await runConcurrentlyAsync(cases) { c -> ScriptOutcome in
            let f = try ScriptFixture()
            defer { f.destroy() }
            try c.before.write(to: f.state)
            try f.writeSession(endsAt: Date(timeIntervalSinceNow: -60))
            let r = try f.run(f.backstop)
            return ScriptOutcome(
                label: c.label,
                status: r.status,
                stdout: r.stdout,
                stderr: r.stderr,
                calls: f.calls(),
                fakePmset: f.fakePmset,
                bootUUID: f.bootUUID,
                log: f.log(),
                sessionExists: f.exists(f.session),
                appExists: f.exists(f.app),
                plistExists: f.exists(f.plist),
                sudoersExists: f.exists(f.sudoers),
                stateData: try Data(contentsOf: f.state)
            )
        }
        // Verify outcomes and run Harness reconcile sequentially on @MainActor.
        for (c, o) in zip(cases, outcomes) {
            XCTAssertEqual(o.status, 0, "\(c.label): \(o.stderr) \(o.log)")
            XCTAssertFalse(o.sessionExists, c.label)
            try checkUndone(o, before: c.before)

            let h = Harness()
            defer { h.home.destroy() }
            h.audio.connect(c.uid, name: c.name, volume: 0.6, muted: true)
            h.clamshell.closed = false
            try o.stateData.write(to: h.home.paths.stateFile)
            let m = h.makeManager(bootSession: o.bootUUID)
            await m.reconcile()

            XCTAssertEqual(h.audio.device(c.uid)?.muted, false, c.label)
            XCTAssertEqual(h.audio.device(c.uid)?.volume, 0.6, c.label)
            XCTAssertEqual(try h.store.loadState()?.savedAudioOutputs, [], c.label)
        }
    }

    /// uninstall.sh, with and without --purge, runs the backstop it
    /// installed over the same journals: the undo goes as far as for a
    /// plain name, and the saved output, which only the app restores,
    /// stops the removal with the app, the agent and the sudoers rule in
    /// place.
    func testAnEscapedNameOrUIDDoesNotStopTheUndoOfAnUninstall() async throws {
        struct Case: Sendable {
            let label: String
            let before: Data
            let purge: Bool
        }
        // Build journals sequentially on @MainActor (Harness uses TempHome/setenv).
        var cases: [Case] = []
        for v in Self.variants() {
            for record in [false, true] {
                for legacy in [false, true] {
                    let before = try await appJournal(uid: v.uid, name: v.name, record: record, legacy: legacy, boot: ScriptFixture.defaultBootUUID)
                    for purge in [false, true] {
                        let label = "\(v.label) record \(record) legacy \(legacy) purge \(purge)"
                        cases.append(Case(label: label, before: before, purge: purge))
                    }
                }
            }
        }
        // Run only isolated ScriptFixture subprocesses concurrently.
        let outcomes = try await runConcurrentlyAsync(cases) { c -> ScriptOutcome in
            let f = try ScriptFixture()
            defer { f.destroy() }
            try f.installMachinery()
            try c.before.write(to: f.state)
            try f.writeSession(endsAt: Date(timeIntervalSinceNow: -60))
            let r = try f.run(f.uninstall, c.purge ? ["--purge"] : [])
            return ScriptOutcome(
                label: c.label,
                status: r.status,
                stdout: r.stdout,
                stderr: r.stderr,
                calls: f.calls(),
                fakePmset: f.fakePmset,
                bootUUID: f.bootUUID,
                log: f.log(),
                sessionExists: f.exists(f.session),
                appExists: f.exists(f.app),
                plistExists: f.exists(f.plist),
                sudoersExists: f.exists(f.sudoers),
                stateData: try Data(contentsOf: f.state)
            )
        }
        for (c, o) in zip(cases, outcomes) {
            XCTAssertNotEqual(o.status, 0, c.label)
            XCTAssertTrue(o.appExists, c.label)
            XCTAssertTrue(o.plistExists, c.label)
            XCTAssertTrue(o.sudoersExists, c.label)
            XCTAssertFalse(o.stderr.contains("malformed"), "\(c.label): \(o.stderr)")
            XCTAssertTrue(o.stderr.contains("audio") || o.stdout.contains("audio"), "\(c.label): \(o.stdout) \(o.stderr)")
            try checkUndone(o, before: c.before)
        }
    }

    /// Journals the app reads, each with sleep journaled, through the
    /// agent: what is around the records, in strings and nested values,
    /// holds none, and the forms of a record the app reads pass. Sleep is
    /// undone each time.
    func testWhatTheAppReadsAroundTheRecordsDoesNotStopTheAgent() throws {
        let b = backslash
        let base = #"{"sleepDisabledByUs":true,"lowPowerSetByUs":false,"frozenProcesses":[],"dockerFrozen":false"#
        struct Case: Sendable { let label: String; let json: String }
        struct Outcome: Sendable {
            let label: String
            let status: Int32
            let stderr: String
            let log: String
            let calls: [String]
            let fakePmset: String
            let sleepDisabledByUs: Bool?
            let sessionExists: Bool
        }
        let tails: [(label: String, tail: String)] = [
            ("an escaped backslash in a value", #","unrelated":"Device \#(b)\#(b)u0041"}"#),
            ("an escape in a value", #","unrelated":"Device \#(b)u0041"}"#),
            ("a nested number too small", #","unrelated":{"keptDisplayReadLit":1e-400}}"#),
            ("a nested copy", #","keptDisplayReadLit":0.8,"unrelated":{"keptDisplayReadLit":0.7}}"#),
            ("an escaped key", #","keptDisplayReadL\#(b)u0069t":0.8}"#),
            ("a float", #","keptDisplayReadLit":0.80000001192092896}"#),
            ("zero with an exponent", #","keptDisplayReadLit":0e-400}"#),
            ("negative zero", #","keptDisplayReadLit":-0}"#),
            ("an integer", #","keptDisplayReadLit":1}"#),
            ("null", #","keptDisplayReadLit":null}"#),
        ]
        let cases = tails.map { Case(label: $0.label, json: base + $0.tail) }
        for c in cases {
            XCTAssertNoThrow(try Store.makeDecoder().decode(RuntimeState.self, from: Data(c.json.utf8)), c.label)
        }
        let outcomes = try runConcurrently(cases) { c -> Outcome in
            let f = try ScriptFixture()
            defer { f.destroy() }
            try f.writeState(c.json)
            try f.writeSession(endsAt: Date(timeIntervalSinceNow: -60))
            let r = try f.run(f.backstop)
            return Outcome(
                label: c.label,
                status: r.status,
                stderr: r.stderr,
                log: f.log(),
                calls: f.calls(),
                fakePmset: f.fakePmset,
                sleepDisabledByUs: try f.stateJSON()["sleepDisabledByUs"] as? Bool,
                sessionExists: f.exists(f.session)
            )
        }
        for o in outcomes {
            XCTAssertEqual(o.status, 0, "\(o.label): \(o.stderr) \(o.log)")
            XCTAssertTrue(o.calls.contains("sudo -n \(o.fakePmset) -a disablesleep 0"), o.label)
            XCTAssertEqual(o.sleepDisabledByUs, false, o.label)
            XCTAssertFalse(o.sessionExists, o.label)
        }
    }
}
