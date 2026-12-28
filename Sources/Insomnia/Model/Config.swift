import Foundation

/// User settings, persisted as `config.json` (spec section 10).
/// Decoding tolerates missing keys so configs written by older builds load
/// with defaults filled in.
struct Config: Codable, Equatable, Sendable {
    // Menu bar
    /// The menu bar style. A style is one more case here, a row in the
    /// Settings picker and a branch where the controller presents it.
    enum MenuBarMode: String, Codable, CaseIterable, Sendable {
        /// The inline duration pills and countdown beside the eye.
        case pills
        /// The eye alone; a click opens the same controls in a panel.
        case compact
        /// The eye with a ring for the time left; a click adds the
        /// default session length and a hold ends the session.
        case minimal
        /// The eye and a short countdown; any click opens a popover with
        /// the time buttons, the status and Settings.
        case popover
    }

    var menuBarMode: MenuBarMode = .pills

    /// Boolean access for Compact-only controls. Turning it off must not
    /// replace another selected mode, such as Minimal.
    var compactMode: Bool {
        get { menuBarMode == .compact }
        set {
            if newValue { menuBarMode = .compact }
            else if menuBarMode == .compact { menuBarMode = .pills }
        }
    }

    /// A click on the eye with no session starts the default length in
    /// Pills, Compact and Popover, and Option-click opens the usual
    /// controls. Minimal adds the default length on every click, so it
    /// ignores this. Off by default, and for a config.json without the key.
    var oneClickStart: Bool = false
    /// A click on the end ring ends the session. Off: only a completed hold
    /// does. Minimal has no ring of its own to click, so it keeps the hold.
    var oneClickEnd: Bool = true
    /// In Pills and Compact a click on the eye ends the session, which
    /// makes the eye an on and off button together with `oneClickStart`.
    /// The countdown stays the place to add time.
    var eyeEndsSession: Bool = false
    /// `GlobalShortcut` starts the default length or ends the session.
    var globalShortcut: Bool = true
    /// How the Insomnia window looks. The menu bar item always follows the
    /// menu bar, which is light or dark with the wallpaper.
    var appearance: Appearance = .system
    /// The sidebar's sun and moon switch plays `EclipseSoundCue`. Choosing an
    /// appearance in Settings or the menu stays silent.
    var appearanceSound: Bool = true

    enum Appearance: String, Codable, CaseIterable, Sendable {
        case system, light, dark
    }

    // Session
    /// Preset durations in seconds, the choices for the default session
    /// length in Settings.
    var presets: [TimeInterval] = Config.defaultPresets
    var defaultPreset: TimeInterval = 4 * 3600
    /// The pill that is focused when the pills open, for a start and for an
    /// extend.
    var defaultFocusField: DurationInput.Field = .hours
    /// What the menu bar countdown reads during a session.
    var countdownStyle: CountdownStyle = .remaining
    /// Hard ceiling on a session, including extensions. 30 days.
    var maxDuration: TimeInterval = 30 * 24 * 3600
    /// Hold the display awake for the whole session (`ScreenAwake`), so it
    /// never idles off and the screen never locks while idle as agents
    /// drive it. `lockScreenOnLidClose` still locks it at a lid close.
    /// Off by default (and for a config.json without the key): anyone who
    /// opens the Mac during such a session finds it unlocked, unless a lid
    /// close locked it.
    var keepScreenAwake: Bool = false

