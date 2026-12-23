import AppKit
@testable import Insomnia
import Security
import SwiftUI
import XCTest

/// Regression tests for Settings, AppsSheet, HotspotSheet, and RunningApps
/// caching, debouncing, and background CoreWLAN loading.
@MainActor
final class SettingsPerformanceTests: XCTestCase {
    // MARK: - RunningApps

    /// Decorate-sort-undecorate snapshots `runningApplications` once, resolves
    /// each URL and icon once, caches hits across refreshes, and re-queries
    /// cleanly after per-ID or full cache invalidation.
    func testInstalledAppsDecoratesSortsAndCachesInOneSnapshot() {
        let original = RunningApps.workspace
        defer { RunningApps.workspace = original }

        var runningCalls = 0
        var urlCalls: [String] = []
        var iconCalls: [String] = []
        var genericIconCalls = 0
        let installedURLs: [String: URL] = [
            "com.example.zeta": URL(fileURLWithPath: "/Applications/Zeta.app"),
            "com.example.alpha": URL(fileURLWithPath: "/Applications/Alpha.app"),
            "com.example.beta": URL(fileURLWithPath: "/Applications/Beta.app"),
            "com.example.delta": URL(fileURLWithPath: "/Applications/Delta.app"),
            "com.example.gamma": URL(fileURLWithPath: "/Applications/Gamma.app"),
        ]
        let running: [RunningApps.RunningProcess] = [
            // First running instance wins, matching `.first(where:)`.
            .init(pid: 10, bundleID: "com.example.zeta", localizedName: "Aardvark", activationPolicy: .regular),
            .init(pid: 11, bundleID: "com.example.zeta", localizedName: "Ignored Duplicate", activationPolicy: .regular),
            .init(pid: 12, bundleID: "com.example.delta", localizedName: "delta running", activationPolicy: .accessory),
        ]

        RunningApps.workspace = RunningApps.Workspace(
            runningApplications: {
                runningCalls += 1
                return running
            },
            urlForApplication: { id in
                urlCalls.append(id)
                return installedURLs[id]
            },
            iconForFile: { path in
                iconCalls.append(path)
                return NSImage(size: NSSize(width: 16, height: 16))
            },
            genericAppIcon: {
                genericIconCalls += 1
                return NSImage(size: NSSize(width: 16, height: 16))
            },
            currentBundleID: { "com.insomnia.app" }
        )

        let ids = [
            "com.example.missing1",
            "com.example.zeta",
            "com.example.gamma",
            "com.example.missing2",
            "com.example.beta",
            "com.example.delta",
            "com.example.alpha",
        ]

        let first = RunningApps.installedApps(from: ids)
        XCTAssertEqual(first.map(\.bundleID), [
            "com.example.zeta",   // running name: "Aardvark"
            "com.example.alpha",  // disk name: "Alpha"
            "com.example.beta",   // disk name: "Beta"
            "com.example.delta",  // running name: "delta running"
            "com.example.gamma",  // disk name: "Gamma"
        ])
        XCTAssertEqual(first.map(\.displayName), ["Aardvark", "Alpha", "Beta", "delta running", "Gamma"])
        XCTAssertEqual(runningCalls, 1, "sorting must reuse one runningApplications snapshot")
        XCTAssertEqual(urlCalls.count, ids.count, "each bundle ID queried once")
        XCTAssertEqual(iconCalls.count, 5, "each installed icon loaded once")
        XCTAssertEqual(genericIconCalls, 0)

        // Second pass reuses cached URLs and icons (including negative misses).
        let second = RunningApps.installedApps(from: ids, running: running)
        XCTAssertEqual(second.map(\.bundleID), first.map(\.bundleID))
        XCTAssertEqual(runningCalls, 1, "passing a shared snapshot avoids an extra workspace query")
        XCTAssertEqual(urlCalls.count, ids.count, "warm cache makes no Launch Services queries")
        XCTAssertEqual(iconCalls.count, 5, "warm cache makes no IconServices queries")
        XCTAssertTrue(first[0].icon === second[0].icon)

        // Single-ID invalidation re-queries only that app.
        RunningApps.invalidateCache(for: "com.example.alpha")
        _ = RunningApps.installedApps(from: ids, running: running)
        XCTAssertEqual(urlCalls.count, ids.count + 1)
        XCTAssertEqual(iconCalls.count, 6)

        // Full invalidation drops all cached URLs and icons.
        RunningApps.invalidateCache()
        _ = RunningApps.installedApps(from: ids, running: running)
        XCTAssertEqual(urlCalls.count, ids.count * 2 + 1)
        XCTAssertEqual(iconCalls.count, 11)
    }

