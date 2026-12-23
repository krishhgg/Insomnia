import CoreLocation
import Foundation
import Observation
import SwiftUI

/// Buffers hotspot SSID edits so typing writes `config.json` and peeks the
/// keychain once after a short pause instead of on every keystroke, while
/// flushing immediately before a password save, on submit, and on dismiss.
@MainActor
@Observable
final class HotspotSSIDDraft {
    /// Pause before committing a typed SSID to `config.json` and rechecking
    /// the keychain notice.
    static let defaultDebounce: Duration = .milliseconds(250)

    var text: String
    /// Normalized SSID last checked (loaded, rechecked, or saved for).
    /// Nil while an interrupted recheck still owes a fresh check.
    @ObservationIgnored private var lastCheckedNormalizedSSID: String?
    @ObservationIgnored private var debounceTask: Task<Void, Never>?
    @ObservationIgnored private var recheckTask: Task<Void, Never>?
    @ObservationIgnored private var recheckGeneration = 0
    @ObservationIgnored private let debounceDelay: Duration

    init(initial: String, debounceDelay: Duration = HotspotSSIDDraft.defaultDebounce) {
        text = initial
        lastCheckedNormalizedSSID = HotspotSSID.normalized(initial)
        self.debounceDelay = debounceDelay
    }

    var hasPendingCommit: Bool { debounceTask != nil }
    var hasActiveRecheck: Bool { recheckTask != nil }

    /// Records a keystroke in the SSID field: updates `text` immediately,
    /// cancels any pending debounce and in-flight typing recheck, and
    /// schedules a debounced commit and recheck.
    func edit(
        _ newValue: String,
        commit: @escaping @MainActor (String) -> Void,
        recheck: @escaping @MainActor () -> Void
    ) {
        guard newValue != text else { return }
        text = newValue
        debounceTask?.cancel()
        cancelRecheck(markUnchecked: true)
        let delay = debounceDelay
        debounceTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            self.debounceTask = nil
            self.commitAndMaybeRecheck(commit: commit, recheck: recheck)
        }
    }

    /// Replaces any in-flight recheck task with `operation`, tracking its
    /// lifetime so typing can tell whether a check is still pending.
    func runRecheck(_ operation: @escaping @MainActor () async -> Void) {
        recheckTask?.cancel()
        recheckGeneration += 1
        let generation = recheckGeneration
        recheckTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.recheckGeneration == generation {
                    self.recheckTask = nil
                }
            }
            await operation()
        }
    }

    /// Cancels an active recheck task. When `markUnchecked` is true (user
    /// resumed typing), clears `lastCheckedNormalizedSSID` so editing back to
    /// the prior SSID still triggers a fresh check.
    func cancelRecheck(markUnchecked: Bool) {
        guard let task = recheckTask else { return }
        task.cancel()
        recheckGeneration += 1
        recheckTask = nil
        if markUnchecked {
            lastCheckedNormalizedSSID = nil
        }
    }

    /// Cancels any pending debounce timer and commits `text` immediately.
    /// When `recheck` is supplied (such as on submit), runs it if the
    /// normalized SSID changed or a prior recheck was cancelled mid-flight.
    func flush(
        commit: @MainActor (String) -> Void,
        recheck: (@MainActor () -> Void)? = nil
    ) {
        debounceTask?.cancel()
        debounceTask = nil
        if let recheck {
            commitAndMaybeRecheck(commit: commit, recheck: recheck)
        } else {
            commit(text)
        }
    }

    /// Handles a failover password report change: rechecks immediately when no
    /// edit is being typed, or defers until the pending debounce commits
    /// without flushing partial input.
    func handlePasswordReportChange(recheck: @MainActor () -> Void) {
        if hasPendingCommit {
            lastCheckedNormalizedSSID = nil
        } else {
            markChecked(ssid: text)
            recheck()
        }
    }

    /// Completes a password save: cancels any obsolete recheck started while
    /// the save waited, updates `hotspot` and failover state, and runs or
    /// defers the follow-up recheck for an SSID edited away meanwhile.
    func completeSave(
        _ outcome: HotspotStoreOutcome,
        hotspot: inout HotspotPasswordField,
        services: AppServices?,
        recheck: @MainActor (HotspotPasswordField.Read) -> Void
    ) {
        // Any recheck that began while the save waited is superseded by
        // `finishSave`; cancel it now so a trailing-space edit afterwards
        // does not treat it as an active check and schedule a fresh read.
        cancelRecheck(markUnchecked: false)
        let next = hotspot.finishSave(outcome, ssid: text)
        // The failover's report first, so the recheck reads it as the
        // save left it.
        HotspotPasswordField.passwordStored(outcome, configuredSSID: text, services: services)
        if let next {
            if hasPendingCommit {
                // Let the pending edit finish debouncing and run its own
                // recheck instead of flushing partial input now.
                lastCheckedNormalizedSSID = nil
            } else {
                markChecked(ssid: next.ssid)
                recheck(next)
            }
        } else {
            // On a failed save (or a save matching the current SSID), let any
            // in-flight edit still persist when its debounce fires without
            // starting a delayed recheck that would erase the error.
            markChecked(ssid: text)
        }
    }

    /// Records that `ssid` has been checked or saved for.
    func markChecked(ssid: String) {
        lastCheckedNormalizedSSID = HotspotSSID.normalized(ssid)
    }

    /// Suspends until the current debounced edit commits or is flushed,
    /// looping if further keystrokes replace the timer while waiting.
    func waitForPendingCommit() async {
        while let task = debounceTask {
            await task.value
            if Task.isCancelled { return }
        }
    }

    /// Keeps `text` aligned if `config.hotspotSSID` changes externally while
    /// no local debounced edit is pending.
    func syncExternal(_ configuredSSID: String, recheck: @MainActor () -> Void) {
        guard debounceTask == nil, configuredSSID != text else { return }
        text = configuredSSID
        let normalized = HotspotSSID.normalized(configuredSSID)
        if normalized != lastCheckedNormalizedSSID {
            lastCheckedNormalizedSSID = normalized
            recheck()
        }
    }

    private func commitAndMaybeRecheck(
        commit: @MainActor (String) -> Void,
        recheck: @MainActor () -> Void
    ) {
        commit(text)
        let normalized = HotspotSSID.normalized(text)
        if normalized != lastCheckedNormalizedSSID {
            lastCheckedNormalizedSSID = normalized
            recheck()
        }
    }
}

