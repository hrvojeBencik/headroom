import SwiftUI
import HeadroomKit

@main
struct HeadroomApp: App {
    var body: some Scene {
        MenuBarExtra("Headroom", systemImage: "internaldrive") {
            Text("Headroom")
            Button("Quit") { NSApplication.shared.terminate(nil) }
        }
    }
}
