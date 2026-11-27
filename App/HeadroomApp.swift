import SwiftUI
import HeadroomKit

@main
struct HeadroomApp: App {
    @State private var model = AppModel(services: .live())
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        MenuBarExtra("Headroom", systemImage: "internaldrive") {
            Button("Open Headroom") { openWindow(id: "main") }
            Button("Quit") { NSApplication.shared.terminate(nil) }
                .keyboardShortcut("q")
                .task {
                    await model.bootstrap()
                    model.startTimers()
                }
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