/// If Wi-Fi drops: the iPhone hotspot to join and the tmux panes to nudge.
/// The name field suggests networks this Mac has joined and still takes any
/// name typed. The password is loaded once each time the sheet opens, so
/// an edit never outlives the sheet it was made in.
struct HotspotSheet: View {
    let manager: SessionManager
    let secrets: any HotspotSecretStore
    let locationPermission: LocationPermission

    @Environment(\.dismiss) private var dismiss
    /// Local SSID draft debounced into `manager.config.hotspotSSID`.
    @State private var ssidDraft: HotspotSSIDDraft
    /// The password field, saving, what was saved, and the notice under
    /// the field.
    @State private var hotspot = HotspotPasswordField()
    /// Networks this Mac has joined, offered as hotspot names.
    @State private var knownNetworks: [String] = []
    @State private var knownNetworksTask: Task<Void, Never>?
    @State private var newTmuxTarget = ""

    init(
        manager: SessionManager,
        secrets: any HotspotSecretStore,
        locationPermission: LocationPermission
    ) {
        self.manager = manager
        self.secrets = secrets
        self.locationPermission = locationPermission
        _ssidDraft = State(initialValue: HotspotSSIDDraft(initial: manager.config.hotspotSSID))
    }

    nonisolated private static let networksQueue = DispatchQueue(
        label: "com.insomnia.hotspot-remembered-networks",
        qos: .userInitiated
    )

    /// Reads CoreWLAN's remembered Wi-Fi profiles off the main actor so
    /// opening the sheet or granting Location access never blocks UI input
    /// on CoreWLAN XPC.
    nonisolated static func loadRememberedNetworks(
        fetch: @escaping @Sendable () -> [String] = { CoreWLANHotspotJoiner.rememberedNetworks() }
    ) async -> [String] {
        await withCheckedContinuation { continuation in
            networksQueue.async {
                continuation.resume(returning: fetch())
            }
        }
    }

    /// Cancels any older remembered-network fetch and applies the newest
    /// result on the main actor only if the task was not cancelled.
    static func refreshKnownNetworks(
        replacing existing: inout Task<Void, Never>?,
        fetch: @escaping @Sendable () -> [String] = { CoreWLANHotspotJoiner.rememberedNetworks() },
        apply: @escaping @MainActor ([String]) -> Void
    ) {
        existing?.cancel()
        existing = Task {
            let networks = await loadRememberedNetworks(fetch: fetch)
            guard !Task.isCancelled else { return }
            apply(networks)
        }
    }