    // Lid-close actions
    /// Bundle ids to SIGSTOP while the lid is closed.
    var freezeList: [String] = Config.defaultFreezeList
    /// Also SIGSTOP every other Dock app that is not an agent app, an Apple
    /// app, Docker Desktop or built-in protected (`FreezePlanner.builtInProtected`).
    /// Off by default (and for a config.json without the key): a fresh
    /// install freezes only the freeze list until the user opts in. A
    /// config.json an earlier build saved with it on gets it turned off
    /// once (`applyLidCloseDefaults`).
    var freezeAllApps: Bool = false
    /// SIGSTOP Docker Desktop on lid close when `docker ps` finds no running
    /// container, checked once more right before the signal. Off by default
    /// (and for a config.json without the key): a container that starts
    /// between the last check and the signal is frozen with Desktop.
    var dockerRule: Bool = false
    /// Mute the output on lid close and restore the volume on open. On by
    /// default: with sleep disabled, sound otherwise keeps playing from the
    /// closed laptop. A config.json an earlier build saved with it off gets
    /// it turned on once (`applyLidCloseDefaults`).
    var muteOnLidClose: Bool = true
    /// Save the display brightness and keyboard backlight, set both to zero
    /// on lid close and restore them on lid open. With sleep disabled macOS
    /// no longer turns the panel off itself.
    var darkenDisplayOnLidClose: Bool = true
    /// Lock the screen on lid close, so opening the lid asks for the login
    /// password. Off by default, and for a config.json without the key. The
    /// lock is not undone on lid open.
    var lockScreenOnLidClose: Bool = false
    /// Switch Low Power Mode on while the lid is closed (heat and battery:
    /// with sleep disabled the machine otherwise runs at full speed).
    var lowPowerOnLidClose: Bool = true

    // Agent apps that must never be throttled or frozen.
    var agentList: [String] = Config.defaultAgentList
    /// Write `NSAppSleepDisabled = YES` into each agent app's preferences at
    /// session start so App Nap never throttles it, and put the previous
    /// value back at session end. Off: Insomnia never writes another app's
    /// preferences.
    var disableAppNapForAgents: Bool = false

    // Battery / thermal floors
    /// Battery percentage below which Low Power Mode is switched on.
    var lowPowerFloor: Int = 40
    /// Battery percentage below which the session is ended. 0 turns the
    /// battery end off. Otherwise kept below `lowPowerFloor`, which gives Low
    /// Power Mode a chance to come on before the session ends; a reading
    /// already below both floors still ends it. See `setEndFloor`,
    /// `setLowPowerFloor` and `normalizeFloors`.
    var endFloor: Int = 10
    var thermalRules: Bool = true
    /// Keep Low Power Mode switched on for heat until the thermal state is
    /// back to nominal (`FloorRules.lowPowerCause`). Off: it goes off once
    /// the state drops below serious, and may come back on as the Mac heats
    /// up again. On by default, and for a config.json without the key.
    var thermalHoldUntilNominal: Bool = true

    // Network failover
    var hotspotSSID: String = ""
    /// Seconds of outage after which tmux panes are nudged.
    var nudgeThreshold: TimeInterval = 90
    /// tmux targets as `session:window.pane`. Only a pane carrying the
    /// `@insomnia-nudge` pane option is nudged (TmuxNudge).
    var tmuxTargets: [String] = []
    /// Press Enter after typing `continue`. Off: the word is typed and left
    /// for the user or the program; on: Enter also submits anything already
    /// typed in that pane.
    var tmuxNudgePressesEnter: Bool = false

    // App
    /// Show the live countdown and the hold-to-end ring next to the eye
    /// while a session runs. Off: the eye alone says whether a session is
    /// running (open) or not (closed), and the time left moves to the
    /// right-click menu, beside End session. On by default, and for a config.json
    /// without the key.
    var showMenuBarCountdown: Bool = true
    /// A short sound when the user starts or ends a session from the menu
    /// bar. Never for an end the user did not ask for, nor while the
    /// displays sleep or the lid is closed. Off by default, and for a
    /// config.json without the key.
    var sessionSounds: Bool = false
    var launchAtLogin: Bool = false
    /// The install (code directory hash, bundle path and the executable's
    /// file identity: `LoginItem.install`) whose login item macOS last
    /// had on file, written when a registration is accepted.
    /// At launch it tells a reinstall, which the app heals by registering
    /// again, from the user removing the item in System Settings, which
    /// the app respects. nil in a config written before this field; the
    /// first launch with the flag on registers once and records it.
    var launchAtLoginInstall: String?

