import AppKit
import SwiftUI

/// A draft of the shared default preset. Invalid edits stay in the field;
/// they never replace the duration used by the menu bar's next click.
struct MinimalDurationSetting {
    var text: String
    var error: String?
    private var originalText: String

    init(seconds: TimeInterval) {
        text = Self.label(for: seconds)
        originalText = text
    }

    /// Returns true only when a valid edit changed the config and needs saving.
    mutating func apply(to config: inout Config) -> Bool {
        guard text != originalText else {
            error = nil
            return false
        }
        guard let duration = DurationParser.seconds(from: text) else {
            error = "Enter a duration greater than zero, such as 30m or 1h30m."
            return false
        }
        guard duration <= config.maxDuration else {
            error = "The duration cannot exceed \(Self.label(for: config.maxDuration))."
            return false
        }
        error = nil
        text = Self.label(for: duration)
        originalText = text
        guard config.defaultPreset != duration else { return false }
        config.defaultPreset = duration
        return true
    }

    /// Unlike a short countdown label, preserve the minutes of multi-day
    /// durations. Merely focusing an existing value never rewrites it.
    static func label(for seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0, seconds / 60 < Double(Int.max) else { return "" }
        let totalMinutes = Int((seconds / 60).rounded(.up))
        let days = totalMinutes / 1440
        let hours = totalMinutes % 1440 / 60
        let minutes = totalMinutes % 60
        var parts: [String] = []
        if days > 0 { parts.append("\(days)d") }
        if hours > 0 { parts.append("\(hours)h") }
        if minutes > 0 { parts.append("\(minutes)m") }
        return parts.isEmpty ? "0m" : parts.joined(separator: " ")
    }
}

/// The settings window (spec 10): one page grouped by what happens, with
/// Edit Apps and the hotspot in sheets. Every change is saved to
/// config.json as it is made.
struct SettingsView: View {
    let manager: SessionManager
    let secrets: any HotspotSecretStore
    let locationPermission: LocationPermission
    /// Launch at login as macOS reports it, not as config.json remembers it.
    let loginItem: LoginItem
    /// The "Check for updates" button's one request and its report.
    let releases: ReleaseChecker
    /// Nil in tests that need no agents.
    var agents: AgentMonitor?

    @State private var editingApps = false
    @State private var openCodeInstalled = false
    @State private var openCodeError: String?
    @State private var editingHotspot = false
    @State private var minimalDuration = MinimalDurationSetting(seconds: Config().defaultPreset)
    @FocusState private var minimalDurationFocused: Bool

    var body: some View {
        Form {
            codingAgentSection
            lidSection
            agentSection
            powerSection
            networkSection
            appSection
        }
        .formStyle(.grouped)
        // One width, so a long notice wraps instead of widening the window.
        // No height: on a screen shorter than the form, SettingsWindow's
        // window fits the screen and the form scrolls.
        .frame(width: 490)
        // The user may have approved or removed the login item in System
        // Settings since launch (LoginItem also re-reads whenever the app
        // becomes active, for a window left open).
        .onAppear {
            loginItem.refresh()
            openCodeInstalled = agents?.openCodePlugin.isInstalled ?? false
            minimalDuration = MinimalDurationSetting(seconds: manager.config.defaultPreset)
        }
        .sheet(isPresented: $editingApps) { AppsSheet(manager: manager) }
        .sheet(isPresented: $editingHotspot) {
            HotspotSheet(manager: manager, secrets: secrets, locationPermission: locationPermission)
        }
        .onChange(of: manager.config.defaultPreset) {
            if !minimalDurationFocused {
                minimalDuration = MinimalDurationSetting(seconds: manager.config.defaultPreset)
            }
        }
        .onChange(of: minimalDurationFocused) {
            if !minimalDurationFocused { commitMinimalDuration() }
        }
    }

    private func commitMinimalDuration() {
        manager.updateConfig { config in _ = minimalDuration.apply(to: &config) }
    }

