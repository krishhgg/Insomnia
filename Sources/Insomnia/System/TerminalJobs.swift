import Darwin
import Foundation

/// One process as the kernel lists it. Read for every user in one call.
struct ProcessRow: Sendable, Equatable {
    var pid: pid_t
    var parent: pid_t
    var group: pid_t
    /// The process group in the foreground of its terminal.
    var foreground: pid_t
    /// "ttys003", or nil without a terminal.
    var tty: String?
    var start: Date
    var name: String

    static func all() -> [ProcessRow] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0 else { return [] }
        // Room for processes started between the two calls.
        var list = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride + 64)
        size = list.count * MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 3, &list, &size, nil, 0) == 0 else { return [] }
        return list.prefix(size / MemoryLayout<kinfo_proc>.stride).map { info in
            var comm = info.kp_proc.p_comm
            let name = withUnsafeBytes(of: &comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            let time = info.kp_proc.p_un.__p_starttime
            let device = info.kp_eproc.e_tdev
            return ProcessRow(
                pid: info.kp_proc.p_pid, parent: info.kp_eproc.e_ppid, group: info.kp_eproc.e_pgid,
                foreground: info.kp_eproc.e_tpgid,
                tty: device == -1 ? nil : devname(device, S_IFCHR).map { String(cString: $0) },
                start: Date(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_usec) / 1e6), name: name)
        }
    }
}

/// CPU seconds used and bytes written so far, and the arguments, of one of
/// the user's own processes. Nil for another user's, such as `sudo`.
enum ProcessUsage {
    static func read(_ pid: pid_t) -> (cpu: Double, written: UInt64)? {
        var info = rusage_info_v2()
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
        }
        guard status == 0 else { return nil }
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        let ticks = Double(info.ri_user_time + info.ri_system_time)
        return (ticks * Double(base.numer) / Double(max(base.denom, 1)) / 1e9, info.ri_diskio_byteswritten)
    }

    static func arguments(_ pid: pid_t) -> [String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return nil }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &bytes, &size, nil, 0) == 0, size > 4 else { return nil }
        let count = Int(bytes.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        // argc, the executable's path, padding zeros, then the arguments.
        var rest = bytes[4..<size].drop { $0 != 0 }.drop { $0 == 0 }
        var out: [String] = []
        while out.count < count, !rest.isEmpty {
            let word = rest.prefix { $0 != 0 }
            out.append(String(decoding: word, as: UTF8.self))
            rest = rest.dropFirst(word.count + 1)
        }
        return out
    }
}

/// Commands running in the foreground of a terminal: `npm install`, `brew
/// upgrade`, a build. A program that waits for the user (an editor, a shell,
/// `ssh`) is not one, and a command counts only while it does something, so
/// a dev server left open does not keep the Mac awake.
struct TerminalJobs {
    /// Nothing done for this long: idle.
    static let quietAfter: TimeInterval = 3 * 60
    /// The share of one core that counts as doing something.
    static let busyShare = 0.003
    static let busyBytes: UInt64 = 100_000

    static let shells: Set<String> = ["zsh", "bash", "sh", "fish", "dash", "ksh", "tcsh", "csh", "nu", "pwsh"]
    /// Run a script named by their first argument.
    static let interpreters: Set<String> = ["node", "python", "python3", "ruby", "perl", "php", "bun", "deno"]
    static let interactive: Set<String> = [
        "claude", "codex", "opencode", "gemini", "aider", "cursor-agent", "login", "caffeinate",
        "vim", "nvim", "vi", "nano", "emacs", "hx", "less", "more", "man", "ssh", "mosh", "mosh-client", "tmux", "screen",
        "zellij", "top", "htop", "btop", "watch", "tail", "fzf", "lazygit", "irb", "psql", "mysql", "sqlite3", "redis-cli",
    ]

    private struct Seen {
        var start: Date
        var lastActive: Date
        var read: Date
        var cpu: Double
        var written: UInt64
        var tree: Set<pid_t>
        var title: String?
    }

    private var seen: [pid_t: Seen] = [:]

    mutating func read(
        now: Date,
        table: [ProcessRow],
        usage: (pid_t) -> (cpu: Double, written: UInt64)? = ProcessUsage.read,
        arguments: (pid_t) -> [String]? = ProcessUsage.arguments
    ) -> [AgentSession] {
        let jobs = table.filter { $0.tty != nil && $0.pid == $0.group && $0.group == $0.foreground }
        let children = Dictionary(grouping: table, by: \.parent)
        var next: [pid_t: Seen] = [:]
        for job in jobs {
            var tree: Set<pid_t> = [job.pid]
            var queue = [job.pid]
            while let pid = queue.popLast() {
                for child in children[pid] ?? [] where tree.insert(child.pid).inserted { queue.append(child.pid) }
            }
            let readings = tree.map(usage)
            let cpu = readings.reduce(0) { $0 + ($1?.cpu ?? 0) }
            let written = readings.reduce(0) { $0 &+ ($1?.written ?? 0) }
            var entry: Seen
            if let old = seen[job.pid], old.start == job.start {
                entry = old
                let elapsed = max(now.timeIntervalSince(old.read), 0.1)
                // A process of another user cannot be measured; it counts.
                if old.tree != tree || readings.contains(where: { $0 == nil })
                    || (cpu - old.cpu) / elapsed >= Self.busyShare
                    || written > old.written + Self.busyBytes {
                    entry.lastActive = now
                }
            } else {
                entry = Seen(
                    start: job.start, lastActive: job.start, read: now, cpu: cpu, written: written, tree: tree,
                    title: Self.title(name: job.name, arguments: arguments(job.pid)))
            }
            entry.read = now
            entry.cpu = cpu
            entry.written = written
            entry.tree = tree
            next[job.pid] = entry
        }
        seen = next
        return next.sorted { $0.value.start < $1.value.start }.compactMap { pid, entry in
            guard let title = entry.title else { return nil }
            let busy = now.timeIntervalSince(entry.lastActive) < Self.quietAfter
            return AgentSession(
                id: "terminal:\(pid)", tool: .terminal, title: title, state: busy ? .working : .idle,
                since: entry.start, pid: pid)
        }
    }

    /// "npm install", or nil for a program that waits for the user. Only the
    /// command and its subcommand: the rest can hold a password.
    static func title(name: String, arguments: [String]?) -> String? {
        // Another user's process, such as `sudo`, hides its arguments.
        guard var words = arguments, let first = words.first else {
            return shells.contains(name) || interactive.contains(name) ? nil : name
        }
        // npm rewrites its first argument to "npm install".
        if first.contains(" "), words.dropFirst().allSatisfy(\.isEmpty) { words = first.split(separator: " ").map(String.init) }
        func base(_ word: String) -> String {
            let last = (word as NSString).lastPathComponent
            return last.hasPrefix("-") ? String(last.dropFirst()) : last
        }
        var command = base(words[0])
        var rest = Array(words.dropFirst())
        if shells.contains(command) || interpreters.contains(command) || command.hasPrefix("python3.") || command == "Python" {
            // Without a script it is a prompt.
            guard let script = rest.firstIndex(where: { !$0.hasPrefix("-") && !$0.isEmpty }) else { return nil }
            if rest[..<script].contains("-c") || rest[..<script].contains("-e") { return command }
            command = base(rest[script])
            rest = Array(rest[(script + 1)...])
        }
        guard !command.isEmpty, !interactive.contains(command) else { return nil }
        if let sub = rest.first, sub.count <= 20, sub.range(of: "^[a-z][a-z0-9:-]*$", options: .regularExpression) != nil {
            return "\(command) \(sub)"
        }
        return command
    }
}