    // One-time updates
    /// Whether this config has had the lid-close update
    /// (`applyLidCloseDefaults`). True for a config this build creates;
    /// false for a config.json without the key, which an earlier build
    /// saved. Once true it stays true, so a user who turns either setting
    /// back is never overridden again.
    var lidCloseDefaultsApplied: Bool = true
    /// What that update changed, shown in Settings until the user dismisses
    /// it. nil on a fresh install, when the update changed nothing, and
    /// after dismissal.
    var lidCloseDefaultsNotice: LidCloseDefaultsChange?

    static let defaultPresets: [TimeInterval] = [
        30 * 60,
        1 * 3600,
        2 * 3600,
        4 * 3600,
        8 * 3600,
        12 * 3600,
        24 * 3600,
        3 * 24 * 3600,
    ]

    /// Default freeze list: chat apps that burn battery in the background.
    static let defaultFreezeList: [String] = [
        "com.tinyspeck.slackmacgap",      // Slack
        "net.whatsapp.WhatsApp",          // WhatsApp
        "com.hnc.Discord",                // Discord
    ]

    /// Default agent list (spec section 5). Bundle ids confirmed against
    /// installed apps where possible; see README for how to edit.
    static let defaultAgentList: [String] = [
        "com.t3tools.t3code",             // T3 Code (Nightly)
        "com.t3tools.t3code.reasoning",   // T3 Code (Reasoning)
        "com.conductor.app",              // Conductor
        "com.apple.Terminal",             // Terminal
        "com.googlecode.iterm2",          // iTerm2
        "com.mitchellh.ghostty",          // Ghostty
        "dev.warp.Warp-Stable",           // Warp
        "com.google.Chrome",              // Google Chrome
        "org.chromium.Chromium",          // Chromium
        "company.thebrowser.Browser",     // Arc
        "com.docker.docker",              // Docker Desktop
        "com.microsoft.VSCode",           // Visual Studio Code
        "com.todesktop.230313mzl4w4u92",  // Cursor
        "dev.zed.Zed",                    // Zed
        "com.google.antigravity",         // Antigravity
        "com.anthropic.claudefordesktop", // Claude
        "com.openai.codex",               // ChatGPT (hosts Codex and computer use)
        "io.tailscale.ipn.macsys",        // Tailscale
        "ai.elementlabs.lmstudio",        // LM Studio
        "com.electron.ollama",            // Ollama
    ]

    init() {}