    /// `summary(of:)` resolves `urlForApplication` once per ID, counts all
    /// installed apps, snapshots running applications once (or zero times when
    /// none are installed), and only computes display names for the first 3.
    func testSummaryResolvesURLOnceCountsAllAndSnapshotsOnce() {
        let original = RunningApps.workspace
        defer { RunningApps.workspace = original }

        var runningCalls = 0
        var urlCalls: [String] = []
        var iconCalls = 0
        let installedURLs: [String: URL] = [
            "com.example.one": URL(fileURLWithPath: "/Applications/One.app"),
            "com.example.two": URL(fileURLWithPath: "/Applications/Two.app"),
            "com.example.three": URL(fileURLWithPath: "/Applications/Three.app"),
            "com.example.four": URL(fileURLWithPath: "/Applications/Four.app"),
            "com.example.five": URL(fileURLWithPath: "/Applications/Five.app"),
        ]

        RunningApps.workspace = RunningApps.Workspace(
            runningApplications: {
                runningCalls += 1
                return [
                    .init(pid: 20, bundleID: "com.example.two", localizedName: "Two Live", activationPolicy: .regular),
                ]
            },
            urlForApplication: { id in
                urlCalls.append(id)
                return installedURLs[id]
            },
            iconForFile: { _ in
                iconCalls += 1
                return NSImage(size: NSSize(width: 16, height: 16))
            },
            genericAppIcon: { NSImage(size: NSSize(width: 16, height: 16)) },
            currentBundleID: { "com.insomnia.app" }
        )

        // None installed skips `runningApplications` altogether.
        XCTAssertEqual(RunningApps.summary(of: ["com.example.nope"]), "None on this Mac")
        XCTAssertEqual(runningCalls, 0)
        XCTAssertEqual(urlCalls, ["com.example.nope"])

        let ids = [
            "com.example.missingA",
            "com.example.one",
            "com.example.two",
            "com.example.missingB",
            "com.example.three",
            "com.example.four",
            "com.example.five",
        ]
        XCTAssertEqual(RunningApps.summary(of: ids), "One, Two Live, Three and 2 more")
        XCTAssertEqual(runningCalls, 1)
        XCTAssertEqual(urlCalls.count, 1 + ids.count, "each ID checked once, not twice")
        XCTAssertEqual(iconCalls, 0)

        // Second call hits the URL cache and does zero Launch Services queries.
        let sharedNames = RunningApps.runningNamesSnapshot()
        XCTAssertEqual(
            RunningApps.summary(of: ids, runningNames: sharedNames),
            "One, Two Live, Three and 2 more")
        XCTAssertEqual(urlCalls.count, 1 + ids.count)
    }

    /// `candidates(excluding:)` excludes listed apps, Apple apps, Insomnia
    /// itself, prohibited processes, and duplicates, while keeping `.accessory`
    /// (`LSUIElement`) menu bar apps sorted by name.
    func testCandidatesExcludesListedAppsInASetAndIncludesAccessoryApps() {
        let original = RunningApps.workspace
        defer { RunningApps.workspace = original }

        var runningCalls = 0
        RunningApps.workspace = RunningApps.Workspace(
            runningApplications: {
                runningCalls += 1
                return [
                    .init(pid: 1, bundleID: "com.apple.Safari", localizedName: "Safari", activationPolicy: .regular),
                    .init(pid: 2, bundleID: "com.insomnia.app", localizedName: "Insomnia", activationPolicy: .accessory),
                    .init(pid: 3, bundleID: "com.example.excluded", localizedName: "Excluded", activationPolicy: .regular),
                    .init(pid: 4, bundleID: "com.example.helper", localizedName: "Helper", activationPolicy: .prohibited),
                    .init(pid: 5, bundleID: "com.example.zebra", localizedName: "Zebra", activationPolicy: .regular),
                    .init(pid: 6, bundleID: "com.example.zebra", localizedName: "Zebra Duplicate", activationPolicy: .regular),
                    .init(pid: 7, bundleID: "com.example.alpha", localizedName: "alpha", activationPolicy: .accessory),
                    .init(pid: 8, bundleID: nil, localizedName: "NoBundle", activationPolicy: .regular),
                ]
            },
            urlForApplication: { _ in nil },
            iconForFile: { _ in NSImage(size: NSSize(width: 16, height: 16)) },
            genericAppIcon: { NSImage(size: NSSize(width: 16, height: 16)) },
            currentBundleID: { "com.insomnia.app" }
        )

        let entries = RunningApps.candidates(excluding: ["com.example.excluded"])
        XCTAssertEqual(runningCalls, 1)
        XCTAssertEqual(entries, [
            RunningApps.Entry(bundleID: "com.example.alpha", name: "alpha"),
            RunningApps.Entry(bundleID: "com.example.zebra", name: "Zebra"),
        ])
    }

