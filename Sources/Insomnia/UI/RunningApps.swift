import AppKit
import UniformTypeIdentifiers

/// Apps as Settings shows them: names, icons, summaries, and the running
/// apps Add App offers, everything with a bundle ID that is not Apple's own.
@MainActor
enum RunningApps {
    struct Entry: Hashable {
        let bundleID: String
        let name: String
    }

    /// A listed app present on this Mac, with its Launch Services URL,
    /// display name and icon resolved up front so SwiftUI lists do not
    /// re-run workspace IPC during sorting or row rendering.
    struct InstalledApp: Identifiable {
        let bundleID: String
        let url: URL
        let displayName: String
        let icon: NSImage

        var id: String { bundleID }
    }

    /// Snapshot of a running app for single-pass lookups, freeze preview, and tests.
    struct RunningProcess: Equatable, Sendable {
        let pid: Int32
        let bundleID: String?
        let localizedName: String?
        let activationPolicy: RunningApp.ActivationPolicy

        init(
            pid: Int32 = 0,
            bundleID: String?,
            localizedName: String?,
            activationPolicy: RunningApp.ActivationPolicy
        ) {
            self.pid = pid
            self.bundleID = bundleID
            self.localizedName = localizedName
            self.activationPolicy = activationPolicy
        }

        init(_ app: NSRunningApplication) {
            pid = app.processIdentifier
            bundleID = app.bundleIdentifier
            localizedName = app.localizedName
            activationPolicy = RunningApp.ActivationPolicy(app.activationPolicy)
        }

        var freezeRunningApp: RunningApp {
            RunningApp(
                pid: pid,
                bundleId: bundleID,
                name: localizedName ?? bundleID ?? "pid \(pid)",
                activationPolicy: activationPolicy
            )
        }
    }

    /// Workspace calls behind `RunningApps`, swappable in tests to assert
    /// batching and cache invalidation without touching Launch Services.
    struct Workspace {
        var runningApplications: @MainActor () -> [RunningProcess]
        var urlForApplication: @MainActor (String) -> URL?
        var iconForFile: @MainActor (String) -> NSImage
        var genericAppIcon: @MainActor () -> NSImage
        var currentBundleID: @MainActor () -> String?

