import SwiftUI

/// What the work window reads: live sessions and today's log.
@MainActor
final class WorkFeed {
    let monitor: AgentMonitor
    let log: ActivityLog

    init(monitor: AgentMonitor, log: ActivityLog) {
        self.monitor = monitor
        self.log = log
    }
}

/// The top of the popover: the recap after a lid close, a card for
/// everything that works now, and today so far.
struct WorkPanel: View {
    let sessions: [AgentSession]
    let today: ActivityLog.Day
    let recap: LidRecap?
    let dismissRecap: () -> Void
    let open: (AgentSession) -> Void
    /// Off while the popover is closed, so nothing ticks behind it.
    var live = true
    @State private var showsAll = false

    static let shownToday = 5

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.l) {
            if let recap { RecapCard(recap: recap, dismiss: dismissRecap) }
            VStack(alignment: .leading, spacing: DesignTokens.Space.s) {
                title("Now", "")
                if sessions.isEmpty {
                    Text("Nothing is running. Your Mac sleeps as usual.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    TimelineView(.periodic(from: .now, by: live ? 1 : 3600)) { context in
                        VStack(spacing: DesignTokens.Space.s) {
                            ForEach(AgentMonitor.ordered(sessions)) { session in
                                SessionCard(session: session, now: context.date) { open(session) }
                            }
                        }
                    }
                }
            }
            if !today.entries.isEmpty { todaySection }
        }
    }

    private func title(_ text: String, _ detail: String) -> some View {
        HStack {
            Text(text).font(.subheadline.weight(.semibold))
            Spacer()
            Text(detail).font(.caption).monospacedDigit().foregroundStyle(.secondary)
        }
    }

    private var todaySection: some View {
        let entries = today.entries.sorted { $0.seconds > $1.seconds }
        let longest = max(entries.first?.seconds ?? 1, 1)
        let battery = today.battery > 0 ? " \u{00B7} \(today.battery)% battery" : ""
        return VStack(alignment: .leading, spacing: DesignTokens.Space.s) {
            title("Today", Self.duration(today.seconds) + battery)
            ForEach(showsAll ? entries : Array(entries.prefix(Self.shownToday))) { entry in
                HStack(spacing: DesignTokens.Space.m) {
                    Image(systemName: entry.tool.symbol).foregroundStyle(entry.tool.color).font(.caption).frame(width: 16)
                    Text(entry.title).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: DesignTokens.Space.m)
                    Capsule().fill(Color.primary.opacity(0.08)).frame(width: 60, height: 4)
                        .overlay(alignment: .leading) {
                            Capsule().fill(entry.tool.color.opacity(0.8)).frame(width: max(4, 60 * entry.seconds / longest))
                        }
                    Text(Self.duration(entry.seconds)).monospacedDigit().foregroundStyle(.secondary).frame(width: 52, alignment: .trailing)
                }
                .font(.caption)
                .help("\(entry.tool.name): \(entry.title)")
            }
            if entries.count > Self.shownToday {
                Button(showsAll ? "Show less" : "Show \(entries.count - Self.shownToday) more") { showsAll.toggle() }
                    .buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// "45s", "12m", "2h 05m".
    static func duration(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m" }
        return "\(s / 3600)h " + String(format: "%02dm", s % 3600 / 60)
    }

    /// "0:07", "12:34", "2:05:09".
    static func clock(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        return s < 3600
            ? String(format: "%d:%02d", s / 60, s % 60)
            : String(format: "%d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60)
    }
}

extension AgentSession.Tool {
    var symbol: String {
        switch self {
        case .claude: "sparkle"
        case .codex: "chevron.left.forwardslash.chevron.right"
        case .opencode: "curlybraces"
        case .download: "arrow.down"
        case .terminal: "terminal.fill"
        case .app: "app.fill"
        }
    }

    var color: Color {
        switch self {
        case .claude: .orange
        case .codex: .teal
        case .opencode: .purple
        case .download: .blue
        case .terminal: .green
        case .app: .pink
        }
    }

    var jumpHelp: String {
        switch self {
        case .download: "Show in Finder"
        case .app: "Go to the app"
        case .claude, .codex, .opencode, .terminal: "Go to its terminal"
        }
    }
}

private struct SessionCard: View {
    let session: AgentSession
    let now: Date
    let open: () -> Void
    @State private var hovered = false

    var body: some View {
        let working = session.state == .working
        Button(action: open) {
            HStack(spacing: 10) {
                icon.frame(width: 28, height: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(session.title ?? session.tool.name)
                        .font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                    HStack(spacing: 4) {
                        Circle().fill(dot).frame(width: 6, height: 6)
                        Text("\(session.tool.name) \u{00B7} \(AgentMonitor.word(session))")
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                if let since = session.since, session.state != .idle {
                    Text(WorkPanel.clock(now.timeIntervalSince(since)))
                        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
                Image(systemName: "arrow.up.forward").font(.caption2.weight(.semibold)).foregroundStyle(.secondary).opacity(hovered ? 1 : 0.35)
            }
            .padding(DesignTokens.Space.m)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(hovered ? 0.12 : working ? 0.07 : 0.03)))
            .opacity(working || session.state == .needsYou ? 1 : 0.65)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(session.tool.jumpHelp)
    }

    private var dot: Color {
        switch session.state {
        case .working: .green
        case .needsYou: DesignTokens.Status.warning
        case .idle: .secondary
        }
    }

    @ViewBuilder private var icon: some View {
        if let id = session.bundleID {
            Image(nsImage: RunningApps.icon(for: id)).resizable()
        } else {
            RoundedRectangle(cornerRadius: 7, style: .continuous).fill(session.tool.color.gradient)
                .overlay { Image(systemName: session.tool.symbol).font(.system(size: 13, weight: .bold)).foregroundStyle(.white) }
        }
    }
}

private struct RecapCard: View {
    let recap: LidRecap
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.s) {
            HStack {
                Label("While the lid was closed", systemImage: "laptopcomputer").font(.callout.weight(.semibold))
                Spacer()
                Text(WorkPanel.duration(recap.opened.timeIntervalSince(recap.closed))).font(.caption).foregroundStyle(.secondary)
                Button(action: dismiss) { Image(systemName: "xmark").font(.caption2.weight(.bold)) }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Dismiss").accessibilityLabel("Dismiss")
            }
            line("checkmark.circle.fill", .green, "Finished", recap.finished)
            line("questionmark.circle.fill", DesignTokens.Status.warning, "Needs you", recap.needsYou)
            line("circle.dotted", .blue, "Still working", recap.working)
            HStack(spacing: DesignTokens.Space.l) {
                if let from = recap.batteryFrom, let to = recap.batteryTo {
                    Label("\(from)% \u{2192} \(to)%", systemImage: "battery.75percent")
                }
                if let outage = recap.outage {
                    Label("Wi-Fi was out for \(WorkPanel.duration(outage))", systemImage: "wifi.exclamationmark")
                } else {
                    Label("No Wi-Fi outage seen", systemImage: "wifi")
                }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.accentColor.opacity(0.14)))
    }

    @ViewBuilder private func line(_ symbol: String, _ color: Color, _ word: String, _ names: [String]) -> some View {
        if !names.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Space.s) {
                Image(systemName: symbol).foregroundStyle(color)
                Text("\(word): \(names.joined(separator: ", "))").lineLimit(3).fixedSize(horizontal: false, vertical: true)
            }
            .font(.caption)
        }
    }
}
