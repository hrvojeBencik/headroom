import SwiftUI
import UserNotifications
import HeadroomKit

/// Receives notification clicks. Opening a SwiftUI `Window` needs `openWindow`, which only views have, so the
/// delegate posts `.headroomOpenMainWindow` and `MenuBarLabel` (always alive in the menu bar) opens the window.
/// That is reliable even when the main window was never opened or was closed; looking the window up in
/// `NSApp.windows` is not, because SwiftUI creates it lazily.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    /// Set in `HeadroomApp.init`; the delegate is created before the app's state.
    static weak var model: AppModel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if Bundle.main.bundleIdentifier != nil { UNUserNotificationCenter.current().delegate = self }
    }

    /// Banners also show while Headroom is frontmost.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let target = response.notification.request.content.userInfo["target"] as? String
        await MainActor.run {
            let item = target.flatMap(NotificationTarget.init(rawValue:))?.sidebarItem ?? .overview
            Self.model?.selection = item
            showApp()
            Self.model?.pendingOpenMainWindow = true
            NotificationCenter.default.post(name: .headroomOpenMainWindow, object: nil)
        }
    }
}

/// The menu bar icon, with a warning triangle while a relocation is missing or broken. It also opens the main
/// window when a notification asks for it. A click that launched the app arrives before the label exists, so the
/// request is kept in `model.pendingOpenMainWindow` and checked on appear as well.
private struct MenuBarLabel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        HStack(spacing: 2) {
            Image(systemName: "internaldrive")
            if model.hasRelocationWarning {
                Image(systemName: "exclamationmark.triangle.fill")
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(model.hasRelocationWarning ? "Headroom, warning" : "Headroom")
        .onAppear {
            openMainWindowIfPending()
            openOnboardingIfPending()
        }
        .onChange(of: model.pendingOpenOnboarding) { openOnboardingIfPending() }
        .onReceive(NotificationCenter.default.publisher(for: .headroomOpenMainWindow)) { _ in
            openMainWindowIfPending()
        }
    }

    private func openOnboardingIfPending() {
        guard model.pendingOpenOnboarding else { return }
        model.pendingOpenOnboarding = false
        showApp()
        openWindow(id: "onboarding")
    }

    private func openMainWindowIfPending() {
        guard model.pendingOpenMainWindow else { return }
        model.pendingOpenMainWindow = false
        openWindow(id: "main")
    }
}

@main
struct HeadroomApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model: AppModel

    init() {
        let model = AppModel(services: .live())
        _model = State(initialValue: model)
        AppDelegate.model = model
        model.start()
    }

    var body: some Scene {
        MenuBarExtra {
            MenuBarPanel().environment(model)
        } label: {
            MenuBarLabel().environment(model)
        }
        .menuBarExtraStyle(.window)

        Window("Headroom", id: "main") {
            MainWindowView().environment(model)
        }
        .commands {
            CommandMenu("Go") {
                ForEach(Array(SidebarItem.allCases.enumerated()), id: \.element) { index, item in
                    Button(String(localized: item.title)) { model.selection = item }
                        .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
                }
            }
        }

        Window("Welcome to Headroom", id: "onboarding") {
            OnboardingView().environment(model)
        }
        .windowResizability(.contentSize)

        Settings { SettingsView().environment(model) }
    }
}
