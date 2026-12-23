import Darwin
import Foundation
import XCTest
@testable import Insomnia

private let backslash = scriptTestBackslash

/// Behavioural tests for kept display brightness records and `record_text_problems`
/// in scripts/backstop.sh and scripts/uninstall.sh.
final class BackstopKeptDisplayTests: ScriptFixtureTestCase {
    // MARK: Kept display records

    /// A journal with a kept display entry and the app's records about it,
    /// sleep and Low Power Mode still ours: a run that took it for clean
    /// would call pmset twice and republish it.
    static func keptDisplayJournal(_ records: String, ours: Bool = true) -> String {
        #"{"sleepDisabledByUs":\#(ours),"lowPowerSetByUs":\#(ours),"frozenProcesses":[],"dockerFrozen":false,"savedDisplayBrightness":0.8,"displayRestoreRefused":true"#
            + (records.isEmpty ? "" : "," + records) + "}"
    }

    /// Records the app's decoder refuses, each with the start of the line
    /// the log gives the problem: wrong types, numbers a Float cannot hold,
    /// and numbers plutil reads otherwise than the app. plutil turns
    /// 1e-400 into 0, reads 1., .5 and +1, which are not JSON numbers, and
    /// keeps the last of two copies of a key, where the app keeps the
    /// first. A key spelled with a \u escape is that key to both. plutil
    /// also reads keys written as JSON5 or with a \x escape, and comments;
    /// the app reads none of them.
    static let malformedKeptDisplayRecords: [(problem: String, json: String)] = [
        ("keptDisplayUnderLowPower is ", #""keptDisplayUnderLowPower":"0.8""#),
        ("keptDisplayUnderLowPower is ", #""keptDisplayUnderLowPower":true"#),
        ("keptDisplayUnderLowPower is ", #""keptDisplayUnderLowPower":[0.8]"#),
        ("keptDisplayUnderLowPower is ", #""keptDisplayUnderLowPower":1e39"#),
        ("keptDisplayUnderLowPower is ", #""keptDisplayUnderLowPower":-1e39"#),
        ("keptDisplayUnderLowPower is ", #""keptDisplayUnderLowPower":1e-50"#),
        ("keptDisplayUnderLowPower is ", #""keptDisplayUnderLowPower":1e-400"#),
        ("keptDisplayUnderLowPower is ", #""keptDisplayUnderLowPower":-1e-400"#),
        ("keptDisplayUnderLowPower is ", #""keptDisplayUnderLowPower":1."#),
        ("keptDisplayUnderLowPower is ", #""keptDisplayUnderLowPower":1e-400,"keptDisplayUnderLowPower":0.8"#),
        ("keptDisplayReadLit is ", #""keptDisplayReadLit":"0.8""#),
        ("keptDisplayReadLit is ", #""keptDisplayReadLit":false"#),
        ("keptDisplayReadLit is ", #""keptDisplayReadLit":{"value":0.8}"#),
        ("keptDisplayReadLit is ", #""keptDisplayReadLit":3.5e38"#),
        ("keptDisplayReadLit is ", #""keptDisplayReadLit":5e-46"#),
        ("keptDisplayReadLit is ", #""keptDisplayReadLit":1e-400"#),
        ("keptDisplayReadLit is ", #""keptDisplayReadLit":-1e-400"#),
        ("keptDisplayReadLit is ", #""keptDisplayReadLit":.5"#),
        ("keptDisplayReadLit is ", #""keptDisplayReadLit":+1"#),
        ("keptDisplayReadLit is ", #""keptDisplayReadLit":1e-400,"keptDisplayReadLit":0.8"#),
        ("keptDisplayReadLit is ", #""kept\u0044isplayReadLit":1e-400"#),
        ("keptDisplayUnderLowPower is ", #""keptDisplayUnderLowPowe\#(backslash)u0072":"0.8""#),
        ("a key in state.json has an escape JSON does not have", #""kept\#(backslash)x44isplayReadLit":0.8"#),
        ("the top level of state.json cannot be followed here", #"keptDisplayReadLit:1e-400"#),
        ("the top level of state.json cannot be followed here", #"'keptDisplayReadLit':0.8"#),
        ("the top level of state.json cannot be followed here", #"/* note */"keptDisplayReadLit":0.8"#),
        ("keptDisplayUnderLowPowerBoot is ", #""keptDisplayUnderLowPowerBoot":7"#),
        ("keptDisplayUnderLowPowerBoot is ", #""keptDisplayUnderLowPowerBoot":true"#),
        ("keptDisplayUnderLowPowerBoot is ", #""keptDisplayUnderLowPowerBoot":["boot-a"]"#),
        ("displayRestoredUnderLowPower is ", #""displayRestoredUnderLowPower":"0.75""#),
        ("displayRestoredUnderLowPower is ", #""displayRestoredUnderLowPower":false"#),
    ]

    /// Forms the app's decoder reads: null and absent are none, a number
    /// may be written as an integer, 0 in any form is 0, the ends of a
    /// Float's range hold, and so does a Float as a script republishes it,
    /// with 17 significant digits.
    static let validKeptDisplayRecords = [
        "",
        #""keptDisplayUnderLowPower":0.8,"keptDisplayUnderLowPowerBoot":"8F2C1A3E-0B6D-4C11-9E3F-2A7B5C4D1E00","keptDisplayReadLit":0.8"#,
        #""keptDisplayUnderLowPower":1,"keptDisplayReadLit":0"#,
        #""keptDisplayUnderLowPower":null,"keptDisplayUnderLowPowerBoot":null,"keptDisplayReadLit":null,"displayRestoredUnderLowPower":null"#,
        #""keptDisplayUnderLowPowerBoot":"","displayRestoredUnderLowPower":0.75"#,
        #""keptDisplayUnderLowPower":1e-45,"keptDisplayReadLit":3.4028235e38"#,
        #""keptDisplayUnderLowPower":-3.4028235e38,"keptDisplayReadLit":-1e-45"#,
        #""keptDisplayUnderLowPower":-0,"keptDisplayReadLit":0e-400"#,
        #""keptDisplayUnderLowPower":0.0,"keptDisplayReadLit":0.80000001192092896"#,
        #""keptDisplayReadL\#(backslash)u0069t":0.8,"kept\#(backslash)u0044isplayUnderLowPower":0.8"#,
        #""keptDisplayReadLit":0.8,"note":{"keptDisplayReadLit":1e-400,"keptDisplayUnderLowPower":"0.8"},"list":[{"keptDisplayReadLit":0.7},"]}{["]"#,
        #""note":"\#(backslash)"keptDisplayReadLit\#(backslash)":1e-400 \#(backslash)\#(backslash)u0041 \#(backslash)\#(backslash)","keptDisplayReadLit" : 0.8"#,
    ]

    /// Journals the app reads, taking the first copy of a key, that both
    /// scripts refuse: plutil checks the last copy, and a republished
    /// journal would keep only that one.
    static let duplicatedKeptDisplayRecords: [(problem: String, json: String)] = [
        ("keptDisplayReadLit is in the top level of state.json 2 times; the app reads the first and plutil the last", #""keptDisplayReadLit":0.8,"keptDisplayReadLit":0.7"#),
        ("keptDisplayReadLit is in the top level of state.json 2 times", #""keptDisplayReadLit":0.8,"keptDisplayReadL\#(backslash)u0069t":0.7"#),
        ("keptDisplayUnderLowPower is in the top level of state.json 3 times", #""keptDisplayUnderLowPower":0.8,"keptDisplayUnderLowPower":0.8,"keptDisplayUnderLowPower":0.8"#),
        ("keptDisplayUnderLowPowerBoot is in the top level of state.json 2 times", #""keptDisplayUnderLowPowerBoot":"boot A","keptDisplayUnderLowPowerBoot":"boot B""#),
    ]

    static let keptDisplayRecordKeys = [
        "keptDisplayUnderLowPower", "keptDisplayUnderLowPowerBoot", "keptDisplayReadLit", "displayRestoredUnderLowPower",
    ]

    /// A record the app could not decode makes the journal malformed, as
    /// any other key of the wrong shape does: no pmset, the bytes and the
    /// session kept, and the log names the key. The app's decoder refuses
    /// each of these journals too.
    func testMalformedKeptDisplayRecordsAreRejectedByBackstopWithoutCommands() throws {
        struct Case: Sendable { let problem: String; let json: String }
        struct Outcome: Sendable {
            let problem: String
            let json: String
            let status: Int32
            let calls: [String]
            let statePath: String
            let stateText: String
            let sessionExists: Bool
            let log: String
        }
        let cases = Self.malformedKeptDisplayRecords.map { Case(problem: $0.problem, json: Self.keptDisplayJournal($0.json)) }
        for c in cases {
            XCTAssertThrowsError(try Store.makeDecoder().decode(RuntimeState.self, from: Data(c.json.utf8)), "the app refuses \(c.json)")
        }
        let outcomes = try runConcurrently(cases) { c -> Outcome in
            let f = try ScriptFixture()
            defer { f.destroy() }
            try f.writeSession(endsAt: Date(timeIntervalSinceNow: -60))
            try f.writeState(c.json)

            let r = try f.run(f.backstop)
            return Outcome(
                problem: c.problem,
                json: c.json,
                status: r.status,
                calls: f.calls(),
                statePath: f.state.path,
                stateText: try String(contentsOf: f.state, encoding: .utf8),
                sessionExists: f.exists(f.session),
                log: f.log()
            )
        }
        for o in outcomes {
            XCTAssertNotEqual(o.status, 0, o.json)
            XCTAssertEqual(o.calls, [], "no privileged command for \(o.json)")
            XCTAssertEqual(o.stateText, o.json, "evidence kept for \(o.json)")
            XCTAssertTrue(o.sessionExists, o.json)
            XCTAssertTrue(o.log.contains("\(o.statePath): \(o.problem)"), "\(o.json): \(o.log)")
            XCTAssertTrue(o.log.contains("is unreadable or malformed; nothing undone, evidence kept"), o.log)
        }
    }

    /// Every form the app reads passes: sleep and the mode are undone, the
    /// records stay as they were for the app, but for the boot of a record
    /// of the kept entry, which becomes this boot as the mode goes off. The
    /// published journal still decodes in the app and passes the check on
    /// the next run.
    func testValidKeptDisplayRecordsAreKeptForTheApp() throws {
        struct Outcome: Sendable {
            let json: String
            let status: Int32
            let stderr: String
            let logAfterFirst: String
            let callsAfterFirst: [String]
            let fakePmset: String
            let bootUUID: String
            let published: Data
            let againStatus: Int32
            let againStderr: String
            let callsAfterSecondCount: Int
            let logAfterSecond: String
            let stateAfterSecond: Data
        }
        let jsons = Self.validKeptDisplayRecords.map { Self.keptDisplayJournal($0) }
        let outcomes = try runConcurrently(jsons) { json -> Outcome in
            let f = try ScriptFixture()
            defer { f.destroy() }
            try f.writeSession(endsAt: Date(timeIntervalSinceNow: -60))
            try f.writeState(json)

            let r = try f.run(f.backstop)
            let callsAfterFirst = f.calls()
            let logAfterFirst = f.log()
            let published = try Data(contentsOf: f.state)

            let again = try f.run(f.backstop)
            return Outcome(
                json: json,
                status: r.status,
                stderr: r.stderr,
                logAfterFirst: logAfterFirst,
                callsAfterFirst: callsAfterFirst,
                fakePmset: f.fakePmset,
                bootUUID: f.bootUUID,
                published: published,
                againStatus: again.status,
                againStderr: again.stderr,
                callsAfterSecondCount: f.calls().count,
                logAfterSecond: f.log(),
                stateAfterSecond: try Data(contentsOf: f.state)
            )
        }
        for o in outcomes {
            let before = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(o.json.utf8)) as? [String: Any])
            let decodedBefore = try Store.makeDecoder().decode(RuntimeState.self, from: Data(o.json.utf8))
            XCTAssertEqual(o.status, 0, o.json + o.stderr + o.logAfterFirst)
            XCTAssertEqual(o.callsAfterFirst, [
                "sudo -n \(o.fakePmset) -a disablesleep 0",
                "sudo -n \(o.fakePmset) -b lowpowermode 0",
            ], o.json)
            let after = try XCTUnwrap(JSONSerialization.jsonObject(with: o.published) as? [String: Any])
            XCTAssertEqual(after["lowPowerSetByUs"] as? Bool, false, o.json)
            let stamped = decodedBefore.keptDisplayUnderLowPower != nil
            for key in Self.keptDisplayRecordKeys + ["savedDisplayBrightness", "displayRestoreRefused"] {
                if stamped, key == "keptDisplayUnderLowPowerBoot" {
                    XCTAssertEqual(after[key] as? String, o.bootUUID, "\(key) in \(o.json)")
                } else {
                    XCTAssertEqual(after[key] as? NSObject, before[key] as? NSObject, "\(key) in \(o.json)")
                }
            }
            let decoded = try Store.makeDecoder().decode(RuntimeState.self, from: o.published)
            XCTAssertEqual(decoded.keptDisplayUnderLowPower, decodedBefore.keptDisplayUnderLowPower, o.json)
            XCTAssertEqual(decoded.keptDisplayUnderLowPowerBoot, stamped ? o.bootUUID : decodedBefore.keptDisplayUnderLowPowerBoot, o.json)
            XCTAssertEqual(decoded.keptDisplayReadLit, decodedBefore.keptDisplayReadLit, o.json)
            XCTAssertEqual(decoded.displayRestoredUnderLowPower, decodedBefore.displayRestoredUnderLowPower, o.json)

            XCTAssertEqual(o.againStatus, 0, o.json + o.againStderr + o.logAfterSecond)
            XCTAssertEqual(o.callsAfterSecondCount, 2, o.json)
            XCTAssertFalse(o.logAfterSecond.contains("malformed"), o.logAfterSecond)
            XCTAssertEqual(o.stateAfterSecond, o.published, "a clean journal is not rewritten: \(o.json)")
        }
    }

    /// uninstall.sh checks the same records itself: one the app could not
    /// decode stops it with everything in place, even when the backstop
    /// exits 0.
    func testUninstallRejectsMalformedKeptDisplayRecordsEvenWhenBackstopExitsZero() throws {
        struct Case: Sendable { let problem: String; let json: String }
        struct Outcome: Sendable {
            let problem: String
            let json: String
            let status: Int32
            let stderr: String
            let plistExists: Bool
            let sudoersExists: Bool
            let appExists: Bool
            let stateText: String
            let badRequirement: Bool
        }
        let cases = Self.malformedKeptDisplayRecords.map { Case(problem: $0.problem, json: Self.keptDisplayJournal($0.json, ours: false)) }
        let outcomes = try runConcurrently(cases) { c -> Outcome in
            let f = try ScriptFixture()
            defer { f.destroy() }
            try f.installMachinery()
            try TestScripts.write("#!/bin/bash\nexit 0\n", to: f.backstop, executable: false)
            try f.writeState(c.json)

            let r = try f.run(f.uninstall, ["--purge"])
            return Outcome(
                problem: c.problem,
                json: c.json,
                status: r.status,
                stderr: r.stderr,
                plistExists: f.exists(f.plist),
                sudoersExists: f.exists(f.sudoers),
                appExists: f.exists(f.app),
                stateText: try String(contentsOf: f.state, encoding: .utf8),
                badRequirement: f.calls().contains("codesign BAD-REQUIREMENT")
            )
        }
        for o in outcomes {
            XCTAssertFalse(o.badRequirement, o.json)
            XCTAssertNotEqual(o.status, 0, o.json)
            XCTAssertTrue(o.plistExists, o.json)
            XCTAssertTrue(o.sudoersExists, o.json)
            XCTAssertTrue(o.appExists, o.json)
            XCTAssertEqual(o.stateText, o.json)
            XCTAssertTrue(o.stderr.contains("state.json is malformed (unexpected shape)"), "\(o.json): \(o.stderr)")
            XCTAssertTrue(o.stderr.contains(o.problem), "\(o.json): \(o.stderr)")
            XCTAssertThrowsError(try Store.makeDecoder().decode(RuntimeState.self, from: Data(o.json.utf8)), "the app refuses \(o.json)")
        }
    }

    /// A key the app reads more than once, as in `duplicatedKeptDisplayRecords`:
    /// the app decodes the journal, and both scripts refuse it before any
    /// command, with the bytes kept.
    func testDuplicatedKeptDisplayRecordsAreRefusedByBothScripts() throws {
        struct Case: Sendable { let problem: String; let json: String; let uninstallJson: String }
        struct Outcome: Sendable {
            let problem: String
            let json: String
            let backstopStatus: Int32
            let backstopCalls: [String]
            let backstopStateText: String
            let backstopStatePath: String
            let backstopLog: String
            let uninstallStatus: Int32
            let uninstallAppExists: Bool
            let uninstallStderr: String
            let uninstallBadRequirement: Bool
        }
        let cases = Self.duplicatedKeptDisplayRecords.map {
            Case(problem: $0.problem, json: Self.keptDisplayJournal($0.json), uninstallJson: Self.keptDisplayJournal($0.json, ours: false))
        }
        for c in cases {
            XCTAssertNoThrow(try Store.makeDecoder().decode(RuntimeState.self, from: Data(c.json.utf8)), "the app reads \(c.json)")
        }
        let outcomes = try runConcurrently(cases) { c -> Outcome in
            let f = try ScriptFixture()
            defer { f.destroy() }
            try f.writeSession(endsAt: Date(timeIntervalSinceNow: -60))
            try f.writeState(c.json)
            let r = try f.run(f.backstop)

            let u = try ScriptFixture()
            defer { u.destroy() }
            try u.installMachinery()
            try TestScripts.write("#!/bin/bash\nexit 0\n", to: u.backstop, executable: false)
            try u.writeState(c.uninstallJson)
            let ur = try u.run(u.uninstall, ["--purge"])

            return Outcome(
                problem: c.problem,
                json: c.json,
                backstopStatus: r.status,
                backstopCalls: f.calls(),
                backstopStateText: try String(contentsOf: f.state, encoding: .utf8),
                backstopStatePath: f.state.path,
                backstopLog: f.log(),
                uninstallStatus: ur.status,
                uninstallAppExists: u.exists(u.app),
                uninstallStderr: ur.stderr,
                uninstallBadRequirement: u.calls().contains("codesign BAD-REQUIREMENT")
            )
        }
        for o in outcomes {
            XCTAssertNotEqual(o.backstopStatus, 0, o.json)
            XCTAssertEqual(o.backstopCalls, [], "no privileged command for \(o.json)")
            XCTAssertEqual(o.backstopStateText, o.json)
            XCTAssertTrue(o.backstopLog.contains("\(o.backstopStatePath): \(o.problem)"), "\(o.json): \(o.backstopLog)")
            XCTAssertFalse(o.uninstallBadRequirement, o.json)
            XCTAssertNotEqual(o.uninstallStatus, 0, o.json)
            XCTAssertTrue(o.uninstallAppExists, o.json)
            XCTAssertTrue(o.uninstallStderr.contains(o.problem), "\(o.json): \(o.uninstallStderr)")
        }
    }

    /// record_text_problems as it is in each script, run on its own over
    /// exact bytes: what it prints, or nothing.
    private func recordTextProblems(_ inputs: [(label: String, bytes: Data)], script: String = "backstop.sh") throws -> [String: String] {
        let f = try ScriptFixture()
        defer { f.destroy() }
        let marker = "---INSOMNIA-RECORD-CASE---"
        let runner = f.root.appendingPathComponent("record-text-problems.sh")
        try ("""
        set -euo pipefail
        \(Self.recordTextProblemsSource(script))
        for file in "$@"; do
          printf '%s\\n' '\(marker)'
          record_text_problems "$file"
        done
        """).write(to: runner, atomically: true, encoding: .utf8)
        var files: [String] = []
        files.reserveCapacity(inputs.count)
        for (i, input) in inputs.enumerated() {
            let file = f.root.appendingPathComponent("input.\(i)")
            try input.bytes.write(to: file)
            files.append(file.path)
        }
        let r = try f.run(runner, files)
        XCTAssertEqual(r.status, 0, "\(script): \(r.stderr)")
        XCTAssertEqual(r.stderr, "", script)
        let parts = r.stdout.components(separatedBy: "\(marker)\n")
        XCTAssertEqual(parts.first, "", "\(script): unexpected output before first marker: \(r.stdout)")
        let outputs = Array(parts.dropFirst())
        XCTAssertEqual(outputs.count, inputs.count, "\(script): expected \(inputs.count) outputs, got \(outputs.count)")
        var printed: [String: String] = [:]
        for (input, output) in zip(inputs, outputs) {
            printed[input.label] = output
        }
        return printed
    }

    private static func recordTextProblemsSource(_ script: String) throws -> String {
        let text = try String(contentsOf: ScriptFixture.productionScripts.appendingPathComponent(script), encoding: .utf8)
        let lines = text.components(separatedBy: "\n")
        let start = try XCTUnwrap(lines.firstIndex(of: "record_text_problems() { # file"), script)
        let end = try XCTUnwrap(lines[start...].firstIndex(of: "}"), script)
        return lines[start...end].joined(separator: "\n")
    }

    /// The two scripts carry the same reader, comment and all.
    func testBothScriptsReadTheRecordsTheSameWay() throws {
        func withComment(_ script: String) throws -> String {
            let text = try String(contentsOf: ScriptFixture.productionScripts.appendingPathComponent(script), encoding: .utf8)
            let start = try XCTUnwrap(text.range(of: "# Prints one line per way the app's records about a kept display entry would"), script)
            let end = try XCTUnwrap(text.range(of: "\n}\n", range: start.upperBound..<text.endIndex), script)
            return String(text[start.lowerBound..<end.upperBound])
        }
        XCTAssertEqual(try withComment("backstop.sh"), try withComment("uninstall.sh"))
        XCTAssertEqual(try Self.recordTextProblemsSource("backstop.sh"), try Self.recordTextProblemsSource("uninstall.sh"))
    }

    /// The reader over texts no fixture writes whole: what it reads as the
    /// app does prints nothing, and what it refuses names the problem.
    /// Each text is also given to the app's decoder, which reads every one
    /// printing nothing. It also reads some the reader refuses: UTF-16 and
    /// a NUL byte in a string, which the reader cannot follow, and the keys
    /// read twice, where plutil would check the other copy. The BOM-less
    /// UTF-16 file hiding a key is one the reader passed before it refused
    /// NUL bytes: the shell drops them, and what is left reads as a key
    /// inside an array, while the app reads 1e-400 at the top level.
    func testTheRecordReaderFollowsTheTopLevelAsTheAppReadsIt() throws {
        let b = backslash
        let bom = Data([0xEF, 0xBB, 0xBF])
        func utf8(_ s: String) -> Data { Data(s.utf8) }
        let cases: [(label: String, bytes: Data, prints: String, appReads: Bool)] = [
            ("no records", utf8(#"{"sleepDisabledByUs":true}"#), "", true),
            ("empty object", utf8("{ }"), "", true),
            ("UTF-8 byte order mark", bom + utf8(#"{"keptDisplayReadLit":0.8}"#), "", true),
            ("UTF-8 byte order mark, too small", bom + utf8(#"{"keptDisplayReadLit":1e-400}"#),
             "keptDisplayReadLit is 1e-400, too small a number for the app to read\n", false),
            ("UTF-16 with a byte order mark", Data([0xFF, 0xFE]) + #"{"keptDisplayReadLit":0.8}"#.data(using: .utf16LittleEndian)!,
             "the top level of state.json cannot be followed here, so its records about a kept display entry cannot be checked\n", true),
            ("UTF-16 without a byte order mark", #"{"keptDisplayReadLit":0.8}"#.data(using: .utf16LittleEndian)!,
             "the top level of state.json cannot be followed here, so its records about a kept display entry cannot be checked\n", true),
            ("UTF-16 without a byte order mark, hiding a key",
             "{\"a\":\"\u{2278}\u{222C}\u{2271}\u{203A}\u{205B}\",\"keptDisplayReadLit\":1e-400,\"b\":\"\u{2C5D}\u{2220}\u{2263}\u{203A}\u{7822}\"}"
                .data(using: .utf16LittleEndian)!,
             "the top level of state.json cannot be followed here, so its records about a kept display entry cannot be checked\n", false),
            ("UTF-16 without records", #"{"sleepDisabledByUs":true}"#.data(using: .utf16LittleEndian)!, "", true),
            ("NUL byte in a string", utf8("{\"keptDisplayReadLit\":0.8,\"a\":\"x\u{0}y\"}"),
             "the top level of state.json cannot be followed here, so its records about a kept display entry cannot be checked\n", true),
            ("comma before the end", utf8(#"{"keptDisplayReadLit":0.8,}"#), "", true),
            ("whitespace everywhere", utf8("\n{ \"a\" :\t[ 1 ,2 ] ,\r\n \"keptDisplayReadLit\"\n:\n0.8\n}\n"), "", true),
            ("escaped letter, upper hex", utf8(#"{"kept\#(b)u0044isplayReadLit":1e-400}"#),
             "keptDisplayReadLit is 1e-400, too small a number for the app to read\n", false),
            ("escaped letter, lower hex", utf8(#"{"keptDisplayRead\#(b)u004cit":1e39}"#),
             "keptDisplayReadLit is 1e39, too large a number for the app to read\n", false),
            ("escaped letter, valid value", utf8(#"{"keptDisplayReadL\#(b)u0069t":0.8}"#), "", true),
            ("other escapes in keys", utf8(#"{"a\#(b)"\#(b)\#(b)\#(b)/\#(b)b\#(b)f\#(b)n\#(b)r\#(b)t\#(b)u00e9\#(b)ud83d\#(b)ude00":1}"#), "", true),
            ("a key with a \\x escape", utf8(#"{"kept\#(b)x44isplayReadLit":0.8}"#),
             "a key in state.json has an escape JSON does not have, so its records about a kept display entry cannot be checked\n", false),
            ("unquoted key", utf8(#"{keptDisplayReadLit:0.8}"#),
             "the top level of state.json cannot be followed here, so its records about a kept display entry cannot be checked\n", false),
            ("block comment", utf8(#"{"a":1,/* c */"keptDisplayReadLit":0.8}"#),
             "the top level of state.json cannot be followed here, so its records about a kept display entry cannot be checked\n", false),
            ("line comment", utf8("{\"a\":1, // c\n\"keptDisplayReadLit\":0.8}"),
             "the top level of state.json cannot be followed here, so its records about a kept display entry cannot be checked\n", false),
            ("escaped backslash in a value", utf8(#"{"name":"Headset \#(b)\#(b)u0041","uid":"\#(b)\#(b)"}"#), "", true),
            ("escape in a value", utf8(#"{"name":"Headset \#(b)u0041 \#(b)"keptDisplayReadLit\#(b)":1e-400"}"#), "", true),
            ("nested copies", utf8(#"{"keptDisplayReadLit":0.8,"a":{"keptDisplayReadLit":1e-400,"b":[["keptDisplayReadLit",{"keptDisplayReadLit":0.7}]]}}"#), "", true),
            ("brackets in nested strings", utf8(#"{"a":{"b":"}]","c":["{[",{"d":"\#(b)"}"}]},"keptDisplayReadLit":1e-400}"#),
             "keptDisplayReadLit is 1e-400, too small a number for the app to read\n", false),
            ("read twice", utf8(#"{"keptDisplayReadLit":0.8,"keptDisplayReadL\#(b)u0069t":0.8}"#),
             "keptDisplayReadLit is in the top level of state.json 2 times; the app reads the first and plutil the last\n", true),
            ("boot read twice", utf8(#"{"keptDisplayUnderLowPowerBoot":"a","keptDisplayUnderLowPowerBoot":null}"#),
             "keptDisplayUnderLowPowerBoot is in the top level of state.json 2 times; the app reads the first and plutil the last\n", true),
            ("zero forms", utf8(#"{"keptDisplayReadLit":-0,"keptDisplayUnderLowPower":0e-400}"#), "", true),
            ("leading zero", utf8(#"{"keptDisplayReadLit":01}"#),
             "keptDisplayReadLit is written as 01, which the app does not read as a number\n", false),
        ]
        let printed = try recordTextProblems(cases.map { ($0.label, $0.bytes) })
        let printedByUninstall = try recordTextProblems(cases.map { ($0.label, $0.bytes) }, script: "uninstall.sh")
        for c in cases {
            XCTAssertEqual(printed[c.label], c.prints, c.label)
            XCTAssertEqual(printedByUninstall[c.label], c.prints, c.label)
            let reads = (try? Store.makeDecoder().decode(RuntimeState.self, from: c.bytes)) != nil
            XCTAssertEqual(reads, c.appReads, "the app's decoder on \(c.label)")
        }
    }

    /// The same records in a form the app reads do not stop the uninstall:
    /// it completes past the kept entry, and state.json stays byte for byte
    /// with them, even with --purge.
    func testUninstallCompletesPastValidKeptDisplayRecordsAndKeepsThem() throws {
        struct Outcome: Sendable {
            let json: String
            let status: Int32
            let stdout: String
            let stderr: String
            let plistExists: Bool
            let appExists: Bool
            let stateText: String
            let badRequirement: Bool
        }
        let jsons = Self.validKeptDisplayRecords.map { Self.keptDisplayJournal($0, ours: false) }
        let outcomes = try runConcurrently(jsons) { json -> Outcome in
            let f = try ScriptFixture()
            defer { f.destroy() }
            try f.installMachinery()
            try f.writeConfig(#"{"agentList":[]}"#)
            try f.writeState(json)

            let r = try f.run(f.uninstall, ["--purge"])
            return Outcome(
                json: json,
                status: r.status,
                stdout: r.stdout,
                stderr: r.stderr,
                plistExists: f.exists(f.plist),
                appExists: f.exists(f.app),
                stateText: try String(contentsOf: f.state, encoding: .utf8),
                badRequirement: f.calls().contains("codesign BAD-REQUIREMENT")
            )
        }
        for o in outcomes {
            XCTAssertFalse(o.badRequirement, o.json)
            XCTAssertEqual(o.status, 0, o.json + o.stderr + o.stdout)
            XCTAssertFalse(o.plistExists, o.json)
            XCTAssertFalse(o.appExists, o.json)
            XCTAssertEqual(o.stateText, o.json)
            XCTAssertTrue(o.stdout.contains("  - display brightness 0.8"), o.stdout)
        }
    }

    /// uninstall.sh with the backstop it installed, not a stub, on numbers
    /// plutil reads as 0 or as other numbers than the app: the backstop
    /// refuses before any command, and so does uninstall.sh, with the app,
    /// the agent, the sudoers rule, the session and state.json all kept.
    func testUninstallWithItsBackstopRejectsNumbersPlutilMisreads() throws {
        let records = [
            #""keptDisplayUnderLowPower":1e-400"#,
            #""keptDisplayReadLit":1e-400"#,
            #""keptDisplayReadLit":-1e-400,"keptDisplayReadLit":0.8"#,
            #""keptDisplayUnderLowPower":+1"#,
        ]
        struct Outcome: Sendable {
            let json: String
            let status: Int32
            let calls: [String]
            let appExists: Bool
            let plistExists: Bool
            let sudoersExists: Bool
            let installedBackstopExists: Bool
            let stateText: String
            let sessionBefore: Data
            let sessionAfter: Data
            let log: String
        }
        let jsons = records.map { Self.keptDisplayJournal($0) }
        for json in jsons {
            XCTAssertThrowsError(try Store.makeDecoder().decode(RuntimeState.self, from: Data(json.utf8)), "the app refuses \(json)")
        }
        let outcomes = try runConcurrently(jsons) { json -> Outcome in
            let f = try ScriptFixture()
            defer { f.destroy() }
            try f.installMachinery()
            try f.writeSession(endsAt: Date(timeIntervalSinceNow: -60))
            let sessionBytes = try Data(contentsOf: f.session)
            try f.writeState(json)

            let r = try f.run(f.uninstall, ["--purge"])
            return Outcome(
                json: json,
                status: r.status,
                calls: f.calls(),
                appExists: f.exists(f.app),
                plistExists: f.exists(f.plist),
                sudoersExists: f.exists(f.sudoers),
                installedBackstopExists: f.exists(f.installedBackstop),
                stateText: try String(contentsOf: f.state, encoding: .utf8),
                sessionBefore: sessionBytes,
                sessionAfter: try Data(contentsOf: f.session),
                log: f.log()
            )
        }
        for o in outcomes {
            XCTAssertFalse(o.calls.contains("codesign BAD-REQUIREMENT"), "\(o.json): \(o.calls)")
            XCTAssertNotEqual(o.status, 0, o.json)
            XCTAssertFalse(o.calls.contains { $0.hasPrefix("sudo") || $0.contains("pmset") }, "\(o.json): \(o.calls)")
            XCTAssertTrue(o.appExists, o.json)
            XCTAssertTrue(o.plistExists, o.json)
            XCTAssertTrue(o.sudoersExists, o.json)
            XCTAssertTrue(o.installedBackstopExists, o.json)
            XCTAssertEqual(o.stateText, o.json, "evidence kept")
            XCTAssertEqual(o.sessionAfter, o.sessionBefore, "session kept")
            XCTAssertTrue(o.log.contains("is unreadable or malformed; nothing undone, evidence kept"), "\(o.json): \(o.log)")
        }
    }

    /// Low Power Mode on over a kept display entry the app recorded in an
    /// earlier boot. The backstop switches the mode off before the app
    /// launches in this boot, and gives the record this boot, so the app
    /// takes no reading of the entry in this boot as the user's level
    /// while the panel comes back from the mode. The value, the reading
    /// above 0 and the entry stay as they were.
    func testBackstopGivesTheKeptDisplayRecordThisBootWhenItSwitchesTheModeOff() throws {
        let json = Self.keptDisplayJournal(#""keptDisplayUnderLowPower":0.8,"keptDisplayUnderLowPowerBoot":"boot A","keptDisplayReadLit":0.8"#)
        try fx.writeSession(endsAt: Date(timeIntervalSinceNow: -60))
        try fx.writeState(json)

        let r = try fx.run(fx.backstop)

        XCTAssertEqual(r.status, 0, r.stderr + fx.log())
        XCTAssertTrue(fx.calls().contains("sudo -n \(fx.fakePmset) -b lowpowermode 0"), "\(fx.calls())")
        let after = try fx.stateJSON()
        XCTAssertEqual(after["lowPowerSetByUs"] as? Bool, false)
        XCTAssertEqual(after["keptDisplayUnderLowPowerBoot"] as? String, fx.bootUUID)
        XCTAssertEqual(after["keptDisplayUnderLowPower"] as? Double, 0.8)
        XCTAssertEqual(after["keptDisplayReadLit"] as? Double, 0.8)
        XCTAssertEqual(after["savedDisplayBrightness"] as? Double, 0.8)
        XCTAssertEqual(after["displayRestoreRefused"] as? Bool, true)
        let decoded = try Store.makeDecoder().decode(RuntimeState.self, from: Data(contentsOf: fx.state))
        XCTAssertTrue(decoded.keptDisplayReadUnderLowPower(inBoot: fx.bootUUID), "the app's doubt in this boot")
        XCTAssertFalse(decoded.lowPowerClaimFromEarlierBoot(boot: fx.bootUUID))
    }

    /// The same with a boot the backstop cannot read: the record gets an
    /// empty boot, which the app reads as this boot's too.
    func testBackstopGivesTheKeptDisplayRecordAnEmptyBootWhenItCannotReadThisOne() throws {
        let json = Self.keptDisplayJournal(#""keptDisplayUnderLowPower":0.8,"keptDisplayUnderLowPowerBoot":"boot A""#)
        try fx.writeSession(endsAt: Date(timeIntervalSinceNow: -60))
        try fx.writeState(json)
        try FileManager.default.removeItem(at: fx.root.appendingPathComponent("boot.uuid"))

        let r = try fx.run(fx.backstop)

        XCTAssertEqual(r.status, 0, r.stderr + fx.log())
        XCTAssertTrue(fx.calls().contains("sudo -n \(fx.fakePmset) -b lowpowermode 0"), "\(fx.calls())")
        let after = try fx.stateJSON()
        XCTAssertEqual(after["lowPowerSetByUs"] as? Bool, false)
        XCTAssertEqual(after["keptDisplayUnderLowPowerBoot"] as? String, "")
        let decoded = try Store.makeDecoder().decode(RuntimeState.self, from: Data(contentsOf: fx.state))
        XCTAssertTrue(decoded.keptDisplayReadUnderLowPower(inBoot: "a boot the app reads"))
    }

    /// Nothing to give a boot to: no record, or a null one. The mode goes
    /// off, nothing is published before it, and the journal keeps its
    /// records as they were.
    func testBackstopGivesNoBootWithoutARecord() throws {
        for records in ["", #""keptDisplayUnderLowPower":null,"keptDisplayReadLit":0.8"#] {
            let json = Self.keptDisplayJournal(records)
            let f = try ScriptFixture()
            defer { f.destroy() }
            try f.writeSession(endsAt: Date(timeIntervalSinceNow: -60))
            try f.writeState(json)

            let r = try f.run(f.backstop)

            XCTAssertEqual(r.status, 0, json + r.stderr + f.log())
            XCTAssertTrue(f.calls().contains("sudo -n \(f.fakePmset) -b lowpowermode 0"), "\(json): \(f.calls())")
            XCTAssertFalse(f.log().contains("given this boot"), f.log())
            let before = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
            let after = try f.stateJSON()
            XCTAssertEqual(after["lowPowerSetByUs"] as? Bool, false, json)
            XCTAssertEqual(after["keptDisplayUnderLowPowerBoot"] as? NSObject, before["keptDisplayUnderLowPowerBoot"] as? NSObject, json)
            XCTAssertEqual(after["keptDisplayUnderLowPower"] as? NSObject, before["keptDisplayUnderLowPower"] as? NSObject, json)
            XCTAssertEqual(after["keptDisplayReadLit"] as? NSObject, before["keptDisplayReadLit"] as? NSObject, json)
        }
    }

    /// A record of the kept entry from an earlier boot, or one with no boot
    /// as builds before the boot wrote it: the record gets this boot in a
    /// journal published before `lowpowermode 0` runs, and the log says so
    /// first. When that command then fails, the record keeps this boot next
    /// to the claim, which the app reads as its own mode on in this boot:
    /// the mode is still on. The retry in the same boot switches the mode
    /// off without publishing the boot again.
    func testBackstopPublishesThisBootBeforeTheModeGoesOffEvenWhenTheCommandFails() throws {
        struct Outcome: Sendable {
            let json: String
            let bootUUID: String
            let fakePmset: String
            let firstStatus: Int32
            let firstCalls: [String]
            let firstStateData: Data
            let sessionBefore: Data
            let sessionAfterFirst: Data
            let firstLog: String
            let tempFilesAfterFirst: [String]
            let retryStatus: Int32
            let retryStderr: String
            let retryStateData: Data
            let retryLog: String
            let sessionExistsAfterRetry: Bool
        }
        let jsons = [
            #""keptDisplayUnderLowPower":0.8,"keptDisplayUnderLowPowerBoot":"boot A","keptDisplayReadLit":0.8"#,
            #""keptDisplayUnderLowPower":0.8"#,
        ].map { Self.keptDisplayJournal($0) }
        let outcomes = try runConcurrently(jsons) { json -> Outcome in
            let f = try ScriptFixture()
            defer { f.destroy() }
            try f.writeSession(endsAt: Date(timeIntervalSinceNow: -60))
            let sessionBytes = try Data(contentsOf: f.session)
            try f.writeState(json)
            f.setMode("sudo", "fail")

            let r = try f.run(f.backstop)
            let firstCalls = f.calls()
            let firstStateData = try Data(contentsOf: f.state)
            let sessionAfterFirst = try Data(contentsOf: f.session)
            let firstLog = f.log()
            let tempFiles = try FileManager.default.contentsOfDirectory(atPath: f.home.path).filter { $0.hasPrefix(".state.json.backstop") }

            f.setMode("sudo", "ok")
            let again = try f.run(f.backstop)
            return Outcome(
                json: json,
                bootUUID: f.bootUUID,
                fakePmset: f.fakePmset,
                firstStatus: r.status,
                firstCalls: firstCalls,
                firstStateData: firstStateData,
                sessionBefore: sessionBytes,
                sessionAfterFirst: sessionAfterFirst,
                firstLog: firstLog,
                tempFilesAfterFirst: tempFiles,
                retryStatus: again.status,
                retryStderr: again.stderr,
                retryStateData: try Data(contentsOf: f.state),
                retryLog: f.log(),
                sessionExistsAfterRetry: f.exists(f.session)
            )
        }
        for o in outcomes {
            XCTAssertNotEqual(o.firstStatus, 0, o.json)
            XCTAssertTrue(o.firstCalls.contains("sudo -n \(o.fakePmset) -b lowpowermode 0"), "\(o.json): \(o.firstCalls)")
            let after = try XCTUnwrap(JSONSerialization.jsonObject(with: o.firstStateData) as? [String: Any])
            XCTAssertEqual(after["lowPowerSetByUs"] as? Bool, true, o.json)
            XCTAssertEqual(after["sleepDisabledByUs"] as? Bool, true, o.json)
            XCTAssertEqual(after["keptDisplayUnderLowPowerBoot"] as? String, o.bootUUID, o.json)
            XCTAssertEqual(after["keptDisplayUnderLowPower"] as? Double, 0.8, o.json)
            XCTAssertEqual(after["savedDisplayBrightness"] as? Double, 0.8, o.json)
            XCTAssertEqual(after["displayRestoreRefused"] as? Bool, true, o.json)
            XCTAssertEqual(o.sessionAfterFirst, o.sessionBefore, "session kept: \(o.json)")
            let decoded = try Store.makeDecoder().decode(RuntimeState.self, from: o.firstStateData)
            XCTAssertFalse(decoded.lowPowerClaimFromEarlierBoot(boot: o.bootUUID), "the claim is this boot's: \(o.json)")
            XCTAssertTrue(decoded.keptDisplayReadUnderLowPower(inBoot: o.bootUUID), o.json)
            let stamped = try XCTUnwrap(o.firstLog.range(of: "kept display entry's record given this boot (\(o.bootUUID)) before Low Power Mode is switched off"), o.firstLog)
            let failed = try XCTUnwrap(o.firstLog.range(of: "pmset -b lowpowermode 0 failed; keeping journal entry for retry"), o.firstLog)
            XCTAssertLessThan(stamped.lowerBound, failed.lowerBound, "published before the command")
            XCTAssertEqual(o.tempFilesAfterFirst, [])

            XCTAssertEqual(o.retryStatus, 0, o.json + o.retryStderr + o.retryLog)
            let retried = try XCTUnwrap(JSONSerialization.jsonObject(with: o.retryStateData) as? [String: Any])
            XCTAssertEqual(retried["lowPowerSetByUs"] as? Bool, false, o.json)
            XCTAssertEqual(retried["keptDisplayUnderLowPowerBoot"] as? String, o.bootUUID, o.json)
            XCTAssertEqual(o.retryLog.components(separatedBy: "given this boot").count - 1, 1, "not published again in the same boot: \(o.retryLog)")
            XCTAssertFalse(o.sessionExistsAfterRetry, o.json)
        }
    }

    /// A record that already has this boot needs nothing before the mode
    /// goes off: one journal is published, after the undo.
    func testBackstopPublishesNothingBeforeTheModeGoesOffForARecordOfThisBoot() throws {
        let json = Self.keptDisplayJournal(#""keptDisplayUnderLowPower":0.8,"keptDisplayUnderLowPowerBoot":"\#(fx.bootUUID)""#)
        try fx.writeSession(endsAt: Date(timeIntervalSinceNow: -60))
        try fx.writeState(json)

        let r = try fx.run(fx.backstop)

        XCTAssertEqual(r.status, 0, r.stderr + fx.log())
        XCTAssertTrue(fx.calls().contains("sudo -n \(fx.fakePmset) -b lowpowermode 0"), "\(fx.calls())")
        XCTAssertFalse(fx.log().contains("given this boot"), fx.log())
        let after = try fx.stateJSON()
        XCTAssertEqual(after["lowPowerSetByUs"] as? Bool, false)
        XCTAssertEqual(after["keptDisplayUnderLowPowerBoot"] as? String, fx.bootUUID)
    }

    /// The Mac restarts after a run that gave the record its boot but could
    /// not switch the mode off: the next run gives the record the new boot
    /// before it does.
    func testBackstopGivesTheRecordTheNewBootAfterARestart() throws {
        let json = Self.keptDisplayJournal(#""keptDisplayUnderLowPower":0.8,"keptDisplayUnderLowPowerBoot":"boot A""#)
        try fx.writeSession(endsAt: Date(timeIntervalSinceNow: -60))
        try fx.writeState(json)
        fx.setMode("sudo", "fail")
        _ = try fx.run(fx.backstop)
        XCTAssertEqual(try fx.stateJSON()["keptDisplayUnderLowPowerBoot"] as? String, fx.bootUUID)

        let newBoot = "5A5A5A5A-6666-7777-8888-999999999999"
        try newBoot.write(to: fx.root.appendingPathComponent("boot.uuid"), atomically: true, encoding: .utf8)
        fx.setMode("sudo", "ok")
        let r = try fx.run(fx.backstop)

        XCTAssertEqual(r.status, 0, r.stderr + fx.log())
        let after = try fx.stateJSON()
        XCTAssertEqual(after["lowPowerSetByUs"] as? Bool, false)
        XCTAssertEqual(after["keptDisplayUnderLowPowerBoot"] as? String, newBoot)
        XCTAssertTrue(fx.log().contains("kept display entry's record given this boot (\(newBoot)) before Low Power Mode is switched off"), fx.log())
    }

    /// The mode goes off, and then the journal of the undo cannot be
    /// published (its rename fails). state.json still says the mode and
    /// sleep are ours, but its record already has this boot, published
    /// before the mode went off, so the app reads the claim as its own
    /// mode on in this boot. A retry once the rename works clears the
    /// claim.
    func testAFailedFinalPublishLeavesTheRecordWithThisBoot() throws {
        let json = Self.keptDisplayJournal(#""keptDisplayUnderLowPower":0.8,"keptDisplayUnderLowPowerBoot":"boot A","keptDisplayReadLit":0.8"#)
        try fx.writeSession(endsAt: Date(timeIntervalSinceNow: -60))
        let sessionBytes = try Data(contentsOf: fx.session)
        try fx.writeState(json)
        try fx.failMoves([("*/.state.json.backstop.*", "*")])

        let r = try fx.run(fx.backstop)

        XCTAssertNotEqual(r.status, 0)
        XCTAssertTrue(fx.calls().contains("sudo -n \(fx.fakePmset) -a disablesleep 0"), "\(fx.calls())")
        XCTAssertTrue(fx.calls().contains("sudo -n \(fx.fakePmset) -b lowpowermode 0"), "\(fx.calls())")
        XCTAssertTrue(fx.calls().contains { $0.hasPrefix("mv FAILED \(fx.home.path)/.state.json.backstop.") }, "\(fx.calls())")
        XCTAssertTrue(fx.log().contains("could not publish the updated journal to \(fx.state.path); previous journal kept, will retry"), fx.log())
        let after = try fx.stateJSON()
        XCTAssertEqual(after["lowPowerSetByUs"] as? Bool, true)
        XCTAssertEqual(after["sleepDisabledByUs"] as? Bool, true)
        XCTAssertEqual(after["keptDisplayUnderLowPowerBoot"] as? String, fx.bootUUID)
        XCTAssertEqual(after["keptDisplayReadLit"] as? Double, 0.8)
        XCTAssertEqual(try Data(contentsOf: fx.session), sessionBytes)
        let decoded = try Store.makeDecoder().decode(RuntimeState.self, from: Data(contentsOf: fx.state))
        XCTAssertFalse(decoded.lowPowerClaimFromEarlierBoot(boot: fx.bootUUID))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fx.home.path).filter { $0.hasPrefix(".state.json.backstop") }, [])

        try FileManager.default.removeItem(at: fx.root.appendingPathComponent("mv.fail"))
        let again = try fx.run(fx.backstop)

        XCTAssertEqual(again.status, 0, again.stderr + fx.log())
        let retried = try fx.stateJSON()
        XCTAssertEqual(retried["lowPowerSetByUs"] as? Bool, false)
        XCTAssertEqual(retried["sleepDisabledByUs"] as? Bool, false)
        XCTAssertEqual(retried["keptDisplayUnderLowPowerBoot"] as? String, fx.bootUUID)
        XCTAssertFalse(fx.exists(fx.session))
    }

    /// The journal with this boot cannot be published before the mode
    /// goes off, by a failed rename or a state.json that refuses every
    /// change: the mode is left on and its entry kept for the retry,
    /// since switched off with the earlier boot on disk, the app could
    /// take the panel coming back from it for the user's level. The rest
    /// of the undo still runs: sleep and the frozen process.
    func testBackstopLeavesTheModeOnWhenItCannotPublishThisBootFirst() throws {
        let frozen = #""frozenProcesses":[{"pid":4242,"startedAt":1789388423,"startedAtMicros":17,"bootSession":"\#(fx.bootUUID)"}]"#
        let json = Self.keptDisplayJournal(#""keptDisplayUnderLowPower":0.8,"keptDisplayUnderLowPowerBoot":"boot A""#)
            .replacingOccurrences(of: #""frozenProcesses":[]"#, with: frozen)
        for immutable in [false, true] {
            let f = try ScriptFixture()
            defer {
                try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: f.state.path)
                f.destroy()
            }
            try f.writeSession(endsAt: Date(timeIntervalSinceNow: -60))
            let sessionBytes = try Data(contentsOf: f.session)
            try f.writeState(json)
            if immutable {
                try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: f.state.path)
            } else {
                try f.failMoves([("*/.state.json.backstop-boot.*", "*")])
            }

            let r = try f.run(f.backstop)
            try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: f.state.path)

            let label = immutable ? "immutable" : "rename fails"
            XCTAssertNotEqual(r.status, 0, label)
            XCTAssertTrue(f.calls().contains("sudo -n \(f.fakePmset) -a disablesleep 0"), "\(label): \(f.calls())")
            XCTAssertTrue(f.calls().contains { $0.hasPrefix("Insomnia --resume-frozen") && $0.contains("4242 1789388423 17") }, "\(label): \(f.calls())")
            XCTAssertFalse(f.calls().contains { $0.contains("lowpowermode") }, "\(label): \(f.calls())")
            let log = f.log()
            XCTAssertTrue(log.contains("could not publish this boot for the kept display entry's record to \(f.state.path); Low Power Mode left on, keeping journal entry for retry"), log)
            if immutable {
                XCTAssertTrue(log.contains("could not publish the updated journal to \(f.state.path); previous journal kept, will retry"), log)
            } else {
                XCTAssertTrue(log.contains("still journaled: Low Power Mode is still set: state.json could not take this boot for the kept display entry's record, so the mode was not switched off"), log)
            }
            XCTAssertFalse(log.contains("given this boot"), log)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: f.home.path).filter { $0.hasPrefix(".state.json.backstop") }, [], label)
            XCTAssertEqual(try Data(contentsOf: f.session), sessionBytes, label)
            if immutable {
                XCTAssertEqual(try String(contentsOf: f.state, encoding: .utf8), json, "nothing could be written")
            } else {
                let after = try f.stateJSON()
                XCTAssertEqual(after["lowPowerSetByUs"] as? Bool, true, label)
                XCTAssertEqual(after["sleepDisabledByUs"] as? Bool, false, "the rest of the undo is published: \(label)")
                XCTAssertEqual((after["frozenProcesses"] as? [Any])?.count, 0, label)
                XCTAssertEqual(after["keptDisplayUnderLowPowerBoot"] as? String, "boot A", label)
            }
        }
    }

    /// uninstall.sh runs the backstop it installed, which publishes this
    /// boot before the mode goes off. When its final journal then cannot be
    /// published, the uninstall stops with everything in place, and the
    /// record keeps this boot.
    func testUninstallStopsAfterAFailedFinalPublishWithTheRecordGivenThisBoot() throws {
        struct Outcome: Sendable {
            let purge: Bool
            let status: Int32
            let calls: [String]
            let fakePmset: String
            let bootUUID: String
            let appExists: Bool
            let plistExists: Bool
            let sudoersExists: Bool
            let sessionExists: Bool
            let lowPowerSetByUs: Bool?
            let keptBoot: String?
        }
        let json = Self.keptDisplayJournal(#""keptDisplayUnderLowPower":0.8,"keptDisplayUnderLowPowerBoot":"boot A""#)
        let outcomes = try runConcurrently([false, true]) { purge -> Outcome in
            let f = try ScriptFixture()
            defer { f.destroy() }
            try f.installMachinery()
            try f.writeSession(endsAt: Date(timeIntervalSinceNow: -60))
            try f.writeState(json)
            try f.failMoves([("*/.state.json.backstop.*", "*")])

            let r = try f.run(f.uninstall, purge ? ["--purge"] : [])
            let after = try f.stateJSON()
            return Outcome(
                purge: purge,
                status: r.status,
                calls: f.calls(),
                fakePmset: f.fakePmset,
                bootUUID: f.bootUUID,
                appExists: f.exists(f.app),
                plistExists: f.exists(f.plist),
                sudoersExists: f.exists(f.sudoers),
                sessionExists: f.exists(f.session),
                lowPowerSetByUs: after["lowPowerSetByUs"] as? Bool,
                keptBoot: after["keptDisplayUnderLowPowerBoot"] as? String
            )
        }
        for o in outcomes {
            XCTAssertFalse(o.calls.contains("codesign BAD-REQUIREMENT"), "purge \(o.purge): \(o.calls)")
            XCTAssertNotEqual(o.status, 0, "purge \(o.purge)")
            XCTAssertTrue(o.calls.contains("sudo -n \(o.fakePmset) -b lowpowermode 0"), "\(o.calls)")
            XCTAssertTrue(o.appExists)
            XCTAssertTrue(o.plistExists)
            XCTAssertTrue(o.sudoersExists)
            XCTAssertTrue(o.sessionExists)
            XCTAssertEqual(o.lowPowerSetByUs, true)
            XCTAssertEqual(o.keptBoot, o.bootUUID)
        }
    }
}
