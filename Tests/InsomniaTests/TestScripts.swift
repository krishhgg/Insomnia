import CryptoKit
import Darwin
import Foundation

/// Writes the shell scripts tests author: fakes of system tools, stand-in
/// backstops and app binaries, wrappers. A broken fake makes a test fail, or
/// pass, for the wrong reason (a fake gh that used `$10`, which bash reads
/// as `${1}0`, faked 16 failures on #51), so every one goes through here
/// and CI runs ShellCheck over them.
///
/// When INSOMNIA_TEST_SCRIPT_DUMP names a folder, each script is also copied
/// there, once per distinct text. UUIDs (the per-test temp folders) are
/// replaced with zeros first, so a fake that every fixture writes lands
/// once. A copy is named after the script and a hash of that text, and
/// index.tsv gives the source line that first wrote it. A script with no
/// `#!` line is one a test runs with /bin/bash, so its copy starts with a
/// `# shellcheck shell=bash` line.
///
/// Patched copies of the real scripts in scripts/, and harnesses built
/// from functions cut out of them, do not go through here; the ShellCheck
/// job lints the originals.
enum TestScripts {
    static let dumpKey = "INSOMNIA_TEST_SCRIPT_DUMP"

    /// Writes `text` to `url`, makes it executable (0755) unless the test
    /// runs it through an interpreter, and copies it to the dump folder.
    static func write(
        _ text: String, to url: URL, executable: Bool = true,
        file: StaticString = #fileID, line: UInt = #line
    ) throws {
        try text.write(to: url, atomically: true, encoding: .utf8)
        if executable {
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        try dump(text, name: url.lastPathComponent, source: "\(file):\(line)")
    }

    private static let lock = NSLock()
    private static let uuid = try! NSRegularExpression(
        pattern: "[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}")

    private static func dump(_ text: String, name: String, source: String) throws {
        guard let raw = ProcessInfo.processInfo.environment[dumpKey], !raw.isEmpty else { return }
        let dir = URL(fileURLWithPath: raw, isDirectory: true)
        let normalized = uuid.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text),
            withTemplate: "00000000-0000-0000-0000-000000000000")
        let lintable = normalized.hasPrefix("#!") ? normalized : "# shellcheck shell=bash\n" + normalized
        let hash = SHA256.hash(data: Data(lintable.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
        let copy = dir.appendingPathComponent("\(name)-\(hash)")

        lock.lock()
        defer { lock.unlock() }
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        // Coordinate across concurrent xctest worker processes so index.tsv
        // is never truncated or duplicated.
        let lockPath = dir.appendingPathComponent(".dump.lock").path
        let lockFD = open(lockPath, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard lockFD >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        defer {
            _ = flock(lockFD, LOCK_UN)
            close(lockFD)
        }
        while flock(lockFD, LOCK_EX) != 0 {
            if errno == EINTR { continue }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }

        guard !fm.fileExists(atPath: copy.path) else { return }
        // The index line goes first: a copy the index does not name would
        // never be linted, while an index line with no copy fails the lint.
        let indexPath = dir.appendingPathComponent("index.tsv").path
        let indexFD = open(indexPath, O_CREAT | O_WRONLY | O_APPEND | O_CLOEXEC, 0o644)
        guard indexFD >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        defer { close(indexFD) }
        let entry = Data("\(copy.lastPathComponent)\t\(source)\n".utf8)
        try entry.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var written = 0
            while written < rawBuf.count {
                let n = Darwin.write(indexFD, base.advanced(by: written), rawBuf.count - written)
                if n < 0 {
                    if errno == EINTR { continue }
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                }
                written += n
            }
        }
        try lintable.write(to: copy, atomically: true, encoding: .utf8)
    }
}
