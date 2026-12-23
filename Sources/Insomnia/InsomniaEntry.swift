import Foundation

/// Entry point called by the thin `InsomniaMain` executable target.
///
/// One-shot command-line modes are answered here before AppKit or SwiftUI
/// start: the recovery agent's backstop mode execs the verified script (see
/// `BackstopCommand`), `backstop.sh` borrows the app's kernel-level identity
/// check (see `ResumeFrozenCommand`), which ends itself when its lifetime is
/// up, and scripts drive the running app's session (see `SessionCommandLine`).
/// Anything else starts the menu bar app.
@MainActor
package enum InsomniaEntry {
    package static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if let status = BackstopCommand.run(arguments) {
            exit(status)
        }
        if let output = ResumeFrozenCommand.run(arguments, endAfter: ResumeFrozenCommand.endProcess) {
            for line in output.lines { print(line) }
            exit(output.status)
        }
        if let output = SessionCommandLine.run(arguments) {
            for line in output.lines { print(line) }
            exit(output.status)
        }
        InsomniaApp.main()
    }
}
