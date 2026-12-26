import Foundation
import Observation

/// What happened between a lid close and the next open.
struct LidRecap: Equatable, Sendable {
    var closed: Date
    var opened: Date
    var finished: [String]
    var needsYou: [String]
    var working: [String]
    var batteryFrom: Int?
    var batteryTo: Int?
    /// The longest Wi-Fi outage noticed, if any.
    var outage: TimeInterval?
}

/// Today's work, second by second, and the recap after a lid close. Kept in
/// Insomnia's own folder, one small file a day.
@MainActor
@Observable
final class ActivityLog {
    struct Entry: Codable, Equatable, Sendable, Identifiable {
        var tool: AgentSession.Tool
        var title: String
        var seconds: TimeInterval
        var last: Date
        var id: String { "\(tool.rawValue)|\(title)" }
    }

    struct Day: Codable, Equatable, Sendable {
        var day: String
        /// Time with anything at all working.
        var seconds: TimeInterval = 0
        /// Battery points used while something worked on battery.
        var battery: Int = 0
        var entries: [Entry] = []
    }

    /// A longer gap between two looks is a Mac that slept, not work.
    static let longestStep: TimeInterval = 45
    static let saveEvery: TimeInterval = 60
    static let keepDays = 30
    /// A shorter close is not worth a recap.
    static let recapAfter: TimeInterval = 60

    private(set) var today: Day
    var recap: LidRecap?
    @ObservationIgnored var onRecap: (@MainActor () -> Void)?

    @ObservationIgnored private let folder: URL
    @ObservationIgnored private var lastLook: Date?
    @ObservationIgnored private var lastWorking: [AgentSession] = []
    @ObservationIgnored private var lastBattery: Int?
    @ObservationIgnored private var lastSave = Date.distantPast
    @ObservationIgnored private var closedAt: (date: Date, battery: Int?, outage: TimeInterval?)?
    @ObservationIgnored private var workedWhileClosed: [String: String] = [:]

    init(folder: URL, now: Date = Date()) {
        self.folder = folder
        let name = Self.name(now)
        let data = try? Data(contentsOf: folder.appendingPathComponent("\(name).json"))
        today = data.flatMap { try? JSONDecoder().decode(Day.self, from: $0) } ?? Day(day: name)
        prune(now: now)
    }

    static func label(_ s: AgentSession) -> String { s.title ?? s.tool.name }

    func record(_ sessions: [AgentSession], battery: Int?, charging: Bool, lidClosed: Bool, outage: TimeInterval?, now: Date = Date()) {
        let working = sessions.filter { $0.state == .working }
        if Self.name(now) != today.day {
            save()
            today = Day(day: Self.name(now))
            prune(now: now)
        }
        let step = lastLook.map { now.timeIntervalSince($0) } ?? 0
        if step > 0, step <= Self.longestStep, !lastWorking.isEmpty {
            var day = today
            day.seconds += step
            // Two sessions of one name share a row, counted once.
            for (key, s) in Dictionary(lastWorking.map { ("\($0.tool.rawValue)|\(Self.label($0))", $0) }, uniquingKeysWith: { a, _ in a }) {
                if let i = day.entries.firstIndex(where: { $0.id == key }) {
                    day.entries[i].seconds += step
                    day.entries[i].last = now
                } else {
                    day.entries.append(Entry(tool: s.tool, title: Self.label(s), seconds: step, last: now))
                }
            }
            if !charging, let before = lastBattery, let battery, battery < before { day.battery += before - battery }
            today = day
        }
        lastLook = now
        lastWorking = working
        lastBattery = battery
        followLid(sessions, working: working, battery: battery, closed: lidClosed, outage: outage, now: now)
        if now.timeIntervalSince(lastSave) >= Self.saveEvery, !today.entries.isEmpty { save(now: now) }
    }

    private func followLid(_ sessions: [AgentSession], working: [AgentSession], battery: Int?, closed: Bool, outage: TimeInterval?, now: Date) {
        if closed {
            if closedAt == nil {
                closedAt = (now, battery, outage)
                workedWhileClosed = [:]
            }
            for s in working { workedWhileClosed[s.id] = Self.label(s) }
            return
        }
        guard let start = closedAt else { return }
        closedAt = nil
        guard now.timeIntervalSince(start.date) >= Self.recapAfter, !workedWhileClosed.isEmpty else { return }
        let state = Dictionary(sessions.map { ($0.id, $0.state) }, uniquingKeysWith: { a, _ in a })
        func names(_ match: (AgentSession.State?) -> Bool) -> [String] {
            workedWhileClosed.filter { match(state[$0.key]) }.values.sorted()
        }
        recap = LidRecap(
            closed: start.date, opened: now,
            finished: names { $0 == nil || $0 == .idle }, needsYou: names { $0 == .needsYou }, working: names { $0 == .working },
            batteryFrom: start.battery, batteryTo: battery, outage: outage == start.outage ? nil : outage)
        onRecap?()
    }

    func save(now: Date = Date()) {
        guard !today.entries.isEmpty else { return }
        lastSave = now
        do {
            try FileManager.default.createDirectory(
                at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(today).write(to: folder.appendingPathComponent("\(today.day).json"), options: .atomic)
        } catch {
            Log.error("activity: could not save today: \(error.localizedDescription)")
        }
    }

    private func prune(now: Date) {
        guard let oldest = Calendar.current.date(byAdding: .day, value: -Self.keepDays, to: now).map(Self.name) else { return }
        for file in ClaudeSessions.jsonFiles(in: folder) {
            let name = file.deletingPathExtension().lastPathComponent
            guard name.range(of: "^\\d{4}-\\d{2}-\\d{2}$", options: .regularExpression) != nil, name < oldest else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    static func name(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}