    private enum LegacyCodingKeys: String, CodingKey {
        case compactMode
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Config()
        if c.contains(.menuBarMode) {
            // A style this build does not know (one a newer build wrote, or
            // the "standard" an early build of Compact wrote) reads as
            // Pills; it must not cost the user the rest of the config.
            menuBarMode = (try? c.decode(MenuBarMode.self, forKey: .menuBarMode)) ?? d.menuBarMode
        } else {
            let legacy = try decoder.container(keyedBy: LegacyCodingKeys.self)
            menuBarMode = try legacy.decodeIfPresent(Bool.self, forKey: .compactMode) == true ? .compact : .pills
        }
        oneClickStart = try c.decodeIfPresent(Bool.self, forKey: .oneClickStart) ?? d.oneClickStart
        oneClickEnd = try c.decodeIfPresent(Bool.self, forKey: .oneClickEnd) ?? d.oneClickEnd
        eyeEndsSession = try c.decodeIfPresent(Bool.self, forKey: .eyeEndsSession) ?? d.eyeEndsSession
        globalShortcut = try c.decodeIfPresent(Bool.self, forKey: .globalShortcut) ?? d.globalShortcut
        // One this build does not know reads as following the Mac.
        appearanceSound = try c.decodeIfPresent(Bool.self, forKey: .appearanceSound) ?? d.appearanceSound
        appearance = (try? c.decodeIfPresent(Appearance.self, forKey: .appearance)) ?? d.appearance
        presets = try c.decodeIfPresent([TimeInterval].self, forKey: .presets) ?? d.presets
        defaultPreset = try c.decodeIfPresent(TimeInterval.self, forKey: .defaultPreset) ?? d.defaultPreset
        // A value this build does not know falls back to hours; it must not
        // cost the user the rest of the config.
        defaultFocusField = (try? c.decodeIfPresent(DurationInput.Field.self, forKey: .defaultFocusField)) ?? d.defaultFocusField
        // Same for a style this build does not know: back to the time left.
        countdownStyle = (try? c.decodeIfPresent(CountdownStyle.self, forKey: .countdownStyle)) ?? d.countdownStyle
        maxDuration = try c.decodeIfPresent(TimeInterval.self, forKey: .maxDuration) ?? d.maxDuration
        keepScreenAwake = try c.decodeIfPresent(Bool.self, forKey: .keepScreenAwake) ?? d.keepScreenAwake
        freezeList = try c.decodeIfPresent([String].self, forKey: .freezeList) ?? d.freezeList
        freezeAllApps = try c.decodeIfPresent(Bool.self, forKey: .freezeAllApps) ?? d.freezeAllApps
        dockerRule = try c.decodeIfPresent(Bool.self, forKey: .dockerRule) ?? d.dockerRule
        lidCloseDefaultsApplied = try c.decodeIfPresent(Bool.self, forKey: .lidCloseDefaultsApplied) ?? false
        lidCloseDefaultsNotice = try c.decodeIfPresent(LidCloseDefaultsChange.self, forKey: .lidCloseDefaultsNotice)
        // Earlier builds read a missing key as off, so the update below
        // sees what such a config.json actually did.
        muteOnLidClose = try c.decodeIfPresent(Bool.self, forKey: .muteOnLidClose) ?? (lidCloseDefaultsApplied && d.muteOnLidClose)
        darkenDisplayOnLidClose = try c.decodeIfPresent(Bool.self, forKey: .darkenDisplayOnLidClose) ?? d.darkenDisplayOnLidClose
        lockScreenOnLidClose = try c.decodeIfPresent(Bool.self, forKey: .lockScreenOnLidClose) ?? d.lockScreenOnLidClose
        lowPowerOnLidClose = try c.decodeIfPresent(Bool.self, forKey: .lowPowerOnLidClose) ?? d.lowPowerOnLidClose
        agentList = try c.decodeIfPresent([String].self, forKey: .agentList) ?? d.agentList
        disableAppNapForAgents = try c.decodeIfPresent(Bool.self, forKey: .disableAppNapForAgents) ?? d.disableAppNapForAgents
        lowPowerFloor = try c.decodeIfPresent(Int.self, forKey: .lowPowerFloor) ?? d.lowPowerFloor
        endFloor = try c.decodeIfPresent(Int.self, forKey: .endFloor) ?? d.endFloor
        thermalRules = try c.decodeIfPresent(Bool.self, forKey: .thermalRules) ?? d.thermalRules
        thermalHoldUntilNominal = try c.decodeIfPresent(Bool.self, forKey: .thermalHoldUntilNominal) ?? d.thermalHoldUntilNominal
        hotspotSSID = try c.decodeIfPresent(String.self, forKey: .hotspotSSID) ?? d.hotspotSSID
        nudgeThreshold = try c.decodeIfPresent(TimeInterval.self, forKey: .nudgeThreshold) ?? d.nudgeThreshold
        tmuxTargets = try c.decodeIfPresent([String].self, forKey: .tmuxTargets) ?? d.tmuxTargets
        tmuxNudgePressesEnter = try c.decodeIfPresent(Bool.self, forKey: .tmuxNudgePressesEnter) ?? d.tmuxNudgePressesEnter
        showMenuBarCountdown = try c.decodeIfPresent(Bool.self, forKey: .showMenuBarCountdown) ?? d.showMenuBarCountdown
        sessionSounds = try c.decodeIfPresent(Bool.self, forKey: .sessionSounds) ?? d.sessionSounds
        launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? d.launchAtLogin
        launchAtLoginInstall = try c.decodeIfPresent(String.self, forKey: .launchAtLoginInstall)
    }
}

/// How the menu bar countdown reads during a session.
enum CountdownStyle: String, Codable, CaseIterable, Sendable {
    case remaining
    /// The clock time the session ends at. It changes only when the session
    /// does, so nothing redraws the status item in between.
    case endTime
}