    /// Single-pass live parity check against direct `NSWorkspace.shared` calls
    /// to verify `installedApps(from:)` matches the exact order, names, and icons.
    func testInstalledAppsMatchesDirectNSWorkspaceResults() {
        RunningApps.invalidateCache()
        let listed = Config().listedApps
        let resolved = RunningApps.installedApps(from: listed)

        let rawRunning = NSWorkspace.shared.runningApplications
        func directName(_ id: String, url: URL) -> String {
            if let app = rawRunning.first(where: { $0.bundleIdentifier == id }),
                let name = app.localizedName
            {
                return name
            }
            return url.deletingPathExtension().lastPathComponent
        }
        let expected: [(bundleID: String, name: String)] = listed.compactMap { id in
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else {
                return nil
            }
            return (id, directName(id, url: url))
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        XCTAssertEqual(resolved.map(\.bundleID), expected.map(\.bundleID))
        XCTAssertEqual(resolved.map(\.displayName), expected.map(\.name))
        for app in resolved {
            XCTAssertNotEqual(app.icon.size, .zero)
        }
    }

    /// `AppsSheet.wouldFreezeNames` returns early without enumerating running
    /// apps when `freezeAllApps` is off, and reuses `RunningProcess.freezeRunningApp`
    /// when `freezeAllApps` is on.
    func testAppsSheetWouldFreezeSkipsRunningAppsWhenFreezeAllIsOff() {
        var config = Config()
        config.freezeAllApps = false
        var runningAppsCalls = 0

        let off = AppsSheet.wouldFreezeNames(config: config, selfBundleId: "com.insomnia.app") {
            runningAppsCalls += 1
            return [RunningApp(pid: 100, bundleId: "com.example.game", name: "Game", activationPolicy: .regular)]
        }
        XCTAssertEqual(off, [])
        XCTAssertEqual(runningAppsCalls, 0, "freezeAllApps == false must not call Freezer.runningApps()")

        config.freezeAllApps = true
        let snapshot: [RunningApps.RunningProcess] = [
            .init(pid: 101, bundleID: "com.example.beta", localizedName: "Beta", activationPolicy: .regular),
            .init(pid: 102, bundleID: "com.example.alpha", localizedName: "Alpha", activationPolicy: .regular),
            .init(pid: 103, bundleID: "com.apple.Finder", localizedName: "Finder", activationPolicy: .regular),
            .init(pid: 104, bundleID: "com.example.menubar", localizedName: "MenuBar", activationPolicy: .accessory),
        ]
        let on = AppsSheet.wouldFreezeNames(config: config, selfBundleId: "com.insomnia.app") {
            runningAppsCalls += 1
            return snapshot.map(\.freezeRunningApp)
        }
        XCTAssertEqual(runningAppsCalls, 1)
        XCTAssertEqual(on, ["Alpha", "Beta"])
    }

    // MARK: - HotspotSheet SSID debouncing, flushing, and Keychain migration

    /// Typing a 15-character SSID commits `config.json` once and triggers one
    /// Keychain recheck after the debounce pause instead of 15 times.
    func testHotspotSSIDDraftDebounces15CharEditToSingleConfigWriteAndRecheck() async throws {
        let h = Harness()
        defer { h.home.destroy() }
        let manager = h.makeManager()
        let draft = HotspotSSIDDraft(initial: manager.config.hotspotSSID, debounceDelay: .milliseconds(60))

        var commitCalls = 0
        var recheckCalls = 0
        var lastInode = configInode(at: h.home.paths.configFile)
        var diskWrites = 0

        let target = "My iPhone 15Pro"
        XCTAssertEqual(target.count, 15)
        var prefix = ""
        for ch in target {
            prefix.append(ch)
            draft.edit(
                prefix,
                commit: { value in
                    commitCalls += 1
                    manager.updateConfig { $0.hotspotSSID = value }
                    let inode = self.configInode(at: h.home.paths.configFile)
                    if inode != lastInode {
                        diskWrites += 1
                        lastInode = inode
                    }
                },
                recheck: { recheckCalls += 1 }
            )
        }

        // Immediately after typing: UI sees the draft, disk and Keychain have not run.
        XCTAssertEqual(draft.text, target)
        XCTAssertTrue(draft.hasPendingCommit)
        XCTAssertEqual(manager.config.hotspotSSID, "")
        XCTAssertEqual(commitCalls, 0)
        XCTAssertEqual(diskWrites, 0)
        XCTAssertEqual(recheckCalls, 0)

        await draft.waitForPendingCommit()

        XCTAssertFalse(draft.hasPendingCommit)
        XCTAssertEqual(manager.config.hotspotSSID, target)
        XCTAssertEqual(try h.store.loadConfig()?.hotspotSSID, target)
        XCTAssertEqual(commitCalls, 1)
        XCTAssertEqual(diskWrites, 1)
        XCTAssertEqual(recheckCalls, 1)
    }

    /// Flushing `HotspotSSIDDraft` right before `savePassword()` writes the
    /// draft to `manager.config.hotspotSSID` before `KeychainHotspotSecretStore`
    /// reads it, preserving Keychain account migration from the old SSID.
    func testHotspotSSIDDraftFlushesBeforeSaveAndPreservesKeychainMigration() async throws {
        let h = Harness()
        defer { h.home.destroy() }
        let manager = h.makeManager()
        manager.updateConfig { $0.hotspotSSID = "Phone" }

        let keychain = FakeKeychainStore()
        try keychain.set(service: KeychainStore.service, account: "Phone", value: "oldpw")
        let secrets = KeychainHotspotSecretStore(keychain: keychain, queue: KeychainQueue()) {
            manager.config.hotspotSSID
        }
        // Sheet opens and loads "Phone" (sets KeychainHotspotSecretStore.selectedSSID).
        let loaded = try await secrets.load()
        XCTAssertEqual(loaded, "oldpw")

        // Use a long debounce so it cannot fire during the test.
        let draft = HotspotSSIDDraft(initial: manager.config.hotspotSSID, debounceDelay: .seconds(10))
        var recheckCalls = 0
        draft.edit(
            "Other Phone",
            commit: { value in manager.updateConfig { $0.hotspotSSID = value } },
            recheck: { recheckCalls += 1 }
        )
        XCTAssertEqual(manager.config.hotspotSSID, "Phone", "debounced edit not yet committed")

        // Save flushes draft synchronously without a pre-save recheck.
        draft.flush { value in manager.updateConfig { $0.hotspotSSID = value } }
        XCTAssertEqual(manager.config.hotspotSSID, "Other Phone")
        XCTAssertFalse(draft.hasPendingCommit)
        XCTAssertEqual(recheckCalls, 0)

        let outcome = await HotspotPasswordField.storePassword("newpw", in: secrets)
        XCTAssertEqual(outcome, .stored(.init(ssid: "Other Phone", password: "newpw", removed: "Phone")))
        XCTAssertEqual(try keychain.get(service: KeychainStore.service, account: "Other Phone"), "newpw")
        XCTAssertNil(try keychain.get(service: KeychainStore.service, account: "Phone"))
        XCTAssertEqual(try h.store.loadConfig()?.hotspotSSID, "Other Phone")
    }

    /// Submit flushes immediately and rechecks once; dismiss flushes without
    /// starting a recheck; whitespace-only edits commit without rechecking.
    func testHotspotSSIDDraftFlushOnSubmitDismissAndWhitespaceEdit() async throws {
        let h = Harness()
        defer { h.home.destroy() }
        let manager = h.makeManager()
        manager.updateConfig { $0.hotspotSSID = "Phone" }

        let draft = HotspotSSIDDraft(initial: manager.config.hotspotSSID, debounceDelay: .milliseconds(80))
        var rechecks = 0

        // 1. Whitespace-only edit commits config but skips Keychain recheck.
        draft.edit(
            "Phone ",
            commit: { value in manager.updateConfig { $0.hotspotSSID = value } },
            recheck: { rechecks += 1 }
        )
        draft.flush(
            commit: { value in manager.updateConfig { $0.hotspotSSID = value } },
            recheck: { rechecks += 1 }
        )
        XCTAssertEqual(manager.config.hotspotSSID, "Phone ")
        XCTAssertEqual(rechecks, 0, "normalized SSID did not change")

        // 2. Submit commits and rechecks immediately, cancelling the debounce timer.
        draft.edit(
            "Office Phone",
            commit: { value in manager.updateConfig { $0.hotspotSSID = value } },
            recheck: { rechecks += 1 }
        )
        draft.flush(
            commit: { value in manager.updateConfig { $0.hotspotSSID = value } },
            recheck: { rechecks += 1 }
        )
        XCTAssertEqual(manager.config.hotspotSSID, "Office Phone")
        XCTAssertEqual(rechecks, 1)

        // 3. Dismiss commits without starting a recheck.
        draft.edit(
            "Travel Phone",
            commit: { value in manager.updateConfig { $0.hotspotSSID = value } },
            recheck: { rechecks += 1 }
        )
        draft.flush { value in manager.updateConfig { $0.hotspotSSID = value } }
        XCTAssertEqual(manager.config.hotspotSSID, "Travel Phone")
        XCTAssertEqual(rechecks, 1)

        // Wait past debounce delay to prove cancelled timers do not fire late.
        try await Task.sleep(for: .milliseconds(140))
        XCTAssertEqual(rechecks, 1)
    }

    /// Cancelling an active recheck when the user resumes typing ensures that
    /// even editing back to the prior SSID still triggers a fresh recheck.
    func testCancelledRecheckStillRechecksWhenEditedBackToPreviousSSID() async throws {
        var committed = "Phone"
        var recheckSSIDs: [String] = []
        let draft = HotspotSSIDDraft(initial: committed, debounceDelay: .milliseconds(40))

        draft.edit(
            "Other",
            commit: { committed = $0 },
            recheck: {
                recheckSSIDs.append(committed)
                draft.runRecheck { try? await Task.sleep(for: .seconds(10)) }
            }
        )
        await draft.waitForPendingCommit()
        XCTAssertEqual(recheckSSIDs, ["Other"])
        XCTAssertTrue(draft.hasActiveRecheck)

        // Editing back to "Phone" cancels the active recheck and marks unchecked.
        draft.edit(
            "Phone",
            commit: { committed = $0 },
            recheck: { recheckSSIDs.append(committed) }
        )
        XCTAssertFalse(draft.hasActiveRecheck)
        await draft.waitForPendingCommit()
        XCTAssertEqual(committed, "Phone")
        XCTAssertEqual(recheckSSIDs, ["Other", "Phone"])
    }

    /// Sol S1: An SSID edit made while a save waits still persists when its
    /// debounce fires, but if the save fails before the debounce fires, that
    /// pending timer must not run a delayed recheck that erases the save error.
    func testFailedSaveBeforePendingSSIDDebounceDoesNotEraseSaveError() async throws {
        let h = Harness()
        defer { h.home.destroy() }
        let manager = h.makeManager()
        manager.updateConfig { $0.hotspotSSID = "Phone" }

        final class GatedRefusingKeychain: KeychainStoring, @unchecked Sendable {
            let entered = XCTestExpectation(description: "save entered keychain")
            private let releaseSem = DispatchSemaphore(value: 0)
            func release() { releaseSem.signal() }
            func get(service: String, account: String) throws -> String? { nil }
            func set(service: String, account: String, value: String) throws {
                entered.fulfill()
                releaseSem.wait()
                throw KeychainError(status: errSecUserCanceled)
            }
            func delete(service: String, account: String) throws {}
        }

        let keychain = GatedRefusingKeychain()
        let secrets = KeychainHotspotSecretStore(keychain: keychain, queue: KeychainQueue()) {
            manager.config.hotspotSSID
        }
        let draft = HotspotSSIDDraft(initial: manager.config.hotspotSSID, debounceDelay: .milliseconds(400))
        var field = HotspotPasswordField()
        var rechecks = 0

        field.edit("pw")
        XCTAssertTrue(field.startSave())
        let saving = Task { await HotspotPasswordField.storePassword("pw", in: secrets) }
        await fulfillment(of: [keychain.entered], timeout: 5)

        // User edits SSID while save waits on the keychain dialog.
        draft.edit(
            "Other Phone",
            commit: { value in manager.updateConfig { $0.hotspotSSID = value } },
            recheck: {
                rechecks += 1
                let req = field.startRead(ssid: draft.text)
                _ = field.finishRead(req, ssid: draft.text, password: "", notice: nil)
            }
        )

        // Save fails before the debounce fires.
        keychain.release()
        let outcome = await saving.value
        XCTAssertTrue(draft.hasPendingCommit)
        draft.completeSave(outcome, hotspot: &field, services: nil) { _ in rechecks += 1 }
        let expectedNotice = outcome.notice
        XCTAssertNotNil(expectedNotice)

        // Wait for the debounce commit: SSID persists, error stays, no recheck runs.
        await draft.waitForPendingCommit()
        XCTAssertEqual(manager.config.hotspotSSID, "Other Phone")
        XCTAssertEqual(rechecks, 0, "pending edit from during a failed save must not erase the error")
        XCTAssertEqual(field.notice, expectedNotice)

        // A new edit made AFTER the save answered still triggers a recheck.
        draft.edit(
            "Third Phone",
            commit: { value in manager.updateConfig { $0.hotspotSSID = value } },
            recheck: { rechecks += 1 }
        )
        await draft.waitForPendingCommit()
        XCTAssertEqual(manager.config.hotspotSSID, "Third Phone")
        XCTAssertEqual(rechecks, 1)
    }

    /// Sol S6 & S7: Exercises the production `completeSave` path when an SSID
    /// committed during a blocked save left an obsolete recheck pending.
    /// `completeSave` must cancel that recheck so a trailing-space edit
    /// afterwards does not start a fresh read and erase the save error.
    func testTrailingSpaceAfterFailedSaveWithObsoleteRecheckKeepsSaveError() async throws {
        var committed = "Phone"
        var field = HotspotPasswordField()
        let draft = HotspotSSIDDraft(initial: committed, debounceDelay: .milliseconds(50))
        var rechecksStarted = 0

        func startRecheck() {
            rechecksStarted += 1
            let req = field.startRead(ssid: draft.text)
            draft.runRecheck {
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled else { return }
                _ = field.finishRead(req, ssid: draft.text, password: "", notice: nil)
            }
        }

        // Save starts, then user edits SSID to "Other" and lets debounce commit
        // while the save is still blocked, spawning an obsolete in-flight recheck.
        XCTAssertTrue(field.startSave())
        draft.edit(
            "Other",
            commit: { committed = $0 },
            recheck: { startRecheck() }
        )
        await draft.waitForPendingCommit()
        XCTAssertEqual(committed, "Other")
        XCTAssertEqual(rechecksStarted, 1)
        XCTAssertTrue(draft.hasActiveRecheck)

        // Production save-completion path must cancel the obsolete recheck.
        let failure = HotspotStoreOutcome.failed(notice: "Save refused")
        draft.completeSave(failure, hotspot: &field, services: nil) { _ in rechecksStarted += 1 }
        XCTAssertFalse(draft.hasActiveRecheck, "completeSave must cancel an obsolete recheck")

        // Trailing-space edit afterwards must not trigger a fresh recheck or clear the error.
        draft.edit(
            "Other ",
            commit: { committed = $0 },
            recheck: { startRecheck() }
        )
        await draft.waitForPendingCommit()
        XCTAssertEqual(committed, "Other ")
        XCTAssertEqual(rechecksStarted, 1, "trailing space after failed save must not start a new recheck")
        XCTAssertEqual(field.notice, "Save refused")
    }

    /// Sol S2: An initial password load finishing mid-edit waits for the
    /// pending debounce to commit rather than flushing partial text, and the
    /// committed SSID's recheck still owns the notice even when an earlier
    /// recheck had overtaken the load's notice token.
    func testLoadFinishingMidEditDefersRetryUntilCommitAndPreservesUnreadableNotice() async throws {
        final class UnreadableOtherKeychain: KeychainStoring, @unchecked Sendable {
            let loadEntered = XCTestExpectation(description: "initial load entered keychain")
            let loadReturning = XCTestExpectation(description: "initial load returning from keychain")
            private let releaseLoad = DispatchSemaphore(value: 0)
            private let lock = NSLock()
            private var _reads: [String] = []
            var reads: [String] { lock.withLock { _reads } }
            func releaseInitialLoad() { releaseLoad.signal() }

            func get(service: String, account: String) throws -> String? {
                let firstRead = lock.withLock {
                    _reads.append(account)
                    return _reads.count == 1
                }
                if firstRead {
                    loadEntered.fulfill()
                    releaseLoad.wait()
                    loadReturning.fulfill()
                    return "oldpw"
                }
                if account == "Other Phone" {
                    throw KeychainError(status: errSecAuthFailed)
                }
                return nil
            }
            func set(service: String, account: String, value: String) throws {}
            func delete(service: String, account: String) throws {}
        }

        let h = Harness()
        defer { h.home.destroy() }
        let manager = h.makeManager()
        manager.updateConfig { $0.hotspotSSID = "Phone" }

        let keychain = UnreadableOtherKeychain()
        let secrets = KeychainHotspotSecretStore(keychain: keychain, queue: KeychainQueue()) {
            manager.config.hotspotSSID
        }
        let draft = HotspotSSIDDraft(initial: manager.config.hotspotSSID, debounceDelay: .milliseconds(400))
        var field = HotspotPasswordField()
        var committedHistory: [String] = []
        let recheckDone = expectation(description: "committed SSID recheck finished")

        func startRecheck(fulfillOnFinish: Bool = false) {
            let req = field.startRead(ssid: draft.text)
            draft.runRecheck {
                await HotspotPasswordField.readForField(
                    req,
                    first: {
                        let notice = await HotspotPasswordField.hotspotNotice(
                            reported: nil, ssid: draft.text, reread: secrets.peek)
                        await draft.waitForPendingCommit()
                        return ("", notice)
                    },
                    again: {
                        await draft.waitForPendingCommit()
                        guard !Task.isCancelled else { return ("", nil) }
                        let notice = await HotspotPasswordField.hotspotNotice(
                            reported: nil, ssid: draft.text, reread: secrets.peek)
                        await draft.waitForPendingCommit()
                        return ("", notice)
                    },
                    finish: { read, answer in
                        guard !Task.isCancelled else { return .dropped }
                        return field.finishRead(
                            read, ssid: draft.text, password: answer.password, notice: answer.notice)
                    }
                )
                if fulfillOnFinish, !Task.isCancelled {
                    recheckDone.fulfill()
                }
            }
        }

        // 1. Sheet opens: startLoad takes token 1.
        let loadRequest = field.startLoad(ssid: draft.text)
        let loadTask = Task {
            await HotspotPasswordField.readForField(
                loadRequest,
                first: {
                    let answer = await HotspotPasswordField.loadedPassword(secrets.load)
                    await draft.waitForPendingCommit()
                    return answer
                },
                again: {
                    await draft.waitForPendingCommit()
                    guard !Task.isCancelled else { return ("", nil) }
                    let answer = await HotspotPasswordField.loadedPassword(secrets.peek)
                    await draft.waitForPendingCommit()
                    return answer
                },
                finish: { read, answer in
                    guard !Task.isCancelled else { return .dropped }
                    return field.finishRead(
                        read, ssid: draft.text, password: answer.password, notice: answer.notice)
                }
            )
        }
        await fulfillment(of: [keychain.loadEntered], timeout: 5)

        // 2. A newer recheck takes token 2 while the load is still waiting.
        startRecheck()

        // 3. User starts typing partial "O" (cancelling token 2), then load answers mid-edit.
        draft.edit(
            "O",
            commit: { value in
                committedHistory.append(value)
                manager.updateConfig { $0.hotspotSSID = value }
            },
            recheck: { startRecheck(fulfillOnFinish: true) }
        )
        keychain.releaseInitialLoad()
        await fulfillment(of: [keychain.loadReturning], timeout: 5)
        await Task.yield()
        await Task.yield()

        // Partial "O" must NOT have been flushed while the user is still typing.
        XCTAssertTrue(draft.hasPendingCommit)
        XCTAssertEqual(committedHistory, [])
        XCTAssertEqual(manager.config.hotspotSSID, "Phone")

        // 4. User finishes typing "Other Phone" before debounce expires.
        draft.edit(
            "Other Phone",
            commit: { value in
                committedHistory.append(value)
                manager.updateConfig { $0.hotspotSSID = value }
            },
            recheck: { startRecheck(fulfillOnFinish: true) }
        )

        await loadTask.value
        await fulfillment(of: [recheckDone], timeout: 5)

        XCTAssertEqual(committedHistory, ["Other Phone"], "partial SSID must never be flushed")
        XCTAssertEqual(manager.config.hotspotSSID, "Other Phone")
        XCTAssertEqual(field.password, "")
        XCTAssertEqual(
            field.notice, HotspotPasswordProblem.unreadable.settingsNotice,
            "committed SSID's recheck must surface the unreadable notice")
        XCTAssertFalse(keychain.reads.contains("O"), "partial SSID must never hit the keychain")
    }

    /// Sol S2: A failover password report arriving while an SSID edit is
    /// debouncing does not flush partial text, and guarantees a fresh recheck
    /// once the edit commits (even if the normalized SSID ends up unchanged).
    func testFailoverReportMidEditDefersRecheckWithoutFlushingPartialSSID() async throws {
        let h = Harness()
        defer { h.home.destroy() }
        let manager = h.makeManager()
        manager.updateConfig { $0.hotspotSSID = "Phone" }

        let draft = HotspotSSIDDraft(initial: manager.config.hotspotSSID, debounceDelay: .milliseconds(80))
        var commits: [String] = []
        var rechecks = 0

        // User starts typing a trailing space (same normalized SSID).
        draft.edit(
            "Phone ",
            commit: { value in
                commits.append(value)
                manager.updateConfig { $0.hotspotSSID = value }
            },
            recheck: { rechecks += 1 }
        )

        // Failover report arrives mid-edit: production handler defers without flushing.
        XCTAssertTrue(draft.hasPendingCommit)
        draft.handlePasswordReportChange { rechecks += 1 }
        XCTAssertEqual(commits, [])
        XCTAssertEqual(manager.config.hotspotSSID, "Phone")
        XCTAssertEqual(rechecks, 0)

        await draft.waitForPendingCommit()
        XCTAssertEqual(commits, ["Phone "])
        XCTAssertEqual(rechecks, 1, "deferred failover report must recheck when the edit commits")
    }

    /// Editing the SSID while a Keychain save waits on a dialog still rejects
    /// the stale button state, defers rechecking until the edited SSID commits,
    /// and clears a failover report for the removed account (Greptile migration case).
    func testSSIDEditedWhileSaveWaitsPreservesMigrationAndStaleAnswerRejection() async throws {
        let h = Harness()
        defer { h.home.destroy() }
        let manager = h.makeManager()
        manager.updateConfig { $0.hotspotSSID = "Phone" }

        let services = AppServices(
            paths: h.home.paths,
            notifier: RecordingNotifier(),
            audio: FakeAudioControl(),
            processControl: FakeProcessControl(),
            locationPermission: LocationPermission(authorizationStatus: .authorizedAlways)
        )
        services.status.hotspotPasswordReport = HotspotPasswordReport(ssid: "Phone", problem: .unreadable)

        let keychain = BlockingKeychain(items: ["\(KeychainStore.service)/Phone": "old"])
        let secrets = KeychainHotspotSecretStore(keychain: keychain, queue: KeychainQueue()) {
            manager.config.hotspotSSID
        }
        _ = try await secrets.load()

        let draft = HotspotSSIDDraft(initial: manager.config.hotspotSSID, debounceDelay: .milliseconds(400))
        var field = HotspotPasswordField()
        var deferredRechecks = 0
        var immediateRechecks = 0
        draft.edit("Other Phone", commit: { v in manager.updateConfig { $0.hotspotSSID = v } }, recheck: {})
        draft.flush { v in manager.updateConfig { $0.hotspotSSID = v } }
        field.edit("pw")
        XCTAssertTrue(field.startSave())

        let saving = Task { await HotspotPasswordField.storePassword("pw", in: secrets) }
        await fulfillment(of: [keychain.entered], timeout: 5)

        // User edits SSID back to "Phone" while the save dialog is still open (debounce pending).
        draft.edit(
            "Phone",
            commit: { v in manager.updateConfig { $0.hotspotSSID = v } },
            recheck: { deferredRechecks += 1 }
        )
        XCTAssertEqual(manager.config.hotspotSSID, "Other Phone")

        keychain.release()
        let outcome = await saving.value
        XCTAssertTrue(draft.hasPendingCommit)
        draft.completeSave(outcome, hotspot: &field, services: services) { _ in immediateRechecks += 1 }

        XCTAssertEqual(outcome, .stored(.init(ssid: "Other Phone", password: "pw", removed: "Phone")))
        XCTAssertEqual(field.buttonTitle(ssid: draft.text), "Save")
        XCTAssertNil(services.status.hotspotPasswordReport, "the save removed Phone's unreadable item")
        XCTAssertEqual(immediateRechecks, 0, "pending edit defers recheck until commit")
        XCTAssertFalse(keychain.gaveUp)

        // Once the pending edit finishes debouncing, "Phone" commits and rechecks cleanly.
        await draft.waitForPendingCommit()
        XCTAssertEqual(manager.config.hotspotSSID, "Phone")
        XCTAssertEqual(deferredRechecks, 1)
    }

    /// `rememberedNetworks()` runs off `@MainActor` so opening `HotspotSheet`
    /// never blocks the main thread, and a newer fetch cancels an older stale one.
    func testRememberedNetworksRunsOffMainActorAndCancelsStaleFetches() async {
        let enteredFirst = expectation(description: "first fetch entered background queue")
        let releaseFirst = DispatchSemaphore(value: 0)
        let appliedSecond = expectation(description: "second fetch applied on main actor")

        let firstRanOffMain = Locked(false)
        let secondRanOffMain = Locked(false)
        var appliedResults: [[String]] = []
        var task: Task<Void, Never>?

        HotspotSheet.refreshKnownNetworks(
            replacing: &task,
            fetch: {
                firstRanOffMain.value = !Thread.isMainThread
                enteredFirst.fulfill()
                releaseFirst.wait()
                return ["Stale Network"]
            },
            apply: { networks in
                appliedResults.append(networks)
            }
        )

        // Main actor stays responsive while fetch 1 is blocked on the background queue.
        await fulfillment(of: [enteredFirst], timeout: 5)
        XCTAssertTrue(firstRanOffMain.value, "CoreWLAN fetch must run off the main thread")

        // A second fetch (e.g. Location permission granted) cancels fetch 1.
        HotspotSheet.refreshKnownNetworks(
            replacing: &task,
            fetch: {
                secondRanOffMain.value = !Thread.isMainThread
                return ["Fresh iPhone"]
            },
            apply: { networks in
                appliedResults.append(networks)
                appliedSecond.fulfill()
            }
        )

        releaseFirst.signal()
        await fulfillment(of: [appliedSecond], timeout: 5)

        XCTAssertTrue(secondRanOffMain.value, "second CoreWLAN fetch must run off the main thread")
        XCTAssertEqual(appliedResults, [["Fresh iPhone"]], "cancelled fetch must not overwrite with stale results")
    }

    private func configInode(at url: URL) -> UInt64? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber]) as? UInt64
    }
}
