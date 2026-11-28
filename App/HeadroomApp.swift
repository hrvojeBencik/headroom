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

    var body: some Scene {
        MenuBarExtra("Headroom", systemImage: "internaldrive") {
            MenuBarPanel().environment(model)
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

        Settings { Text("Settings").frame(width: 300, height: 120).tracksWindowPresence() }
    }
}