// MARK: Lid-close update

extension Config {
    /// The one-time lid-close update for a config.json an earlier build
    /// saved: freeze-all off and mute on lid close on, the defaults since
    /// freeze-all stopped a meeting notetaker and sound kept playing with
    /// the lid closed. Marks the config either way, so it runs once.
    /// Returns what it changed and records that for Settings; nil when the
    /// config already had the update or both settings already matched.
    mutating func applyLidCloseDefaults() -> LidCloseDefaultsChange? {
        guard !lidCloseDefaultsApplied else { return nil }
        lidCloseDefaultsApplied = true
        let change = LidCloseDefaultsChange(turnedOffFreezeAll: freezeAllApps, turnedOnMute: !muteOnLidClose)
        freezeAllApps = false
        muteOnLidClose = true
        guard change.turnedOffFreezeAll || change.turnedOnMute else { return nil }
        lidCloseDefaultsNotice = change
        return change
    }
}

/// What `Config.applyLidCloseDefaults` changed. The notification and the
/// line in Settings name each change and where to change it back.
struct LidCloseDefaultsChange: Codable, Equatable, Sendable {
    var turnedOffFreezeAll: Bool
    var turnedOnMute: Bool

    static let title = "Lid-close settings changed"

    /// The changes as one clause, for example: "Mute audio" is now on.
    var changes: String {
        var parts: [String] = []
        if turnedOffFreezeAll { parts.append("\"All other apps\" now keep running when the lid closes") }
        if turnedOnMute { parts.append("\"Mute audio\" is now on") }
        return parts.joined(separator: " and ")
    }

    private var both: Bool { turnedOffFreezeAll && turnedOnMute }

    /// Where each change lives in Settings: Mute audio sits under the line,
    /// All other apps in the Edit Apps sheet.
    private var places: String {
        var parts: [String] = []
        if turnedOnMute { parts.append("Mute audio is under When the lid closes") }
        if turnedOffFreezeAll { parts.append("All other apps is behind the Edit Apps\u{2026} button") }
        return parts.joined(separator: ", and ") + "."
    }

    var notificationBody: String {
        "This update changed \(both ? "two lid-close settings" : "a lid-close setting"): \(changes). "
            + "To change \(both ? "them" : "it") back, choose Settings\u{2026} from the Insomnia menu bar icon. \(places)"
    }

    var settingsLine: String {
        "This update changed \(both ? "two lid-close settings" : "a lid-close setting"): \(changes). \(places)"
    }
}

// MARK: Battery floors

extension Config {
    /// Settings step for both floors; the floors are kept at least one step
    /// apart.
    static let floorStep = 5
    /// Highest end floor Settings offers: one step below a 100% Low Power
    /// Mode floor.
    static let maxEndFloor = 100 - floorStep

    /// A non-zero end floor sits below the Low Power Mode floor, so the mode
    /// gets its chance before the end.
    var floorsAreOrdered: Bool { endFloor == 0 || endFloor < lowPowerFloor }

    /// The settings the floor rules read (`FloorRules.evaluate`). A change
    /// to any of them during a session runs the floors at once
    /// (`SessionManager.floorInputsChanged`).
    struct FloorInputs: Equatable {
        var lowPowerFloor: Int
        var endFloor: Int
        var thermalRules: Bool
        var thermalHoldUntilNominal: Bool
        var lowPowerOnLidClose: Bool
    }

    var floorInputs: FloorInputs {
        FloorInputs(
            lowPowerFloor: lowPowerFloor,
            endFloor: endFloor,
            thermalRules: thermalRules,
            thermalHoldUntilNominal: thermalHoldUntilNominal,
            lowPowerOnLidClose: lowPowerOnLidClose
        )
    }

    /// Sets the end floor (0...`maxEndFloor`) and raises the Low Power Mode
    /// floor one step above it when it would otherwise not be above it.
    mutating func setEndFloor(_ value: Int) {
        endFloor = min(max(value, 0), Config.maxEndFloor)
        if endFloor > 0, lowPowerFloor <= endFloor {
            lowPowerFloor = min(endFloor + Config.floorStep, 100)
        }
    }

