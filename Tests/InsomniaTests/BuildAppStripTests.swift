import Foundation
import XCTest
@testable import Insomnia

/// End-to-end checks for stripping local symbols in `scripts/build-app.sh`
/// against a real built Insomnia Mach-O executable, plus guardrails for
/// non-Mach-O test stubs and strip failures.
final class BuildAppStripTests: XCTestCase {
    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private let fm = FileManager.default
    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = fm.temporaryDirectory
            .appendingPathComponent("insomnia-build-strip-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDown() {
        if let scratch { try? fm.removeItem(at: scratch) }
    }

    /// Runs `scripts/build-app.sh` with real `strip`, `od`, and `codesign` on
    /// a real built `Insomnia` Mach-O executable:
    /// - the staged bundle executable shrinks and loses local symbols;
    /// - the original `.build` binary stays unstripped and byte-identical;
    /// - ad-hoc signing and strict verification pass on the stripped bundle;
    /// - `--backstop` runs a valid sealed script and refuses a tampered one.
    func testBuildAppStripsStagedMachOBinaryLeavesSourceUnstrippedAndPreservesBackstopBehavior() throws {
        let builtBinary = try builtInsomniaExecutable()
        let fixture = try makeFixture(
            stagedBinary: { target in
                try fm.copyItem(at: builtBinary, to: target)
            },
            backstopBody: "#!/bin/bash\nprintf 'ran\\n' > \"$HOME/backstop.ran\"\n",
            extraToolPatches: [:]
        )

        let originalData = try Data(contentsOf: fixture.sourceBinary)
        let originalSymbols = try symbolCount(of: fixture.sourceBinary)
        XCTAssertGreaterThan(originalSymbols, 0, "expected unstripped symbols in built binary")

        let out = scratch.appendingPathComponent("out", isDirectory: true)
        let build = try run(
            "/bin/bash",
            [fixture.script.path, "--output", out.path],
            environment: ["PATH": "/usr/bin:/bin", "HOME": scratch.path]
        )
        XCTAssertEqual(build.status, 0, build.output)

        // The source binary in the build directory must stay untouched.
        XCTAssertEqual(try Data(contentsOf: fixture.sourceBinary), originalData, "source binary must stay byte-identical")

        let bundle = out.appendingPathComponent("Insomnia.app", isDirectory: true)
        let bundledExecutable = bundle.appendingPathComponent("Contents/MacOS/Insomnia")
        let bundledData = try Data(contentsOf: bundledExecutable)
        XCTAssertLessThan(bundledData.count, originalData.count, "strip -x must shrink the bundled executable")

        let strippedSymbols = try symbolCount(of: bundledExecutable)
        XCTAssertLessThan(strippedSymbols, originalSymbols, "strip -x must remove local symbols from the bundled executable")

        let verify = try run("/usr/bin/codesign", ["--verify", "--strict", bundle.path])
        XCTAssertEqual(verify.status, 0, verify.output)

        let requirement = try CodeRequirement.designated(ofCodeAt: bundle)
        XCTAssertTrue(requirement.hasPrefix("cdhash H\""), requirement)
        XCTAssertNoThrow(try CodeRequirement.verify(codeAt: bundle, satisfies: requirement))

        // Executing the stripped binary in --backstop mode runs the sealed script.
        let home = scratch.appendingPathComponent("home", isDirectory: true)
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        let ran = home.appendingPathComponent("backstop.ran")
        let log = home.appendingPathComponent("Logs/insomnia.log")

        let intact = try run(
            bundledExecutable.path,
            ["--backstop", requirement],
            environment: ["HOME": home.path, "INSOMNIA_HOME": home.path, "PATH": "/usr/bin:/bin"]
        )
        XCTAssertEqual(intact.status, 0, intact.output)
        XCTAssertEqual(try String(contentsOf: ran, encoding: .utf8), "ran\n")
        XCTAssertFalse(fm.fileExists(atPath: log.path), "valid bundle must not write a refusal log")

        // Modifying the sealed backstop.sh must fail verification and refuse execution.
        try fm.removeItem(at: ran)
        let sealedScript = Paths.backstopScript(inBundle: bundle)
        try (String(contentsOf: sealedScript, encoding: .utf8) + "# tampered\n")
            .write(to: sealedScript, atomically: true, encoding: .utf8)

        let tampered = try run(
            bundledExecutable.path,
            ["--backstop", requirement],
            environment: ["HOME": home.path, "INSOMNIA_HOME": home.path, "PATH": "/usr/bin:/bin"]
        )
        XCTAssertEqual(tampered.status, 1, tampered.output)
        XCTAssertFalse(fm.fileExists(atPath: ran.path), "tampered sealed script must not execute")
        let logged = try String(contentsOf: log, encoding: .utf8)
        XCTAssertTrue(logged.contains("does not satisfy the pinned code requirement"), logged)

        let verifyTampered = try run("/usr/bin/codesign", ["--verify", "--strict", bundle.path])
        XCTAssertNotEqual(verifyTampered.status, 0, "tampered bundle must fail codesign --verify --strict")
    }

