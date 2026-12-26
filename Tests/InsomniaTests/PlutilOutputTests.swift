import XCTest
@testable import Insomnia

/// macOS 15's plutil prints a missing key's error to stdout. The scripts must
/// not read it as the value: the recovery agent looped on it for ever.
final class PlutilOutputTests: XCTestCase {
    private func run(_ script: String, _ body: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let fake = folder.appendingPathComponent("plutil")
        try "#!/bin/bash\nexec /usr/bin/plutil \"$@\" 2>&1\n".write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        let json = folder.appendingPathComponent("a.json")
        try #"{"name":"value","list":[1]}"#.write(to: json, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-c", """
        PLUTIL="$1"; F="$2"
        eval "$(sed -nE '/^(extract|extract_json|type_of|plist_raw)\\(\\)/,/^}/p' "$3")"
        \(body)
        """, "test", fake.path, json.path, root.appendingPathComponent("scripts/\(script)").path]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    func testRecoveryScriptsReadAMissingKeyAsAbsent() throws {
        let body = """
        echo "$(extract "$F" name)|$(extract "$F" gone || echo missing)|$(extract_json "$F" list)|$(extract_json "$F" gone || echo missing)|$(type_of "$F" list)|$(type_of "$F" list.1)"
        """
        for script in ["backstop.sh", "uninstall.sh"] {
            XCTAssertEqual(try run(script, body), "value|missing|[1]|missing|array|\n", script)
        }
    }

    func testTheInstallerReadsAMissingKeyAsAbsent() throws {
        XCTAssertEqual(try run("install.sh", #"echo "$(plist_raw name "$F")|$(plist_raw gone "$F")|""#), "value||\n")
    }
}
