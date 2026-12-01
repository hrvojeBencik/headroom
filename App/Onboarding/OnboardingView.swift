import SwiftUI
import AppKit
import HeadroomKit

/// First launch: what Headroom does, Full Disk Access, launch at login.
struct OnboardingView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var step = 1

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Group {
                switch step {
                case 1: welcome
                case 2: FullDiskAccessStep(advance: { step = 3 })
                default: loginItem
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            if step == 1 || step == 3 { buttons }
        }
        .padding(24)
        .frame(width: 560, height: 460)
        .tracksWindowPresence()
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: "internaldrive").font(.system(size: 44)).foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text("Welcome to Headroom").font(.largeTitle.bold())
            Text("Headroom finds developer data that rebuilds itself and moves big folders to an external drive. Nothing is removed until you review it.")
                .font(.title3).foregroundStyle(.secondary)
        }
    }

    private var loginItem: some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 12) {
            Text("Launch at login").font(.largeTitle.bold())
            Text("Headroom lives in the menu bar and warns you when disk space runs low or a drive with moved folders goes missing.")
                .font(.title3).foregroundStyle(.secondary)
            Toggle("Launch at login", isOn: Binding(
                get: { model.settings.launchAtLogin },
                set: { model.setLaunchAtLogin($0) }))
            if let error = model.loginItemError {
                Text(error).font(.callout).foregroundStyle(.red)
            }
        }
    }

    private var buttons: some View {
        HStack {
            Spacer()
            if step == 1 {
                Button("Continue") { step = 2 }.keyboardShortcut(.defaultAction)
            } else {
                Button("Done") {
                    model.completeOnboarding()
                    dismissWindow(id: "onboarding")
                    openWindow(id: "main")
                    showApp()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
    }
}

/// Step 2. Polls Full Disk Access once a second while it is visible: the loop ends with the view.
private struct FullDiskAccessStep: View {
    @Environment(AppModel.self) private var model
    let advance: () -> Void
    @State private var granted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Full Disk Access").font(.largeTitle.bold())
            Text("Full Disk Access lets Headroom measure and clean folders that macOS protects, such as Mail and Safari data.")
                .font(.title3).foregroundStyle(.secondary)
            Text("Without it, macOS asks only for Desktop, Documents, Downloads and external drives. Other locations show \"Needs access\".")
                .foregroundStyle(.secondary)
            if granted {
                Label("Access granted", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                HStack(alignment: .center, spacing: 16) {
                    AppDragTile()
                    VStack(alignment: .leading, spacing: 6) {
                        Text("1. Open System Settings.")
                        Text("2. If Headroom is not in the list, drag this icon into it.")
                        Text("3. Turn Headroom on. If macOS asks, choose Quit & Reopen.")
                    }
                    .font(.callout)
                }
                Button("Open System Settings") { NSWorkspace.shared.open(FullDiskAccess.settingsURL) }
            }
            Spacer()
            HStack {
                Spacer()
                Button("Skip", action: advance)
                Button("Continue", action: advance).keyboardShortcut(.defaultAction).disabled(!granted)
            }
        }
        .task {
            let home = model.services.home
            while !Task.isCancelled {
                granted = await Task.detached { FullDiskAccess.isGranted(home: home) }.value
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}

/// Headroom's icon as a drag source. System Settings adds an app dropped on its Full Disk Access list.
private struct AppDragTile: View {
    var body: some View {
        VStack(spacing: 4) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath))
                .resizable()
                .frame(width: 64, height: 64)
            Text("Headroom").font(.caption)
        }
        .padding(8)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
        .onDrag { NSItemProvider(object: Bundle.main.bundleURL as NSURL) }
        .help("Drag into the Full Disk Access list in System Settings")
        .accessibilityLabel("Headroom app icon. Drag it into the Full Disk Access list.")
    }
}