    /// Non-Mach-O test stubs (such as RecoveryScriptTests' `#!/bin/bash`
    /// binary) must bypass `strip -x` cleanly and stay byte-identical.
    func testBuildAppSkipsNonMachOStubsWithoutInvokingStrip() throws {
        let calls = scratch.appendingPathComponent("calls.log")
        let stubText = "#!/bin/bash\nexit 0\n"
        let fakeStrip = try writeFake("strip", """
        printf 'strip %s\\n' "$*" >> "\(calls.path)"
        exit 1
        """)
        let fakeCodesign = try writeFake("codesign", """
        printf 'codesign %s\\n' "$*" >> "\(calls.path)"
        exit 0
        """)
        let fixture = try makeFixture(
            stagedBinary: { target in
                try TestScripts.write(stubText, to: target)
            },
            backstopBody: "#!/bin/bash\nexit 0\n",
            extraToolPatches: [
                "STRIP": fakeStrip.path,
                "CODESIGN": fakeCodesign.path,
            ]
        )

        let out = scratch.appendingPathComponent("out", isDirectory: true)
        let result = try run(
            "/bin/bash",
            [fixture.script.path, "--output", out.path],
            environment: ["PATH": "/usr/bin:/bin", "HOME": scratch.path]
        )
        XCTAssertEqual(result.status, 0, result.output)

        let recorded = try String(contentsOf: calls, encoding: .utf8).components(separatedBy: "\n")
        XCTAssertEqual(recorded.filter { $0.hasPrefix("strip ") }, [], "strip must not run on non-Mach-O stubs: \(recorded)")
        let bundled = out.appendingPathComponent("Insomnia.app/Contents/MacOS/Insomnia")
        XCTAssertEqual(try String(contentsOf: bundled, encoding: .utf8), stubText)
    }

    /// A real `strip -x` failure on an actual Mach-O binary must fail
    /// `build-app.sh` before `codesign` runs.
    func testBuildAppFailsWhenStripFailsOnMachOBinary() throws {
        let builtBinary = try builtInsomniaExecutable()
        let calls = scratch.appendingPathComponent("calls.log")
        let failingStrip = try writeFake("strip", """
        printf 'strip %s\\n' "$*" >> "\(calls.path)"
        echo "strip: simulated failure" >&2
        exit 1
        """)
        let fakeCodesign = try writeFake("codesign", """
        printf 'codesign %s\\n' "$*" >> "\(calls.path)"
        exit 0
        """)
        let fixture = try makeFixture(
            stagedBinary: { target in
                try fm.copyItem(at: builtBinary, to: target)
            },
            backstopBody: "#!/bin/bash\nexit 0\n",
            extraToolPatches: [
                "STRIP": failingStrip.path,
                "CODESIGN": fakeCodesign.path,
            ]
        )

        let out = scratch.appendingPathComponent("out", isDirectory: true)
        let result = try run(
            "/bin/bash",
            [fixture.script.path, "--output", out.path],
            environment: ["PATH": "/usr/bin:/bin", "HOME": scratch.path]
        )
        XCTAssertEqual(result.status, 1, result.output)
        XCTAssertTrue(result.output.contains("strip: simulated failure"), result.output)

        let recorded = try String(contentsOf: calls, encoding: .utf8).components(separatedBy: "\n")
        XCTAssertEqual(recorded.filter { $0.hasPrefix("strip ") }.count, 1, "\(recorded)")
        XCTAssertEqual(recorded.filter { $0.hasPrefix("codesign ") }, [], "codesign must not run after strip fails: \(recorded)")
    }