        static let live = Workspace(
            runningApplications: {
                NSWorkspace.shared.runningApplications.map(RunningProcess.init)
            },
            urlForApplication: { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) },
            iconForFile: { NSWorkspace.shared.icon(forFile: $0) },
            genericAppIcon: { NSWorkspace.shared.icon(for: .applicationBundle) },
            currentBundleID: { Bundle.main.bundleIdentifier }
        )
    }

    private enum CachedURL {
        case installed(URL)
        case missing

        var url: URL? {
            if case let .installed(url) = self { return url }
            return nil
        }
    }

    static var workspace: Workspace = .live {
        didSet { invalidateCache() }
    }

    private static var urlCache: [String: CachedURL] = [:]
    private static var iconCache: [String: NSImage] = [:]
    private static var cachedGenericIcon: NSImage?

    /// Drops cached Launch Services URLs and icons so the next lookup
    /// re-queries macOS.
    static func invalidateCache() {
        urlCache.removeAll(keepingCapacity: true)
        iconCache.removeAll(keepingCapacity: true)
        cachedGenericIcon = nil
    }

    /// Drops the cached Launch Services URL and icon for one bundle ID.
    static func invalidateCache(for bundleID: String) {
        urlCache.removeValue(forKey: bundleID)
        iconCache.removeValue(forKey: bundleID)
    }

    /// Snapshots running applications once into `bundleID -> localizedName`,
    /// preserving the first matching process for each bundle ID.
    static func runningNamesSnapshot(
        from running: [RunningProcess]? = nil
    ) -> [String: String] {
        let processes = running ?? workspace.runningApplications()
        var names: [String: String] = [:]
        names.reserveCapacity(processes.count)
        var seen = Set<String>()
        seen.reserveCapacity(processes.count)
        for app in processes {
            guard let id = app.bundleID, seen.insert(id).inserted else { continue }
            if let name = app.localizedName {
                names[id] = name
            }
        }
        return names
    }

    /// Resolves and sorts installed apps from `bundleIDs` in a single pass
    /// (decorate-sort-undecorate), reusing one running-applications snapshot
    /// and cached Launch Services URLs and icons.
    static func installedApps(
        from bundleIDs: [String],
        running: [RunningProcess]? = nil
    ) -> [InstalledApp] {
        guard !bundleIDs.isEmpty else { return [] }
        var installed: [(bundleID: String, url: URL)] = []
        installed.reserveCapacity(bundleIDs.count)
        for id in bundleIDs {
            if let url = applicationURL(for: id) {
                installed.append((id, url))
            }
        }
        guard !installed.isEmpty else { return [] }
        let runningNames = runningNamesSnapshot(from: running)
        return installed.map { item in
            let name = displayName(for: item.bundleID, url: item.url, runningNames: runningNames)
            let icon = cachedIcon(for: item.bundleID, url: item.url)
            return InstalledApp(bundleID: item.bundleID, url: item.url, displayName: name, icon: icon)
        }
        .sorted {
            $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
        }
    }

    static func candidates(
        excluding: [String],
        running: [RunningProcess]? = nil
    ) -> [Entry] {
        let me = workspace.currentBundleID()
        var seen = Set(excluding)
        var out: [Entry] = []
        for app in running ?? workspace.runningApplications() {
            guard let id = app.bundleID, !id.hasPrefix("com.apple."), id != me,
                app.activationPolicy != .prohibited,
                seen.insert(id).inserted
            else { continue }
            out.append(Entry(bundleID: id, name: app.localizedName ?? id))
        }
        return out.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Name of a running app for a bundle ID, or the last path component.
    static func displayName(for bundleID: String) -> String {
        let runningNames = runningNamesSnapshot()
        if let name = runningNames[bundleID] {
            return name
        }
        return displayName(
            for: bundleID,
            url: applicationURL(for: bundleID),
            runningNames: runningNames
        )
    }

    /// The app's own icon, or the generic app icon for one not installed.
    static func icon(for bundleID: String) -> NSImage {
        cachedIcon(for: bundleID, url: applicationURL(for: bundleID))
    }

    /// The bundle ID of the app Choose… picked, after registering the app
    /// with Launch Services. An app it hasn't seen yet, such as one just
    /// unzipped, has no URL for its bundle ID, so its row would be left out
    /// as not installed and could not be changed or removed.
    static func bundleID(ofAppAt url: URL) -> String? {
        LSRegisterURL(url as CFURL, false)
        let id = Bundle(url: url)?.bundleIdentifier
        if let id {
            invalidateCache(for: id)
        } else {
            invalidateCache()
        }
        return id
    }

    /// Whether this Mac has the app. Settings leaves out listed apps it
    /// doesn't have: they have no name to show, and nothing to freeze.
    static func isInstalled(_ bundleID: String) -> Bool {
        applicationURL(for: bundleID) != nil
    }

    /// Up to three installed apps by name, then how many more: "Slack,
    /// WhatsApp, Discord" or "Claude, Conductor, Cursor and 5 more".
    static func summary(
        of ids: [String],
        runningNames: [String: String]? = nil
    ) -> String {
        var firstThree: [(bundleID: String, url: URL)] = []
        firstThree.reserveCapacity(3)
        var installedCount = 0
        for id in ids {
            guard let url = applicationURL(for: id) else { continue }
            installedCount += 1
            if firstThree.count < 3 {
                firstThree.append((id, url))
            }
        }
        guard installedCount > 0 else { return "None on this Mac" }
        let names = runningNames ?? runningNamesSnapshot()
        let shown = firstThree
            .map { displayName(for: $0.bundleID, url: $0.url, runningNames: names) }
            .joined(separator: ", ")
        return installedCount > 3 ? "\(shown) and \(installedCount - 3) more" : shown
    }

    private static func displayName(
        for bundleID: String,
        url: URL?,
        runningNames: [String: String]
    ) -> String {
        if let name = runningNames[bundleID] {
            return name
        }
        if let url {
            return url.deletingPathExtension().lastPathComponent
        }
        return bundleID.split(separator: ".").last.map(String.init) ?? bundleID
    }

    private static func applicationURL(for bundleID: String) -> URL? {
        if let cached = urlCache[bundleID] {
            return cached.url
        }
        let url = workspace.urlForApplication(bundleID)
        urlCache[bundleID] = url.map(CachedURL.installed) ?? .missing
        return url
    }

    private static func cachedIcon(for bundleID: String, url: URL?) -> NSImage {
        guard let url else {
            if let cachedGenericIcon { return cachedGenericIcon }
            let icon = workspace.genericAppIcon()
            cachedGenericIcon = icon
            return icon
        }
        if let cached = iconCache[bundleID] {
            return cached
        }
        let icon = workspace.iconForFile(url.path)
        iconCache[bundleID] = icon
        return icon
    }
}
