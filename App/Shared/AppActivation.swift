import SwiftUI
import AppKit

/// Makes the app a regular, frontmost app. The app is an accessory app while no window is open.
@MainActor func showApp() {
    NSApp.setActivationPolicy(.regular)
    NSApp.activate()
}

/// Counts visible windows. The first appearing window makes the app regular; the activation policy goes back
/// to accessory only when the last one disappears.
@MainActor enum WindowPresence {
    private static var count = 0

    static func appeared() {
        count += 1
        showApp()
    }

    static func disappeared() {
        count = max(count - 1, 0)
        if count == 0 { NSApp.setActivationPolicy(.accessory) }
    }
}

private struct WindowPresenceModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .onAppear { WindowPresence.appeared() }
            .onDisappear { WindowPresence.disappeared() }
    }
}

extension View {
    /// Keeps the Dock icon while this view's window is visible.
    func tracksWindowPresence() -> some View { modifier(WindowPresenceModifier()) }
}
