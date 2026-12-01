import SwiftUI
import AppKit
import HeadroomKit

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
            ProjectsSettings().tabItem { Label("Projects", systemImage: "folder") }
            HistorySettings().tabItem { Label("History", systemImage: "clock") }
        }
        .formStyle(.grouped)
        .frame(width: 480, height: 360)
        .tracksWindowPresence()
    }
}

private struct GeneralSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                Toggle("Launch at login", isOn: Binding(
                    get: { model.settings.launchAtLogin },
                    set: { model.setLaunchAtLogin($0) }))
                if let error = model.loginItemError {
                    Text(error).font(.callout).foregroundStyle(.red)
                }
            }
            Section {
                Stepper(value: $model.settings.lowSpaceThresholdGB, in: AppSettings.lowSpaceRange) {
                    LabeledContent("Warn when free space drops below") {
                        Text("\(model.settings.lowSpaceThresholdGB) GB").monospacedDigit()
                    }
                }
            }
        }
    }
}

private struct ProjectsSettings: View {
    @Environment(AppModel.self) private var model
    @State private var selection: String?
    @State private var rejection: String?

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                List(model.settings.projectRoots, id: \.self, selection: $selection) { root in
                    Text(root).lineLimit(1).truncationMode(.middle)
                }
                .frame(height: 110)
                .accessibilityLabel("Project folders")
                HStack(spacing: 4) {
                    Button { chooseFolder() } label: { Image(systemName: "plus") }
                        .accessibilityLabel("Add folder")
                    Button {
                        if let selection { model.removeProjectRoot(selection) }
                        selection = nil
                    } label: { Image(systemName: "minus") }
                        .accessibilityLabel("Remove folder")
                        .disabled(selection == nil)
                    Spacer()
                }
                .buttonStyle(.borderless)
            } header: {
                Text("Project folders")
            } footer: {
                Text("Headroom looks for build folders and dependencies in these folders.")
            }
            Section {
                Stepper(value: $model.settings.staleDays, in: AppSettings.staleDaysRange) {
                    LabeledContent("Project is stale after") {
                        Text("\(model.settings.staleDays) days").monospacedDigit()
                    }
                }
            }
        }
        .alert("Choose another folder", isPresented: Binding(
            get: { rejection != nil }, set: { if !$0 { rejection = nil } })
        ) {
            Button("OK") {}
        } message: {
            Text(rejection ?? "")
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = model.homeURL
        panel.prompt = String(localized: "Add")
        panel.message = String(localized: "Choose a folder that holds your projects.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        rejection = model.addProjectRoot(url)
    }
}

private struct HistorySettings: View {
    @Environment(AppModel.self) private var model
    @State private var confirming = false
    @State private var failed = false

    var body: some View {
        Form {
            Section {
                Button("Delete history…", role: .destructive) { confirming = true }
                    .confirmationDialog("Delete all clean history?", isPresented: $confirming) {
                        Button("Delete History", role: .destructive) {
                            Task { failed = !(await model.deleteHistory()) }
                        }
                    } message: {
                        Text("This removes Headroom's record of past clean runs. Your files are not affected.")
                    }
                if failed {
                    Text("Headroom could not delete the history.").font(.callout).foregroundStyle(.red)
                }
            } footer: {
                Text("Headroom keeps a record of the last 500 clean runs on this Mac.")
            }
        }
    }
}
