import AppKit

/// The parts of the right-click menu that do something in one click: start,
/// add time, keep awake until a time, and the switches people reach for
/// most. Pure data, so the choices can be checked without a menu bar;
/// `insert` is the only part that touches AppKit.
enum QuickMenu {
    enum Action: Equatable {
        /// Start a session of this length.
        case start(TimeInterval)
        /// Add this much to the running session.
        case add(TimeInterval)
        /// Start a session, or extend the running one, to end at this time.
        case until(Date)
        /// Open the time fields, to type a length.
        case typeLength
        /// A fact in the Status submenu; it does nothing.
        case none
        case toggle(Option)
        case style(Config.MenuBarMode)
        case appearance(Config.Appearance)
    }

    /// A switch in the Options submenu. Settings has each one too.
    enum Option: CaseIterable {
        case startWithClick, endWithClick, endWithEye, shortcut
        case keepScreenOn, showCountdown, showEndTime, sounds
        case mute, lowPower, lock

        var title: String {
            switch self {
            case .startWithClick: "Start with one click"
            case .endWithClick: "End with one click on \u{2715}"
            case .endWithEye: "End by clicking the eye"
            case .shortcut: "Keyboard shortcut \(GlobalShortcut.label)"
            case .keepScreenOn: "Keep the screen on and unlocked"
            case .showCountdown: "Show the countdown"
            case .showEndTime: "Show the end time instead of the time left"
            case .sounds: "Play sounds"
            case .mute: "Mute when the lid closes"
            case .lowPower: "Low Power Mode when the lid closes"
            case .lock: "Lock the screen when the lid closes"
            }
        }

        func isOn(_ config: Config) -> Bool {
            switch self {
            case .startWithClick: config.oneClickStart
            case .endWithClick: config.oneClickEnd
            case .endWithEye: config.eyeEndsSession
            case .shortcut: config.globalShortcut
            case .keepScreenOn: config.keepScreenAwake
            case .showCountdown: config.showMenuBarCountdown
            case .showEndTime: config.countdownStyle == .endTime
            case .sounds: config.sessionSounds
            case .mute: config.muteOnLidClose
            case .lowPower: config.lowPowerOnLidClose
            case .lock: config.lockScreenOnLidClose
            }
        }

        func flip(_ config: inout Config) {
            switch self {
            case .startWithClick: config.oneClickStart.toggle()
            case .endWithClick: config.oneClickEnd.toggle()
            case .endWithEye: config.eyeEndsSession.toggle()
            case .shortcut: config.globalShortcut.toggle()
            case .keepScreenOn: config.keepScreenAwake.toggle()
            case .showCountdown: config.showMenuBarCountdown.toggle()
            case .showEndTime: config.countdownStyle = config.countdownStyle == .endTime ? .remaining : .endTime
            case .sounds: config.sessionSounds.toggle()
            case .mute: config.muteOnLidClose.toggle()
            case .lowPower: config.lowPowerOnLidClose.toggle()
            case .lock: config.lockScreenOnLidClose.toggle()
            }
        }

        /// Whether the switch does anything in the style in use.
        func applies(_ config: Config) -> Bool {
            switch self {
            case .startWithClick: config.menuBarMode != .minimal
            // With the eye ending the session, Pills shows no ring.
            case .endWithClick: config.menuBarMode != .minimal && !(config.menuBarMode == .pills && config.eyeEndsSession)
            case .endWithEye: config.menuBarMode == .pills || config.menuBarMode == .compact
            default: true
            }
        }
    }

    enum Entry: Equatable {
        case separator
        case item(title: String, action: Action, isOn: Bool = false, isEnabled: Bool = true, showsShortcut: Bool = false)
        case submenu(title: String, entries: [Entry], isEnabled: Bool = true)
    }

    static let addChoices: [TimeInterval] = [15 * 60, 30 * 60, 3600]

    /// The menu's items without the machine's facts, which go to the Status
    /// submenu: the menu opens on what can be done. The time left, the
    /// warnings and their actions stay.
    static func withoutFacts(_ items: [StatusMenu.Item]) -> (items: [StatusMenu.Item], facts: [String]) {
        let moves = { (item: StatusMenu.Item) in item.kind == .info && !item.title.hasPrefix(StatusMenu.remainingPrefix) }
        var kept = items.filter { !moves($0) }
        if kept.first?.kind == .separator { kept.removeFirst() }
        return (kept, items.filter(moves).map(\.title))
    }

    static func facts(_ facts: [String]) -> [Entry] {
        facts.isEmpty ? [] : [.submenu(title: "Status", entries: facts.map { .item(title: $0, action: .none, isEnabled: false) })]
    }

