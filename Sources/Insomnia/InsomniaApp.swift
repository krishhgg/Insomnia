import AppKit
import SwiftUI

/// One AppKit status item hosts every presentation. Compact opens an
/// arrowless panel with the shared controls; mode changes never remove or
/// replace the status item. Settings uses the app-owned SettingsWindow.
struct InsomniaApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings\u{2026}") { delegate.openSettings() }
                    .keyboardShortcut(",", modifiers: .command)
            }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let manager: SessionManager
    let status: any StatusSource
    let secrets: any HotspotSecretStore
    let locationPermission: LocationPermission
    let loginItem = LoginItem()
    let releases = ReleaseChecker()
    private var statusItem: StatusItemController?
    private var settingsWindow: SettingsWindow?
    private var displaySleep: DisplaySleepObserver?
    private var timeChange: TimeChangeObserver?
    private let sessionCommands = SessionCommandWatcher()
    private let agents: AgentMonitor
    private let autopilot: AgentAutopilot
    private let log: ActivityLog
    private let pluggedInScreen = PluggedInScreen()
    private var terminating = false

    func openSettings() {
        statusItem?.menuOpenSettings()
    }

    override init() {
        let manager = SessionManager.live()
        self.manager = manager
        secrets = KeychainHotspotSecretStore(keychain: KeychainStore()) {
            manager.config.hotspotSSID
        }
        if let services = manager.services {
            status = LiveStatusSource(services: services)
            locationPermission = services.locationPermission
        } else {
            Log.error("live SessionManager has no AppServices; using placeholder status")
            status = PlaceholderStatus()
            locationPermission = LocationPermission()
        }
        let agents = AgentMonitor.live(paths: manager.paths)
        self.agents = agents
        let log = ActivityLog(folder: manager.paths.appSupport.appendingPathComponent("activity", isDirectory: true))
        self.log = log
        autopilot = AgentAutopilot(
            control: manager,
            isEnabled: { manager.config.followAgents },
            workingCount: { agents.working.count },
            refresh: { agents.refresh() },
            powerAllows: {
                let (battery, charging) = PowerMonitor.readBattery()
                guard !charging, case let .percent(level) = battery else { return true }
                return level > manager.config.endFloor
            },
            marker: manager.paths.appSupport.appendingPathComponent("agent-session")
        )
        if let live = status as? LiveStatusSource {
            live.work = WorkFeed(monitor: agents, log: log)
            live.autopilot = autopilot
        }
        super.init()
        agents.config = { manager.config }
        autopilot.wantsScreen = {
            guard LidObserver.readLid() != .closed else { return false }
            return PowerMonitor.isPluggedIn ? manager.config.screenOnPluggedIn : manager.config.screenOnBattery
        }
        // Lets go of the display before the lid actions ask it to sleep.
        manager.services?.lidWillAct = { [weak self] in
            self?.autopilot.syncScreen()
            self?.lookAround()
        }
        manager.followAgentsChanged = { agents.refresh() }
        agents.onRefresh = { [weak self, autopilot] in
            self?.lookAround()
            Task { @MainActor in await autopilot.evaluate() }
        }
    }

    /// After every look at the agents: today's log, the lid and the charger.
    private func lookAround() {
        let (battery, _) = PowerMonitor.readBattery()
        let plugged = PowerMonitor.isPluggedIn
        let closed = LidObserver.readLid() == .closed
        let level: Int? = if case let .percent(value) = battery { value } else { nil }
        let config = manager.config
        log.record(
            config.followAgents ? agents.sessions : [], battery: level, charging: plugged, lidClosed: closed,
            outage: manager.services?.status.lastGap)
        pluggedInScreen.set(config.followAgents && config.screenOnPluggedIn && plugged && !closed)
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Before launch finishes, so the first notification already shows
        // while Insomnia is frontmost.
        ForegroundNotifications.install()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // No Dock icon even when run from `swift run` (the bundle has LSUIElement).
        NSApp.setActivationPolicy(.accessory)
        Log.info("launched, version \(AppBuild.current.label)")
        if LidSimulationBuild.isCompiledIn {
            Log.info(LidSimulationBuild.marker)
        }
        // The login item is tied to the bundle's signature, which install.sh
        // renews on every run: register again if the flag is on, macOS no
        // longer reports the item and the install changed; follow the user
        // if they removed the item for the install macOS had on file.
        var config = manager.config
        if loginItem.healAtLaunch(config: &config) {
            manager.config = config
            do {
                try manager.store.saveConfig(config)
            } catch {
                Log.error("could not save config after the launch at login check: \(error.localizedDescription)")
            }
        }
        let settings = SettingsWindow { [manager, secrets, locationPermission, loginItem, releases, agents] in
            SettingsView(
                manager: manager,
                secrets: secrets,
                locationPermission: locationPermission,
                loginItem: loginItem,
                releases: releases,
                agents: agents
            )
        }
        settingsWindow = settings
        statusItem = StatusItemController(
            manager: manager,
            status: status,
            showSettings: { [weak settings] in settings?.show() },
            secrets: secrets,
            playSessionSound: { SessionSounds.shared.play($0) }
        )
        log.onRecap = { [weak self] in
            // A moment for the display to come back.
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1.5))
                self?.statusItem?.openPopover()
            }
        }
        displaySleep = DisplaySleepObserver { [manager] asleep in manager.displaysAsleepChanged(asleep) }
        timeChange = TimeChangeObserver { [manager] in manager.refreshCountdown() }
        sessionCommands.onRequest = { [manager] request in
            Task { await manager.serve(request) }
        }
        Task {
            await manager.reconcile()
            // `Insomnia --session` from a script or an agent, once reconcile
            // has adopted or cleared what it found, so no request is
            // answered against a session that is about to resume.
            sessionCommands.start(paths: manager.paths)
            // After reconcile for the same reason.
            agents.start()
        }
    }

    /// Quitting always ends the session (spec 1). Terminate is deferred until
    /// the end has run. A second quit while that is pending is refused rather
    /// than allowed through: `.terminateNow` there would exit mid-cleanup.
    /// If the end could not run (recovery lock busy, journal unreadable),
    /// left the journal dirty with no agent to retry, or could not remove
    /// session.json, the app stays so its own retry can finish the job;
    /// quitting then would abandon a live session. It also stays while a
    /// `sudo pmset` that ignored SIGTERM is alive. The recovery lock would
    /// outlive a quit (the command holds it through its own descriptor),
    /// but the end the command holds up would not: the app is what retries
    /// it, and confirms an undo the command finishes, the moment it exits.
    /// It stays while a closed lid's sleep is owed: only the app asks for it.
    /// That lasts until macOS grants it or has refused it
    /// `SessionManager.closedLidSleepRefusalLimit` times.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        log.save()
        guard !terminating else { return .terminateCancel }
        terminating = true
        Task {
            let outcome = await manager.end(reason: .quit)
            if manager.letsQuitGo(after: outcome) {
                sender.reply(toApplicationShouldTerminate: true)
            } else {
                let why = outcome.letsQuitGo
                    ? "a closed lid's sleep is owed and only Insomnia asks for it"
                    : "recovery still pending (\(outcome))"
                Log.error("quit deferred: \(why); staying to retry")
                terminating = false
                sender.reply(toApplicationShouldTerminate: false)
            }
        }
        return .terminateLater
    }
}
