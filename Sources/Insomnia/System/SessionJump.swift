import AppKit

/// Brings what a row stands for to the front: the agent's terminal tab, the
/// downloading file, the app.
@MainActor
enum SessionJump {
    static func open(_ session: AgentSession) {
        if let file = session.file {
            NSWorkspace.shared.activateFileViewerSelecting([file])
            return
        }
        let table = ProcessRow.all()
        let rows = Dictionary(table.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        // Codex does not write its process id; its one in a terminal is it.
        let found = session.pid ?? (session.tool == .codex ? table.first { $0.name.hasPrefix("codex") && $0.tty != nil }?.pid : nil)
        guard var pid = found else { return NSSound.beep() }
        let tty = rows[pid]?.tty
        var app: NSRunningApplication?
        for _ in 0..<32 where pid > 1 {
            if let running = NSRunningApplication(processIdentifier: pid), running.activationPolicy == .regular {
                app = running
                break
            }
            pid = rows[pid]?.parent ?? 0
        }
        guard let app else { return NSSound.beep() }
        app.activate()
        if let tty, let script = script(for: app.bundleIdentifier, tty: tty) { run(script) }
    }

    /// Selects the tab on `tty`. Other terminals have no way to ask, so only
    /// the app comes forward.
    static func script(for bundleID: String?, tty: String) -> String? {
        guard tty.range(of: "^ttys[0-9]+$", options: .regularExpression) != nil else { return nil }
        switch bundleID {
        case "com.apple.Terminal":
            return """
            tell application "Terminal"
              repeat with w in windows
                repeat with t in tabs of w
                  if tty of t is "/dev/\(tty)" then
                    set selected of t to true
                    set index of w to 1
                    return
                  end if
                end repeat
              end repeat
            end tell
            """
        case "com.googlecode.iterm2":
            return """
            tell application "iTerm2"
              repeat with w in windows
                repeat with t in tabs of w
                  repeat with s in sessions of t
                    if tty of s is "/dev/\(tty)" then
                      select w
                      select t
                      select s
                      return
                    end if
                  end repeat
                end repeat
              end repeat
            end tell
            """
        default:
            return nil
        }
    }

    /// In its own process: macOS may first ask whether Insomnia may control
    /// the terminal, and that must not hang the menu bar.
    private static func run(_ script: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { Log.error("jump: \(error.localizedDescription)") }
    }
}
