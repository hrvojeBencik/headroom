import Foundation
import UserNotifications

/// Where a clicked notification takes the user.
enum NotificationTarget: String {
    case overview, drives

    var sidebarItem: SidebarItem { self == .drives ? .drives : .overview }
}

extension Notification.Name {
    /// Posted by the notification delegate; the menu bar label (always alive) opens the main window.
    static let headroomOpenMainWindow = Notification.Name("io.github.hrvojebencik.headroom.openMainWindow")
}

/// A small wrapper around `UNUserNotificationCenter`. Authorization (alert and sound) is requested lazily on the
/// first post, so a user who never hits a low space or unplug event is never asked.
@MainActor
final class Notifications {
    static let shared = Notifications()

    private var authorization: Task<Bool, Never>?

    private init() {}

    /// The center, or nil when the process has no app bundle (never in the shipped app).
    private var center: UNUserNotificationCenter? {
        Bundle.main.bundleIdentifier == nil ? nil : UNUserNotificationCenter.current()
    }

    func post(title: String, body: String, target: NotificationTarget) {
        guard let center else { return }
        let granted = requestAuthorizationOnce(center)
        Task {
            guard await granted.value else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            content.userInfo = ["target": target.rawValue]
            let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
            do {
                try await center.add(request)
            } catch {
                Log.app.error("Notification failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func requestAuthorizationOnce(_ center: UNUserNotificationCenter) -> Task<Bool, Never> {
        if let authorization { return authorization }
        let task = Task { (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false }
        authorization = task
        return task
    }
}