    // MARK: - Helpers

    private func builtInsomniaExecutable() throws -> URL {
        let binary = Bundle(for: Self.self).bundleURL
            .deletingLastPathComponent()
            .appendingPathComponent("Insomnia")
        return try XCTUnwrap(
            fm.isExecutableFile(atPath: binary.path) ? binary : nil,
            "Build the Insomnia product before running build-app strip tests; expected \(binary.path)"
        )
    }

    private func writeFake(_ name: String, _ body: String) throws -> URL {
        let bin = scratch.appendingPathComponent("bin", isDirectory: true)
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        let url = bin.appendingPathComponent(name)
        try TestScripts.write("#!/bin/bash\n" + body + "\n", to: url)
        return url
    }

    private func makeFixture(
        stagedBinary: (URL) throws -> Void,
        backstopBody: String,
        extraToolPatches: [String: String]
    ) throws -> (script: URL, sourceBinary: URL) {
        let checkout = scratch.appendingPathComponent("checkout", isDirectory: true)
        let binroot = scratch.appendingPathComponent("binroot", isDirectory: true)
        for dir in [checkout.appendingPathComponent("scripts"), checkout.appendingPathComponent("Resources"), binroot] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        for name in ["Info.plist", "AppIcon.icns"] {
            try fm.copyItem(
                at: Self.repoRoot.appendingPathComponent("Resources/\(name)"),
                to: checkout.appendingPathComponent("Resources/\(name)")
            )
        }
        try TestScripts.write(backstopBody, to: checkout.appendingPathComponent("scripts/backstop.sh"))

        let sourceBinary = binroot.appendingPathComponent("Insomnia")
        try stagedBinary(sourceBinary)

        let fakeSwift = try writeFake("swift", """
        for a in "$@"; do [[ "$a" == --show-bin-path ]] && { echo "\(binroot.path)"; exit 0; }; done
        exit 0
        """)

        var patches = ["SWIFT": fakeSwift.path]
        for (k, v) in extraToolPatches { patches[k] = v }

        var lines = try String(contentsOf: Self.repoRoot.appendingPathComponent("scripts/build-app.sh"), encoding: .utf8)
            .components(separatedBy: "\n")
        for (name, value) in patches {
            let hits = lines.indices.filter { lines[$0].hasPrefix("\(name)=") }
            XCTAssertEqual(hits.count, 1, "build-app.sh must have exactly one \(name)= line")
            lines[hits[0]] = "\(name)='\(value)'"
        }

        let script = checkout.appendingPathComponent("scripts/build-app.sh")
        try lines.joined(separator: "\n").write(to: script, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return (script, sourceBinary)
    }

    private func symbolCount(of binary: URL) throws -> Int {
        let result = try run("/usr/bin/nm", [binary.path])
        XCTAssertEqual(result.status, 0, result.output)
        return result.output.components(separatedBy: "\n").filter { !$0.isEmpty }.count
    }

    private func run(
        _ executable: String,
        _ arguments: [String],
        environment: [String: String]? = nil
    ) throws -> (status: Int32, output: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = arguments
        if let environment { p.environment = environment }
        let outURL = scratch.appendingPathComponent("cmd-\(UUID().uuidString).out")
        fm.createFile(atPath: outURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: outURL)
        defer { try? handle.close() }
        p.standardOutput = handle
        p.standardError = handle
        let childExit = ProcessExit(p)
        try p.run()
        childExit.wait()
        let output = (try? String(contentsOf: outURL, encoding: .utf8)) ?? ""
        return (p.terminationStatus, output)
    }
}
