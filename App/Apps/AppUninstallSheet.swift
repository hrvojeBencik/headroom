import SwiftUI
import AppKit
import HeadroomKit

/// Confirms moving an app to the Trash and lets the user choose which of its data goes with it. Return and Esc
/// cancel; the Move to Trash button has no shortcut, so a stray keypress never confirms it.
struct AppUninstallSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let app: InstalledApp
    @State private var chosen: Set<AppDataItem.ID>
    /// Bumped by "Check again" so the running check is read again.
    @State private var recheck = 0

    init(app: InstalledApp) {
        self.app = app
        _chosen = State(initialValue: Set(app.dataItems.map(\.id)))
    }

    private var chosenItems: [AppDataItem] { app.dataItems.filter { chosen.contains($0.id) } }

    var body: some View {
        let running = recheck >= 0 ? model.runningApp(for: app) : nil
        let bytes = app.appBytes + chosenItems.reduce(Int64(0)) { $0 + $1.sizeBytes }
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: app.bundleURL.path(percentEncoded: false)))
                    .resizable()
                    .frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Move \(app.name) to the Trash?").font(.headline)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
            }
            Text("The app and the data you keep checked go to the Trash. You can put them back from the Trash until you empty it.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let running {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text("Quit \(running.name) first.")
                    Spacer()
                    Button("Check again") { recheck += 1 }
                }
            }

            List {
                HStack {
                    Toggle("App", isOn: .constant(true)).toggleStyle(.checkbox).labelsHidden().disabled(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Application")
                        Text(displayPath(app.bundleURL)).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                    SizeText(app.appBytes).foregroundStyle(.secondary)
                }
                if app.dataItems.isEmpty {
                    Text("No data found in your Library folder.").foregroundStyle(.secondary)
                }
                ForEach(app.dataItems) { item in
                    HStack {
                        Toggle("Include", isOn: Binding(
                            get: { chosen.contains(item.id) },
                            set: { if $0 { chosen.insert(item.id) } else { chosen.remove(item.id) } }))
                            .toggleStyle(.checkbox)
                            .labelsHidden()
                        VStack(alignment: .leading, spacing: 2) {
                            Text(kindName(item.kind))
                            Text(displayPath(item.url)).font(.caption).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        SizeText(item.sizeBytes).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(minHeight: 160, idealHeight: 240)

            HStack {
                Text("Total: \(bytes.formatted(ByteCountFormatStyle(style: .file)))").monospacedDigit()
                Spacer()
                Button("Move to Trash", role: .destructive) {
                    dismiss()
                    model.uninstallApp(app, data: chosenItems)
                }
                .tint(.red)
                .disabled(running != nil || !app.canUninstall || model.uninstallingAppID != nil)
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520)
        .onExitCommand { dismiss() }
    }

    private var subtitle: String {
        [app.version.map { String(localized: "Version \($0)") }, app.bundleID].compactMap { $0 }.joined(separator: " · ")
    }

    private func displayPath(_ url: URL) -> String {
        FindingRow.displayPath(url, home: model.homePath)
    }

    private func kindName(_ kind: AppDataItem.Kind) -> String {
        switch kind {
        case .applicationSupport: String(localized: "Application Support")
        case .caches: String(localized: "Caches")
        case .preferences: String(localized: "Preferences")
        case .containers: String(localized: "Container")
        case .savedState: String(localized: "Saved window state")
        case .httpStorage: String(localized: "Web storage")
        case .webKit: String(localized: "WebKit data")
        case .logs: String(localized: "Logs")
        case .scripts: String(localized: "Scripts")
        }
    }
}