    /// What starts a session, or with one running (`endsAt`), what adds to it.
    static func session(
        endsAt: Date?, config: Config, isEnabled: Bool, now: Date,
        calendar: Calendar = .autoupdatingCurrent, locale: Locale = .autoupdatingCurrent
    ) -> [Entry] {
        let times = untilChoices(after: max(now, endsAt ?? now), now: now, calendar: calendar).map {
            Entry.item(title: timeTitle($0, now: now, calendar: calendar, locale: locale), action: .until($0))
        }
        // Minimal has no time fields to open.
        let typed: [Entry] = config.menuBarMode == .minimal
            ? [] : [.separator, .item(title: "Other length\u{2026}", action: .typeLength)]
        if endsAt != nil {
            return [
                .submenu(
                    title: "Add time",
                    entries: Set(addChoices + lengths(config)).sorted().map {
                        .item(title: SettingsView.lengthLabel($0, locale: locale), action: .add($0))
                    } + typed,
                    isEnabled: isEnabled),
                .submenu(title: "Keep awake until", entries: times, isEnabled: isEnabled),
            ]
        }
        return [
            .item(
                title: "Start \(SettingsView.lengthLabel(config.defaultPreset, locale: locale))",
                action: .start(config.defaultPreset), isEnabled: isEnabled, showsShortcut: config.globalShortcut),
            .submenu(
                title: "Keep awake for",
                entries: lengths(config).map {
                    .item(title: SettingsView.lengthLabel($0, locale: locale), action: .start($0))
                } + typed,
                isEnabled: isEnabled),
            .submenu(title: "Keep awake until", entries: times, isEnabled: isEnabled),
        ]
    }

    static func options(_ config: Config) -> [Entry] {
        func items(_ options: [Option]) -> [Entry] {
            options.filter { $0.applies(config) }.map {
                .item(title: $0.title, action: .toggle($0), isOn: $0.isOn(config))
            }
        }
        return [
            .submenu(
                title: "Options",
                entries: items([.startWithClick, .endWithClick, .endWithEye, .shortcut]) + [.separator]
                    + items([.keepScreenOn, .showCountdown, .showEndTime, .sounds]) + [.separator]
                    + items([.mute, .lowPower, .lock]) + [.separator, .submenu(
                title: "Menu bar style",
                entries: Config.MenuBarMode.allCases.map {
                    .item(title: SettingsView.styleName($0), action: .style($0), isOn: $0 == config.menuBarMode)
                }), .submenu(
                title: "Appearance",
                entries: Config.Appearance.allCases.map {
                    .item(title: $0.title, action: .appearance($0), isOn: $0 == config.appearance)
                })]),
        ]
    }

    /// The user's lengths a session can have, shortest first.
    private static func lengths(_ config: Config) -> [TimeInterval] {
        Set(config.presets).filter { $0.isFinite && $0 >= 60 && $0 <= config.maxDuration }.sorted()
    }

    /// The next eight whole hours at least a quarter of an hour after
    /// `start`, then the first 9 AM on a later day if they stop short of it.
    static func untilChoices(after start: Date, now: Date, calendar: Calendar) -> [Date] {
        var out: [Date] = []
        var from = start.addingTimeInterval(15 * 60 - 1)
        while out.count < 8,
              let next = calendar.nextDate(after: from, matching: DateComponents(minute: 0, second: 0), matchingPolicy: .nextTime) {
            out.append(next)
            from = next
        }
        if let last = out.last,
           let morning = calendar.nextDate(after: start, matching: DateComponents(hour: 9, minute: 0, second: 0), matchingPolicy: .nextTime),
           morning > last {
            out.append(morning)
        }
        return out
    }

    /// "6:00 PM", "Tomorrow 1:00 AM", "Fri 3:00 PM", and with the date from
    /// a week on.
    static func timeTitle(_ date: Date, now: Date, calendar: Calendar, locale: Locale) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        let time = date.formatted(style)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        if days <= 0 { return time }
        if days == 1 { return "Tomorrow \(time)" }
        style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).weekday(.abbreviated)
        if days >= 7 { style = style.month(.abbreviated).day() }
        return "\(date.formatted(style)) \(time)"
    }

    // MARK: AppKit

    /// An action an `NSMenuItem` can carry.
    final class Box: NSObject {
        let action: Action
        init(_ action: Action) { self.action = action }
    }

    /// Put the session entries below End session, and the options above
    /// Settings. `items` is the list `menu` was built from, one to one.
    @MainActor
    static func insert(
        session: [Entry], options: [Entry], into menu: NSMenu, items: [StatusMenu.Item],
        shortcutOnEnd: Bool, target: AnyObject, selector: Selector
    ) {
        guard let settings = items.firstIndex(where: { $0.kind == .settings }) else { return }
        let end = items.firstIndex { $0.kind == .endSession }
        for entry in ([.separator] + options + [.separator]).reversed() {
            menu.insertItem(item(entry, target: target, selector: selector), at: settings)
        }
        if let end, shortcutOnEnd { GlobalShortcut.show(on: menu.items[end]) }
        for entry in session.reversed() {
            menu.insertItem(item(entry, target: target, selector: selector), at: end.map { $0 + 1 } ?? settings)
        }
    }

    @MainActor
    private static func item(_ entry: Entry, target: AnyObject, selector: Selector) -> NSMenuItem {
        switch entry {
        case .separator:
            return .separator()
        case let .item(title, action, isOn, isEnabled, showsShortcut):
            let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
            item.target = target
            item.representedObject = Box(action)
            item.state = isOn ? .on : .off
            item.isEnabled = isEnabled
            if showsShortcut { GlobalShortcut.show(on: item) }
            return item
        case let .submenu(title, entries, isEnabled):
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: title)
            submenu.autoenablesItems = false
            for entry in entries { submenu.addItem(self.item(entry, target: target, selector: selector)) }
            item.submenu = submenu
            item.isEnabled = isEnabled
            return item
        }
    }
}