    /// Sets the Low Power Mode floor (0...100) and lowers the end floor one
    /// step below it when it would otherwise not be below it. An end floor
    /// pushed to 0 is off.
    mutating func setLowPowerFloor(_ value: Int) {
        lowPowerFloor = min(max(value, 0), 100)
        if endFloor > 0, endFloor >= lowPowerFloor {
            endFloor = max(lowPowerFloor - Config.floorStep, 0)
        }
    }

    /// Clamps both floors to their ranges and restores the order by raising
    /// the Low Power Mode floor, never by lowering the end the user asked
    /// for. Returns a description of the change for the log, or nil when
    /// nothing changed. Run on a config.json that Settings did not write.
    mutating func normalizeFloors() -> String? {
        let before = (lowPowerFloor, endFloor)
        lowPowerFloor = min(max(lowPowerFloor, 0), 100)
        endFloor = min(max(endFloor, 0), Config.maxEndFloor)
        if !floorsAreOrdered {
            lowPowerFloor = min(endFloor + Config.floorStep, 100)
        }
        guard (lowPowerFloor, endFloor) != before else { return nil }
        return "battery floors corrected: lowPowerFloor \(before.0) -> \(lowPowerFloor), endFloor \(before.1) -> \(endFloor)"
    }

    /// The levels Settings offers for a floor: 0 (never) and every step up
    /// to `max`, plus `current` when a hand-edited config.json holds a
    /// level between steps, so the menu still shows it.
    static func floorChoices(through max: Int, keeping current: Int) -> [Int] {
        Set(Array(stride(from: 0, through: max, by: floorStep)) + [current]).sorted()
    }
}

// MARK: App rules

/// What Settings does with an app it lists: agent apps keep running (never
/// frozen or throttled), the others freeze while the lid is closed.
enum AppRule: Equatable, Sendable {
    case keepRunning
    case freeze
}

extension Config {
    /// Every app either list names, once, agent apps first.
    var listedApps: [String] {
        var seen = Set<String>()
        return (agentList + freezeList).filter { seen.insert($0).inserted }
    }

    /// The listed apps with `rule`, once each, as Edit Apps shows them. The
    /// summaries in Settings name these, so an app on both lists appears
    /// only under Keep running.
    func apps(with rule: AppRule) -> [String] {
        listedApps.filter { self.rule(for: $0) == rule }
    }

    /// The rule Settings shows for `id`, or nil when neither list names it:
    /// what the freeze planner does with it. An id on both lists keeps
    /// running, and so does one the planner never freezes from the list
    /// (`FreezePlanner.isDenied`: Apple apps, Insomnia, Docker Desktop),
    /// which an older config.json can have on the freeze list alone.
    func rule(for id: String) -> AppRule? {
        guard agentList.contains(id) || freezeList.contains(id) else { return nil }
        return FreezePlanner.isDenied(id, config: self) ? .keepRunning : .freeze
    }

    /// Puts `id` on the list for `rule`, and off the other one; nil takes it
    /// off both. Settings shows one row per app, so an app is never on the
    /// list the user didn't pick. An app already on the list for `rule`
    /// keeps its place there, and still comes off the other list, where an
    /// older config.json can also have it.
    mutating func setRule(_ rule: AppRule?, for id: String) {
        if rule != .keepRunning { agentList.removeAll { $0 == id } }
        if rule != .freeze { freezeList.removeAll { $0 == id } }
        if rule == .keepRunning, !agentList.contains(id) { agentList.append(id) }
        if rule == .freeze, !freezeList.contains(id) { freezeList.append(id) }
    }

    /// Edit Apps adds `id` as Keep running, so adding an app never freezes
    /// it by surprise; an app either list names already keeps its rule.
    /// Apple apps are added too: the agent list is also the App Nap list
    /// (`disableAppNapForAgents`), and Terminal, on it by default, has to
    /// be able to come back after a Remove.
    mutating func addApp(_ id: String) {
        if rule(for: id) == nil { setRule(.keepRunning, for: id) }
    }
}
