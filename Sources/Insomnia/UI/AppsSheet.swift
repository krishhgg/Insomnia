import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Edit Apps: one list with one rule per app (`Config.setRule`), one way to
/// add an app, then what happens to every app not on the list.
struct AppsSheet: View {
    let manager: SessionManager

    @Environment(\.dismiss) private var dismiss
    @State private var choosingApp = false
    /// Listed apps present on this Mac, resolved and sorted by name.
    @State private var installedApps: [RunningApps.InstalledApp] = []
    /// Running non-Apple apps not yet listed, offered in Add App.
    @State private var addCandidates: [RunningApps.Entry] = []
    /// Names of the apps the automatic lid-close scope would freeze right
    /// now (the freeze list excluded).
    @State private var wouldFreeze: [String] = []

    var body: some View {
        Form {
            Section {
                ForEach(installedApps) { row(for: $0) }
                HStack {
                    Spacer()
                    addMenu
                }
            } header: {
                Text("Apps")
            } footer: {
                Text(
                    "Apps that keep running are never frozen or slowed down during a session. "
                        + "Listed apps this Mac doesn't have are left out.")
            }
            Section {
                Picker("All other apps", selection: manager.binding(\.freezeAllApps)) {
                    Text("Keep running").tag(false)
                    Text("Freeze when lid closes").tag(true)
                }
                if manager.config.freezeAllApps {
                    Text(otherAppsNote)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Toggle(isOn: manager.binding(\.dockerRule)) {
                    Text("Freeze Docker Desktop when it's idle")
                    Text(
                        "Only when no containers are running. A container that starts at "
                            + "that moment is frozen too.")
                }
                Toggle(isOn: manager.binding(\.disableAppNapForAgents)) {
                    Text("Turn off App Nap for apps that keep running")
                    Text("Keeps them at full speed in the background during a session.")
                }
            }
        }
        .formStyle(.grouped)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            }
        }
        .fileImporter(isPresented: $choosingApp, allowedContentTypes: [.application]) { result in
            guard case .success(let url) = result else { return }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            if let id = RunningApps.bundleID(ofAppAt: url) {
                let before = manager.config.listedApps
                add(id)
                // If `id` was already listed (for example a default app just
                // registered with Launch Services), `listedApps` did not
                // change, so refresh now to show the row.
                if manager.config.listedApps == before {
                    refreshApps()
                }
            }
        }
        // The lists and preview depend on config, Launch Services and what is running.
        // Observe `runningApplications` via KVO rather than launch/terminate
        // notifications so `LSUIElement` menu bar apps are included too.
        .onAppear {
            RunningApps.invalidateCache()
            let running = RunningApps.workspace.runningApplications()
            refreshApps(running: running)
            refreshWouldFreeze(running: running)
        }
        .onChange(of: manager.config) { oldConfig, newConfig in
            if oldConfig.listedApps != newConfig.listedApps {
                let running = RunningApps.workspace.runningApplications()
                refreshApps(running: running)
                refreshWouldFreeze(running: running)
            } else {
                refreshWouldFreeze()
            }
        }
        .onReceive(NSWorkspace.shared.publisher(for: \.runningApplications, options: [])) { apps in
            let running = apps.map(RunningApps.RunningProcess.init)
            RunningApps.invalidateCache()
            refreshApps(running: running)
            refreshWouldFreeze(running: running)
        }
    }

    private func refreshApps(running: [RunningApps.RunningProcess]? = nil) {
        let listed = manager.config.listedApps
        let snapshot = running ?? RunningApps.workspace.runningApplications()
        installedApps = RunningApps.installedApps(from: listed, running: snapshot)
        addCandidates = RunningApps.candidates(excluding: listed, running: snapshot)
    }

    private func row(for app: RunningApps.InstalledApp) -> some View {
        let id = app.bundleID
        return LabeledContent {
            HStack {
                Picker("When the lid closes", selection: rule(for: id)) {
                    Text("Keep running").tag(AppRule.keepRunning)
                    Text("Freeze when lid closes").tag(AppRule.freeze)
                }
                .labelsHidden()
                .fixedSize()
                // Apple apps and Docker Desktop never freeze from the list
                // (`FreezePlanner.isDenied`).
                .disabled(!freezable(id))
                Button("Remove", systemImage: "minus.circle.fill") {
                    manager.updateConfig { $0.setRule(nil, for: id) }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("Remove")
            }
        } label: {
            Label {
                Text(app.displayName)
            } icon: {
                Image(nsImage: app.icon)
                    .resizable()
                    .scaledToFit()
            }
        }
    }

    /// Setting a row moves the app between the agent list and the freeze
    /// list.
    private func rule(for id: String) -> Binding<AppRule> {
        Binding(
            get: { manager.config.rule(for: id) ?? .keepRunning },
            set: { rule in manager.updateConfig { $0.setRule(rule, for: id) } })
    }

    private var addMenu: some View {
        Menu("Add App") {
            ForEach(addCandidates, id: \.bundleID) { app in
                Button(app.name) { add(app.bundleID) }
            }
            if !addCandidates.isEmpty { Divider() }
            Button("Choose\u{2026}") { choosingApp = true }
        }
        .fixedSize()
    }

    /// The menu leaves Apple apps out; Choose… adds them (`Config.addApp`).
    private func add(_ id: String) {
        manager.updateConfig { $0.addApp(id) }
    }

    /// Whether the freeze list can freeze `id` at all: not an Apple app,
    /// Insomnia or Docker Desktop, the denylist entries a row's rule does
    /// not decide.
    private func freezable(_ id: String) -> Bool {
        var config = manager.config
        config.agentList = []
        return !FreezePlanner.isDenied(id, config: config)
    }

    private var otherAppsNote: String {
        let now = wouldFreeze.isEmpty ? "nothing else" : wouldFreeze.joined(separator: ", ")
        return "Apple apps, Docker Desktop and apps agents rely on, such as editors, terminals, "
            + "browsers and meeting apps, keep running. Would freeze now: \(now)."
    }

    /// Same planner as the lid-close action, over the apps running now.
    private func refreshWouldFreeze(running: [RunningApps.RunningProcess]? = nil) {
        wouldFreeze = Self.wouldFreezeNames(config: manager.config) {
            running?.map(\.freezeRunningApp) ?? Freezer.runningApps()
        }
    }

    /// Pure helper for `refreshWouldFreeze`, skipping `runningApps()` when
    /// `freezeAllApps` is off.
    static func wouldFreezeNames(
        config: Config,
        selfBundleId: String = Bundle.main.bundleIdentifier ?? Paths.bundleIdentifier,
        runningApps: () -> [RunningApp] = { Freezer.runningApps() }
    ) -> [String] {
        guard config.freezeAllApps else { return [] }
        return FreezePlanner.automaticCandidates(
            config: config, apps: runningApps(), selfBundleId: selfBundleId
        ).map(\.name)
    }
}