    /// Under the keep-awake toggle.
    static let keepScreenAwakeNote = "Off by default. When on, the display never turns off on its own during a session, so the screen saver never starts and the screen never locks while idle, and agents that drive the screen keep working. With the lid closed the display goes to brightness 0 instead of sleeping. \"Lock the screen\" under When the lid closes still locks it at a lid close. When the session ends, idle display sleep and the lock come back. Anyone who opens the Mac during the session finds it unlocked, unless a lid close locked it."

    /// Under the mute toggle and in the README. Apple Platform Security,
    /// "Hardware microphone disconnect".
    nonisolated static let microphoneNote =
        "On Mac laptops with Apple silicon or a T2 chip, closing the lid disconnects the "
        + "built-in microphone in hardware. Recording a meeting with the lid closed needs "
        + "AirPods or an external mic."

    private var lidSection: some View {
        Section("When the lid closes") {
            // The one-time lid-close update, for a user who has
            // notifications turned off. Stays until dismissed.
            if let notice = manager.config.lidCloseDefaultsNotice {
                HStack(alignment: .firstTextBaseline) {
                    Text(notice.settingsLine)
                        .font(.callout)
                    Spacer()
                    Button("Dismiss") { manager.dismissLidCloseNotice() }
                }
            }
            Toggle(isOn: manager.binding(\.lockScreenOnLidClose)) {
                Text("Lock the screen")
                Text("On: closing the lid during a session locks the screen, and opening it asks for your login password. Command-line agents and browser automation keep running; agents that work through the screen, such as computer use, wait until you sign in. Off: the Mac stays signed in with the lid closed. A lid closed on an external display does not lock until the display is unplugged.")
            }
            Toggle(
                "Turn off the display and keyboard backlight",
                isOn: manager.binding(\.darkenDisplayOnLidClose))
            ForEach(manager.darkenRefusals, id: \.self) { reason in
                Text(reason)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            Toggle(isOn: manager.binding(\.muteOnLidClose)) {
                Text("Mute audio")
                Text(Self.microphoneNote)
            }
            // A floor input: the manager applies a change at once
            // (`SessionManager.floorInputsChanged`).
            Toggle("Turn on Low Power Mode", isOn: manager.binding(\.lowPowerOnLidClose))
        }
    }

    private var codingAgentSection: some View {
        Section("Automatic") {
            Toggle(isOn: followed(\.followAgents)) {
                Text("Keep the Mac awake while an agent works")
                Text("Starts by itself when Claude Code, Codex or OpenCode works, and lets the Mac sleep a minute after the last one is done. No time to set.")
            }
            Toggle(isOn: followed(\.followDownloads)) {
                Text("Also while a file downloads")
                Text("Browser downloads in the Downloads folder. macOS asks once for access to it.")
            }
            .disabled(!manager.config.followAgents)
            Toggle(isOn: followed(\.followTerminal)) {
                Text("Also while a terminal command runs")
                Text("Such as npm install, brew or a build. One that does nothing for 3 minutes, such as an idle dev server, does not count.")
            }
            .disabled(!manager.config.followAgents)
            LabeledContent {
                Menu("Add App") {
                    ForEach(RunningApps.candidates(excluding: manager.config.awakeApps), id: \.bundleID) { app in
                        Button(app.name) { setAwake(app.bundleID, true) }
                    }
                }
                .fixedSize()
            } label: {
                Text("Also while these apps are open")
                Text("For a video export, a game or a presentation. The list offers the apps that run now.")
            }
            .disabled(!manager.config.followAgents)
            ForEach(manager.config.awakeApps, id: \.self) { id in
                HStack {
                    Image(nsImage: RunningApps.icon(for: id)).resizable().frame(width: 18, height: 18)
                    Text(RunningApps.displayName(for: id))
                    Spacer()
                    Button("Remove") { setAwake(id, false) }
                }
            }
            Toggle(isOn: followed(\.screenOnPluggedIn)) {
                Text("Plugged in: never turn the screen off")
                Text("With the lid open, work or not. The Mac does not lock by itself then.")
            }
            .disabled(!manager.config.followAgents)
            Toggle(isOn: followed(\.screenOnBattery)) {
                Text("On battery: keep the screen on during work")
                Text("Off: the screen turns off as usual and the Mac works on, which saves battery.")
            }
            .disabled(!manager.config.followAgents)
            if let agents {
                ForEach(Array(AgentMonitor.lines(agents.sessions).enumerated()), id: \.offset) { _, line in
                    Text(line.title).font(.callout)
                }
                Toggle(isOn: Binding(get: { openCodeInstalled }, set: { setOpenCode($0, agents.openCodePlugin) })) {
                    Text("Follow OpenCode")
                    Text("Adds a small plugin at ~/.config/opencode/plugins/insomnia.js. Restart OpenCode after a change. Claude Code and Codex need nothing.")
                }
                if let openCodeError {
                    Text(openCodeError).font(.caption).foregroundStyle(.red)
                }
            }
        }
    }

    /// A switch whose change applies now, not at the next agent event.
    private func followed(_ key: WritableKeyPath<Config, Bool>) -> Binding<Bool> {
        Binding(
            get: { manager.config[keyPath: key] },
            set: { on in
                manager.updateConfig { $0[keyPath: key] = on }
                agents?.refresh()
            })
    }

    private func setAwake(_ id: String, _ on: Bool) {
        manager.updateConfig {
            $0.awakeApps.removeAll { $0 == id }
            if on { $0.awakeApps.append(id) }
        }
        agents?.refresh()
    }

    private func setOpenCode(_ on: Bool, _ plugin: OpenCodePlugin) {
        do {
            if on { try plugin.install() } else { try plugin.remove() }
            openCodeError = nil
        } catch {
            openCodeError = "Could not change the plugin: \(error.localizedDescription)"
        }
        openCodeInstalled = plugin.isInstalled
    }

    private var agentSection: some View {
        Section("Apps") {
            LabeledContent {
            } label: {
                Text("Keep running")
                Text(RunningApps.summary(of: manager.config.apps(with: .keepRunning)))
            }
            LabeledContent {
            } label: {
                Text("Freeze when lid closes")
                Text(RunningApps.summary(of: manager.config.apps(with: .freeze)))
            }
            HStack {
                Spacer()
                Button("Edit Apps\u{2026}") { editingApps = true }
            }
        }
    }

    private var powerSection: some View {
        Section("Battery") {
            Picker("Turn on Low Power Mode below", selection: lowPowerFloor) {
                floorLevels(through: 100, keeping: manager.config.lowPowerFloor)
            }
            Picker(selection: endFloor) {
                floorLevels(through: Config.maxEndFloor, keeping: manager.config.endFloor)
            } label: {
                Text("End the session below")
                Text(
                    "Stays below the Low Power Mode level. Moving one onto the other moves it "
                        + "along, and Never for Low Power Mode turns this off.")
            }
            Toggle(isOn: manager.binding(\.thermalRules)) {
                Text("Protect against overheating")
                Text(
                    "Turns on Low Power Mode when the Mac runs hot, and ends the session "
                        + "if it gets critically hot.")
            }
            Toggle(isOn: manager.binding(\.thermalHoldUntilNominal)) {
                Text("Keep Low Power Mode on until the Mac fully cools")
                Text(
                    "On: Low Power Mode turned on for heat stays on until the thermal state "
                        + "is back to nominal. Off: it goes off once the state drops below "
                        + "serious, so full speed comes back sooner, but the mode can switch on "
                        + "and off again as the Mac heats up.")
            }
            .disabled(!manager.config.thermalRules)
        }
    }

    /// The floor menus go through the Config setters, which move the other
    /// floor when the two would cross.
    private var lowPowerFloor: Binding<Int> {
        Binding(
            get: { manager.config.lowPowerFloor },
            set: { level in manager.updateConfig { $0.setLowPowerFloor(level) } })
    }

    private var endFloor: Binding<Int> {
        Binding(
            get: { manager.config.endFloor },
            set: { level in manager.updateConfig { $0.setEndFloor(level) } })
    }

    private func floorLevels(through max: Int, keeping current: Int) -> some View {
        ForEach(Config.floorChoices(through: max, keeping: current), id: \.self) { level in
            Text(level == 0 ? "Never" : "\(level)%").tag(level)
        }
    }

    private var networkSection: some View {
        Section("If Wi-Fi drops") {
            LabeledContent {
                Button(hotspotName.isEmpty ? "Set Up\u{2026}" : "Edit\u{2026}") {
                    editingHotspot = true
                }
            } label: {
                Text("Join an iPhone hotspot")
                Text(hotspotSummary)
            }
            // What the failover last found wrong with the saved password.
            if let notice = manager.services?.status.hotspotPasswordReport?
                .problem(for: hotspotName)?.settingsNotice
            {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    private var hotspotName: String { HotspotSSID.normalized(manager.config.hotspotSSID) }

    /// The hotspot set up, or "Not set up", and how many tmux panes an
    /// outage nudges.
    private var hotspotSummary: String {
        let panes = manager.config.tmuxTargets.count
        let nudges = panes == 0 ? "" : ", nudges \(panes) tmux \(panes == 1 ? "pane" : "panes")"
        return (hotspotName.isEmpty ? "Not set up" : hotspotName) + nudges
    }

    private var appSection: some View {
        Section("General") {
            Picker(selection: manager.binding(\.menuBarMode)) {
                ForEach(Config.MenuBarMode.allCases, id: \.self) { style in
                    Text(Self.styleName(style)).tag(style)
                }
            } label: {
                Text("Menu bar")
                Text(Self.styleDescription(manager.config.menuBarMode))
            }
            Toggle(isOn: manager.binding(\.oneClickStart)) {
                Text("Start a session with one click")
                Text(Self.oneClickDescription(manager.config.menuBarMode))
            }
            .disabled(manager.config.menuBarMode == .minimal)
            if manager.config.menuBarMode == .minimal {
                // Every Minimal click adds this length, so any length can be
                // typed, not only a preset.
                TextField("Default session length", text: $minimalDuration.text, prompt: Text("1d 2h 30m"))
                    .textFieldStyle(.roundedBorder)
                    .focused($minimalDurationFocused)
                    .onSubmit(commitMinimalDuration)
                    .onChange(of: minimalDuration.text) { minimalDuration.error = nil }
                    .onDisappear(perform: commitMinimalDuration)
                    .help("Days, hours and minutes, such as 1d 2h 30m. Press Return to save.")
                if let error = minimalDuration.error {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
            } else {
                Picker("Default session length", selection: manager.binding(\.defaultPreset)) {
                    ForEach(lengths, id: \.self) { length in
                        Text(Self.lengthLabel(length)).tag(length)
                    }
                }
            }
            Picker("Default field", selection: manager.binding(\.defaultFocusField)) {
                ForEach(DurationInput.Field.allCases, id: \.self) { field in
                    Text(field.placeholder).tag(field)
                }
            }
            .help("The pill that is focused when the pills open")
            Picker("Countdown", selection: manager.binding(\.countdownStyle)) {
                Text("Time left").tag(CountdownStyle.remaining)
                Text("End time").tag(CountdownStyle.endTime)
            }
            .help("What the menu bar shows during a session")
            // Apply it now if a session is running.
            .onChange(of: manager.config.countdownStyle) { manager.countdownStyleChanged() }
            Toggle(isOn: manager.binding(\.showMenuBarCountdown)) {
                Text("Show the countdown in the menu bar")
                Text("Off: the eye alone shows a session, open while one runs and closed when none does. Right-click it for the time left and End session; click it to add time.")
            }
            Toggle("Keep the screen on and unlocked", isOn: manager.binding(\.keepScreenAwake))
                .onChange(of: manager.config.keepScreenAwake) { manager.syncScreenAwake() }
            Text(Self.keepScreenAwakeNote)
                .font(.callout)
                .foregroundStyle(.secondary)
            Toggle(isOn: manager.binding(\.sessionSounds)) {
                Text("Play a sound when you start or end a session")
                Text("Only for a start or an end you ask for in the menu bar, and not while the displays sleep or the lid is closed.")
            }
            Toggle("Open at login", isOn: launchAtLogin)
            loginItemNote
            LabeledContent("Version") {
                Text(AppBuild.current.label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            releaseCheck
            if LidSimulationBuild.isCompiledIn {
                Text(LidSimulationBuild.marker)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    /// What Settings calls each menu bar style.
    static func styleName(_ style: Config.MenuBarMode) -> String {
        switch style {
        case .pills: "Pills"
        case .compact: "Compact"
        case .minimal: "Minimal"
        case .popover: "Popover"
        }
    }

    /// One line under the menu bar picker on what the chosen style does.
    static func styleDescription(_ style: Config.MenuBarMode) -> String {
        switch style {
        case .pills: "Duration pills and the countdown beside the eye."
        case .compact: "Only the eye. A click opens the pills in a panel."
        case .minimal: "A ring for the time left. Click adds, hold ends."
        case .popover: "The eye and its countdown. Any click opens a popover."
        }
    }

    /// One line under the one-click switch on what a click does with it on
    /// and off in the chosen style.
    static func oneClickDescription(_ style: Config.MenuBarMode) -> String {
        switch style {
        case .pills:
            "On: with no session running, a click starts the default length and Option-click opens the pills. Off: a click opens the pills."
        case .compact:
            "On: with no session running, a click starts the default length and Option-click opens the panel. Off: a click opens the panel."
        case .popover:
            "On: with no session running, a click starts the default length, and Option-click or right-click opens the popover. Off: a click opens the popover."
        case .minimal:
            "Minimal adds the default length on every click, so this switch does nothing in Minimal."
        }
    }

    /// The presets, plus a default that is no longer one of them.
    private var lengths: [TimeInterval] {
        Set(manager.config.presets + [manager.config.defaultPreset]).sorted()
    }

    /// "30 minutes", "4 hours", "3 days", in the user's locale; tests pass
    /// an English one.
    static func lengthLabel(_ seconds: TimeInterval, locale: Locale = .autoupdatingCurrent)
        -> String
    {
        Duration.seconds(seconds)
            .formatted(.units(allowed: [.days, .hours, .minutes], width: .wide).locale(locale))
    }

    /// The update check: one request to GitHub's releases list per click,
    /// and the report under the buttons. It opens the releases page and
    /// installs nothing; the installer run again is the upgrade.
    @ViewBuilder
    private var releaseCheck: some View {
        HStack {
            Button(releases.state == .checking ? "Checking" : "Check for updates") { releases.check() }
                .disabled(releases.state == .checking)
            Button("Open releases page") { NSWorkspace.shared.open(GitHubReleaseFetcher.releasesPage) }
        }
        switch releases.state {
        case .idle:
            Text("Asks GitHub when you click, and installs nothing. To upgrade, run the installer again.")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .checking:
            EmptyView()
        case let .checked(report):
            Text(report.summary)
                .font(.caption)
                .foregroundStyle(report.standing == .newerStableAvailable ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                .textSelection(.enabled)
        case let .failed(reason):
            Text("Could not check: \(reason)")
                .font(.caption)
                .foregroundStyle(.red)
        }
    }

    /// The switch shows what macOS has on file (`LoginItem.isRegistered`:
    /// enabled or waiting for approval), so a registration that an upgrade
    /// dropped reads as off even while config.json still says on, and a
    /// pending one can be withdrawn by turning the switch off; the note
    /// below explains the state.
    private var launchAtLogin: Binding<Bool> {
        Binding(
            get: { loginItem.isRegistered },
            set: { on in
                // Persist only what macOS accepted; a refused change leaves
                // the flag as it was and its error on screen.
                manager.updateConfig { config in _ = loginItem.set(on, config: &config) }
            }
        )
    }

    /// One line under the switch: the last error, a pending approval with
    /// the button that opens Login Items, or a flag macOS no longer honours.
    @ViewBuilder
    private var loginItemNote: some View {
        if let error = loginItem.error {
            Text("Login item: \(error)").font(.caption).foregroundStyle(.red)
        } else if loginItem.needsApproval {
            HStack {
                Text(
                    "Waiting for approval in System Settings > General > Login Items. "
                        + "Turn the switch off to withdraw it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Open Login Items") { loginItem.openLoginItems() }
            }
        } else if manager.config.launchAtLogin, !loginItem.isRegistered {
            Text(
                "Login item: macOS reports it \(loginItem.status.description). "
                    + "Turn the switch on to register it again.")
                .font(.caption)
                .foregroundStyle(.orange)
        }
    }
}
