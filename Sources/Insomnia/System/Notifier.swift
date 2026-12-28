import Foundation
import UserNotifications

protocol Notifying: Sendable {
    func post(title: String, body: String)
}

/// Records posts; for tests and for SessionManager's default.
final class RecordingNotifier: Notifying, @unchecked Sendable {
    private let lock = NSLock()
    private var _posts: [(title: String, body: String)] = []
    var posts: [(title: String, body: String)] { lock.withLock { _posts } }
    func post(title: String, body: String) { lock.withLock { _posts.append((title, body)) } }
}

/// UNUserNotificationCenter wrapper. `UNUserNotificationCenter.current()`
/// raises an Objective-C exception when the process is not an app bundle
/// (`swift run`, tests), which Swift cannot catch, so availability is checked
/// up front and everything degrades to a log line.
final class Notifier: Notifying, @unchecked Sendable {
    private let lock = NSLock()
    private var authorizationRequested = false
    private var authorized = false
    let available: Bool

    init() {
        available = Self.runningInsideAppBundle()
        if !available {
            Log.info("notifications unavailable outside an app bundle; will log instead")
        }
    }

    static func runningInsideAppBundle() -> Bool {
        let bundle = Bundle.main
        guard bundle.bundleIdentifier != nil else { return false }
        guard bundle.bundleURL.pathExtension == "app" else { return false }
        return bundle.infoDictionary?["CFBundlePackageType"] as? String == "APPL"
    }

    func requestAuthorizationIfNeeded() {
        guard available else { return }
        let first = lock.withLock { () -> Bool in
            if authorizationRequested { return false }
            authorizationRequested = true
            return true
        }
        guard first else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { [weak self] granted, error in
            if let error {
                Log.error("notification authorization failed: \(error.localizedDescription)")
            }
            self?.lock.withLock { self?.authorized = granted }
            Log.info("notification authorization \(granted ? "granted" : "denied")")
        }
    }

    func post(title: String, body: String) {
        Log.info("notify: \(title) - \(body)")
        guard available else { return }
        requestAuthorizationIfNeeded()
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if let error {
                Log.error("notification post failed: \(error.localizedDescription)")
            }
        }
    }
}

/// Presents Insomnia's notifications while Insomnia is the active app.
/// With no delegate asking for it, macOS does not show a notification from
/// the frontmost app. Insomnia is frontmost right after a relaunch
/// confirmation, which activates it to bring the alert forward, so a
/// relaunch that failed within seconds would be reported to nobody. The
/// notification center holds its delegate weakly; `shared` keeps it.
final class ForegroundNotifications: NSObject, UNUserNotificationCenterDelegate, Sendable {
    static let shared = ForegroundNotifications()
    /// While Insomnia is frontmost, a notification is shown as it would be
    /// otherwise.
    static let presentation: UNNotificationPresentationOptions = [.banner, .list, .sound]

    /// Becomes the notification center's delegate. Called before the app
    /// finishes launching, as the delegate has to be; does nothing outside
    /// an app bundle, where the notification center is not available.
    static func install() {
        guard Notifier.runningInsideAppBundle() else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = shared
        center.setNotificationCategories([
            UNNotificationCategory(
                identifier: endingCategory,
                actions: addTimeChoices.map { UNNotificationAction(identifier: $0.id, title: $0.title) },
                intentIdentifiers: []),
        ])
    }

    /// The "5 minutes left" reminder's category, with a button per length.
    static let endingCategory = "insomnia.ending"
    static let addTimeChoices: [(id: String, title: String, seconds: TimeInterval)] = [
        ("insomnia.add.1800", "Add 30 minutes", 1800),
        ("insomnia.add.3600", "Add 1 hour", 3600),
        ("insomnia.add.7200", "Add 2 hours", 7200),
    ]
    /// Adds the length whose button was clicked. Set once, at launch.
    @MainActor static var onAddTime: ((TimeInterval) -> Void)?

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let id = response.actionIdentifier
        guard let choice = Self.addTimeChoices.first(where: { $0.id == id }) else { return }
        await MainActor.run { Self.onAddTime?(choice.seconds) }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        Self.presentation
    }
}