    var body: some View {
        Form {
            hotspotSection
            tmuxSection
        }
        .formStyle(.grouped)
        // No fixed height: macOS fits a sheet to its rows up to a height it
        // takes from the Settings window, and the form scrolls the rest. A
        // long tmux list then keeps Done on screen and scrolls to Add.
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") {
                    flushAndCancelOnClose()
                    dismiss()
                }
                // A save that fails after the sheet closes would put its
                // notice in a sheet no one sees.
                .disabled(hotspot.saving)
            }
        }
        .interactiveDismissDisabled(hotspot.saving)
        .task {
            refreshKnownNetworks()
            await loadPassword()
        }
        .onDisappear(perform: flushAndCancelOnClose)
        // Names appear once Location access is allowed.
        .onChange(of: locationPermission.authorizationStatus) {
            refreshKnownNetworks()
        }
        // The failover may find the saved password unreadable while the
        // sheet is open: recheck immediately when no edit is being typed, or
        // defer until the pending edit commits without flushing partial text.
        .onChange(of: manager.services?.status.hotspotPasswordReport) {
            ssidDraft.handlePasswordReportChange(recheck: recheckPassword)
        }
        .onChange(of: manager.config.hotspotSSID) { _, newValue in
            ssidDraft.syncExternal(newValue, recheck: recheckPassword)
        }
    }

    private var hotspotSection: some View {
        Section {
            TextField(
                "Hotspot name", text: ssidBinding,
                prompt: Text("Choose or type a name")
            )
            .onSubmit {
                ssidDraft.flush(commit: commitSSID, recheck: recheckPassword)
            }
            .textInputSuggestions {
                ForEach(suggestions, id: \.self) { name in
                    Label(name, systemImage: "wifi")
                        .textInputCompletion(name)
                }
            }
            LabeledContent("Password") {
                HStack {
                    SecureField(
                        "Password",
                        text: Binding(get: { hotspot.password }, set: { hotspot.edit($0) }),
                        prompt: Text("Required")
                    )
                    .labelsHidden()
                    .onSubmit(savePassword)
                    Button(
                        hotspot.buttonTitle(ssid: ssidDraft.text),
                        action: savePassword)
                        .disabled(hotspot.password.isEmpty || hotspot.saving)
                }
            }
            if let notice = hotspot.notice {
                Text(notice).font(.caption).foregroundStyle(.orange)
            }
            LabeledContent {
                locationAccess
            } label: {
                Text("Location access")
                // macOS has no when-in-use grant for Mac apps: the grant is
                // recorded as Location Services access for Insomnia.
                Text(
                    "macOS needs it to show Wi-Fi network names. "
                        + "Insomnia never reads your location.")
            }
        } header: {
            Text("iPhone hotspot")
        } footer: {
            Text(
                "If Wi-Fi drops during a session, Insomnia joins this hotspot. The password stays "
                    + "in your login keychain; after a reinstall, enter it again.")
        }
    }

    private var ssidBinding: Binding<String> {
        Binding(
            get: { ssidDraft.text },
            set: { newValue in
                ssidDraft.edit(newValue, commit: commitSSID, recheck: recheckPassword)
            }
        )
    }

    private var suggestions: [String] {
        HotspotSSID.suggestions(for: ssidDraft.text, among: knownNetworks)
    }

    private func commitSSID(_ value: String) {
        manager.updateConfig { $0.hotspotSSID = value }
    }

    private func refreshKnownNetworks() {
        Self.refreshKnownNetworks(replacing: &knownNetworksTask) { networks in
            knownNetworks = networks
        }
    }

    private func flushAndCancelOnClose() {
        ssidDraft.cancelRecheck(markUnchecked: false)
        knownNetworksTask?.cancel()
        knownNetworksTask = nil
        ssidDraft.flush(commit: commitSSID)
    }

    /// The Location status, or the one button that changes it.
    @ViewBuilder
    private var locationAccess: some View {
        switch locationPermission.authorizationStatus {
        case .notDetermined:
            Button("Allow\u{2026}") { locationPermission.requestWhenInUse() }
        case .denied:
            Button("Open Location Services") { locationPermission.openLocationServicesSettings() }
        default:
            Text(locationPermission.statusDescription).foregroundStyle(.secondary)
        }
    }

    private var tmuxSection: some View {
        Section {
            DisclosureGroup("Type \"continue\" into tmux after an outage") {
                Stepper(value: nudgeSeconds, in: 10...900, step: 10) {
                    LabeledContent(
                        "After", value: "\(Int(manager.config.nudgeThreshold)) s offline")
                }
                Text(
                    "Only panes marked with this command are nudged. "
                        + "Mark a pane you don't type in.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text(TmuxNudge.markCommand())
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                Toggle(isOn: manager.binding(\.tmuxNudgePressesEnter)) {
                    Text("Press Enter after continue")
                    Text("Enter also submits anything already typed in that pane.")
                }
                ForEach(manager.config.tmuxTargets, id: \.self) { target in
                    LabeledContent {
                        Button("Remove", systemImage: "minus.circle.fill") {
                            manager.updateConfig { $0.tmuxTargets.removeAll { $0 == target } }
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help("Remove")
                    } label: {
                        Text(target).font(.system(.body, design: .monospaced))
                    }
                }
                HStack {
                    TextField("Pane", text: $newTmuxTarget, prompt: Text("session:window.pane"))
                        .labelsHidden()
                        .onSubmit(addTmuxTarget)
                    Button("Add", action: addTmuxTarget)
                        .disabled(newTmuxTarget.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    private var nudgeSeconds: Binding<Int> {
        Binding(
            get: { Int(manager.config.nudgeThreshold) },
            set: { seconds in manager.updateConfig { $0.nudgeThreshold = TimeInterval(seconds) } })
    }

    private func addTmuxTarget() {
        let target = newTmuxTarget.trimmingCharacters(in: .whitespaces)
        guard !target.isEmpty else { return }
        manager.updateConfig { config in
            if !config.tmuxTargets.contains(target) { config.tmuxTargets.append(target) }
        }
        newTmuxTarget = ""
    }

    // MARK: Password

    /// Fills the field when the sheet opens (`loadForField`), waiting for any
    /// in-progress SSID debounce to commit before checking or retrying so
    /// partial text is never flushed and the committed SSID's recheck keeps
    /// ownership of the notice.
    private func loadPassword() async {
        let request = hotspot.startLoad(ssid: ssidDraft.text)
        await HotspotPasswordField.readForField(
            request,
            first: {
                let answer = await HotspotPasswordField.loadedPassword(secrets.load)
                await ssidDraft.waitForPendingCommit()
                return answer
            },
            again: {
                await ssidDraft.waitForPendingCommit()
                guard !Task.isCancelled else { return ("", nil) }
                let answer = await HotspotPasswordField.loadedPassword(secrets.peek)
                await ssidDraft.waitForPendingCommit()
                return answer
            },
            finish: { read, answer in
                guard !Task.isCancelled else { return .dropped }
                return hotspot.finishRead(
                    read, ssid: ssidDraft.text, password: answer.password, notice: answer.notice)
            }
        )
    }

    /// Reads the notice again for the hotspot configured now, without a
    /// prompt and without touching the field.
    private func recheckPassword() {
        recheckPassword(hotspot.startRead(ssid: ssidDraft.text))
    }

    private func recheckPassword(_ request: HotspotPasswordField.Read) {
        ssidDraft.runRecheck {
            await HotspotPasswordField.readForField(
                request,
                first: {
                    let answer = await recheckedNotice()
                    await ssidDraft.waitForPendingCommit()
                    return answer
                },
                again: {
                    await ssidDraft.waitForPendingCommit()
                    guard !Task.isCancelled else { return ("", nil) }
                    let answer = await recheckedNotice()
                    await ssidDraft.waitForPendingCommit()
                    return answer
                },
                finish: { read, answer in
                    guard !Task.isCancelled else { return .dropped }
                    return hotspot.finishRead(
                        read, ssid: ssidDraft.text, password: answer.password,
                        notice: answer.notice)
                }
            )
        }
    }

    private func recheckedNotice() async -> (password: String, notice: String?) {
        let notice = await HotspotPasswordField.hotspotNotice(
            reported: manager.services?.status.hotspotPasswordReport,
            ssid: ssidDraft.text,
            reread: secrets.peek
        )
        return ("", notice)
    }

    /// Saves, or clears for an empty field. The button shows "Saving…"
    /// until the keychain answers; one save at a time.
    private func savePassword() {
        guard !hotspot.saving else { return }
        ssidDraft.cancelRecheck(markUnchecked: false)
        // Flush the draft to `manager.config.hotspotSSID` before saving so
        // `KeychainHotspotSecretStore` reads the current SSID and migrates
        // from the previously loaded account.
        ssidDraft.flush(commit: commitSSID)
        guard hotspot.startSave() else { return }
        if !HotspotSSID.normalized(ssidDraft.text).isEmpty {
            locationPermission.requestWhenInUse()
        }
        let password = hotspot.password
        Task {
            let outcome = await HotspotPasswordField.storePassword(password, in: secrets)
            ssidDraft.completeSave(
                outcome,
                hotspot: &hotspot,
                services: manager.services,
                recheck: recheckPassword
            )
        }
    }
}
