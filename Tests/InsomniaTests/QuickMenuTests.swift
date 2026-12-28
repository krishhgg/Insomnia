import AppKit
import XCTest
@testable import Insomnia

@MainActor
final class QuickMenuTests: XCTestCase {
    private let locale = Locale(identifier: "en_US")
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }

    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    func testUntilChoicesAreWholeHoursThenTheNextMorning() {
        let now = date(24, 16, 50)
        let choices = QuickMenu.untilChoices(after: now, now: now, calendar: calendar)
        // 5 PM is ten minutes away, too close to be worth offering.
        XCTAssertEqual(choices, (18...23).map { date(24, $0) } + [date(25, 0), date(25, 1), date(25, 9)])
    }

    func testTimeTitlesNameTheDay() {
        let now = date(24, 16, 50)
        func title(_ date: Date) -> String {
            QuickMenu.timeTitle(date, now: now, calendar: calendar, locale: locale)
                .replacingOccurrences(of: "\u{202F}", with: " ")
        }
        XCTAssertEqual(title(date(24, 18)), "6:00 PM")
        XCTAssertEqual(title(date(25, 9)), "Tomorrow 9:00 AM")
        XCTAssertEqual(title(date(26, 9)), "Sat 9:00 AM")
        XCTAssertEqual(title(date(31, 9)), "Thu, Dec 31 9:00 AM")
    }

    func testIdleStartsAndRunningAdds() {
        let config = Config()
        let now = date(24, 16, 50)
        let idle = QuickMenu.session(endsAt: nil, config: config, isEnabled: true, now: now, calendar: calendar, locale: locale)
        XCTAssertEqual(idle.first, .item(title: "Start 4 hours", action: .start(4 * 3600), showsShortcut: true))
        let running = QuickMenu.session(endsAt: date(24, 20, 50), config: config, isEnabled: true, now: now, calendar: calendar, locale: locale)
        guard case let .submenu("Add time", add, _) = running.first else { return XCTFail("no lengths to add") }
        XCTAssertEqual(add.first, .item(title: "15 minutes", action: .add(900)))
        guard case let .submenu(_, until, _) = running.last, case let .item(_, first, _, _, _) = until.first else {
            return XCTFail("no times")
        }
        XCTAssertEqual(first, .until(date(24, 22)), "only times after the session's end extend it")
    }

    func testEverySwitchFlipsItself() {
        for option in QuickMenu.Option.allCases {
            var config = Config()
            option.flip(&config)
            XCTAssertNotEqual(option.isOn(config), option.isOn(Config()), option.title)
            option.flip(&config)
            XCTAssertEqual(config, Config(), option.title)
        }
    }

    func testActionsSitBelowEndSessionAndOptionsAboveSettings() {
        let items = [
            StatusMenu.Item(title: "End session", kind: .endSession),
            StatusMenu.Item(title: "Settings", kind: .settings),
            StatusMenu.Item(title: "Quit", kind: .quit),
        ]
        let menu = NSMenu()
        items.forEach { menu.addItem(NSMenuItem(title: $0.title, action: nil, keyEquivalent: "")) }
        QuickMenu.insert(
            session: [.item(title: "Add", action: .add(900))], options: [.submenu(title: "Options", entries: [])],
            into: menu, items: items, shortcutOnEnd: true, target: self, selector: #selector(NSObject.description))
        XCTAssertEqual(menu.items.map(\.title), ["End session", "Add", "", "Options", "", "Settings", "Quit"])
        XCTAssertEqual(menu.items[0].keyEquivalent, "i")
    }

    func testFactsMoveOutAndWarningsStay() {
        let separator = StatusMenu.Item(title: "", kind: .separator)
        let warning = StatusMenu.Item(title: "careful", kind: .warning)
        let left = StatusMenu.Item(title: StatusMenu.remainingLine("2h"), kind: .info)
        let settings = StatusMenu.Item(title: "Settings", kind: .settings)
        let fact = StatusMenu.Item(title: "Lid open", kind: .info)
        let all = QuickMenu.withoutFacts([left, fact, warning, separator, settings])
        XCTAssertEqual(all.items, [left, warning, separator, settings])
        XCTAssertEqual(all.facts, ["Lid open"])
        XCTAssertEqual(QuickMenu.withoutFacts([fact, separator, settings]).items, [settings], "no rule left at the top")
    }

    func testConfigWithoutTheNewKeysGetsTheirDefaults() throws {
        let config = try JSONDecoder().decode(Config.self, from: Data("{}".utf8))
        XCTAssertTrue(config.oneClickEnd)
        XCTAssertFalse(config.eyeEndsSession)
        XCTAssertTrue(config.globalShortcut)
    }

    func testAppearanceDefaultsToTheMacAndAnUnknownOneDoesNotLoseTheConfig() throws {
        func load(_ json: String) throws -> Config { try JSONDecoder().decode(Config.self, from: Data(json.utf8)) }
        XCTAssertEqual(try load("{}").appearance, .system)
        XCTAssertEqual(try load(#"{"appearance": "dark"}"#).appearance, .dark)
        let odd = try load(#"{"appearance": "sepia", "endFloor": 15}"#)
        XCTAssertEqual(odd.appearance, .system)
        XCTAssertEqual(odd.endFloor, 15)
        XCTAssertNil(Config.Appearance.system.nsAppearance)
        XCTAssertEqual(Config.Appearance.dark.nsAppearance?.name, .darkAqua)
    }

    /// The sidebar switch shows what the window looks like, also while it
    /// follows the Mac.
    func testTheSidebarSwitchReadsTheMacOnlyForSystem() {
        for scheme in [ColorScheme.light, .dark] {
            XCTAssertEqual(Config.Appearance.system.isDark(in: scheme), scheme == .dark)
            XCTAssertFalse(Config.Appearance.light.isDark(in: scheme))
            XCTAssertTrue(Config.Appearance.dark.isDark(in: scheme))
        }
    }

    /// The setting is watched from before the window exists, so a change
    /// reaches a window that is already open, every time.
    func testAnOpenWindowTakesANewAppearanceAtOnce() async throws {
        _ = NSApplication.shared
        let h = Harness()
        defer { h.home.destroy() }
        let manager = h.makeManager()
        let control = ControlWindow(manager: manager) {
            ControlCenterView(
                manager: manager, status: PlaceholderStatus(),
                secrets: KeychainHotspotSecretStore(keychain: FakeKeychainStore()) { "" },
                locationPermission: LocationPermission(), loginItem: LoginItem(), releases: ReleaseChecker())
        }
        control.show()
        let window = try XCTUnwrap(control.window)
        defer { window.orderOut(nil) }
        XCTAssertNil(window.appearance)
        for (choice, name) in [(Config.Appearance.dark, NSAppearance.Name.darkAqua), (.light, .aqua), (.dark, .darkAqua)] {
            manager.config.appearance = choice
            for _ in 0..<100 where window.appearance?.name != name { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(window.appearance?.name, name)
        }
        manager.config.appearance = .system
        for _ in 0..<100 where window.appearance != nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNil(window.appearance, "follows the Mac again")
    }
}
