import SwiftUI
import HeadroomKit

final class AppDelegate: NSObject, NSApplicationDelegate {}

@main
struct HeadroomApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model: AppModel

    init() {
        let model = AppModel(services: .live())
        _model = State(initialValue: model)
        model.start()
    }

    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        MenuBarExtra("Headroom", systemImage: "internaldrive") {
            Button("Open Headroom") { openWindow(id: "main") }
            Button("Quit") { NSApplication.shared.terminate(nil) }
                .keyboardShortcut("q")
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

        Settings { Text("Settings") }
    }
}
