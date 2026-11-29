import SwiftUI
import AppKit
import HeadroomKit

/// Confirms and runs "Erase as APFS". The Erase button enables only when the typed text equals the drive name
/// exactly. Return and Esc cancel; the destructive button has no shortcut.
struct EraseSheet: View {
    @Environment(AppModel.self) private var model
    let drive: Drive

    @State private var newName: String
    @State private var typedName = ""
    @State private var volumes: [String]?
    @State private var volumesLoaded = false

    init(drive: Drive) {
        self.drive = drive
        _newName = State(initialValue: drive.name)
    }

    private var isErasing: Bool { model.isErasing(drive) }
    private var result: EraseResult? { model.lastEraseResult }
    private var nameIsValid: Bool { DriveEraser.isValidName(newName) }
    private var isConnected: Bool { model.drives.contains { $0.id == drive.id } }
    /// Erase enables only after the volume list loaded, with the exact name typed and the drive still connected.
    private var canErase: Bool {
        typedName == drive.name && nameIsValid && volumes != nil && isConnected && model.erasingDriveID == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Erase \(drive.name) as APFS").font(.headline)
            if result == .done {
                doneContent
            } else {
                confirmContent
            }
        }
        .padding(20)
        .frame(width: 440)
        .interactiveDismissDisabled(isErasing)
        .onExitCommand { model.dismissEraseSheet() }
        .task {
            do {
                volumes = try await model.volumeNames(on: drive)
            } catch {
                Log.app.error("Volume list failed: \(error.localizedDescription, privacy: .public)")
                volumes = nil
            }
            volumesLoaded = true
        }
    }

    // MARK: Confirm, erasing and failed

    @ViewBuilder private var confirmContent: some View {
        driveSummary
        volumeList
        Text("Erasing deletes everything on \(drive.name). This cannot be undone.")
            .foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
        Form {
            TextField("Name after erase", text: $newName)
                .disabled(isErasing)
            if !nameIsValid {
                Text("Use a name of 1 to 255 bytes without / or : or control characters.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            TextField("Type \(drive.name) to confirm", text: $typedName)
                .disabled(isErasing)
        }
        if case .failed(let message, let needsAdministrator) = result {
            VStack(alignment: .leading, spacing: 6) {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if needsAdministrator {
                    Button("Open Disk Utility") {
                        NSWorkspace.shared.open(URL(filePath: "/System/Applications/Utilities/Disk Utility.app"))
                    }
                }
            }
        }
        if !isConnected && !isErasing {
            Text("This drive is no longer connected.").font(.callout).foregroundStyle(.secondary)
        }
        HStack {
            if isErasing { ProgressView().controlSize(.small) }
            Spacer()
            Button("Erase", role: .destructive, action: startErase)
                .tint(.red)
                .disabled(!canErase)
            Button("Cancel", role: .cancel) { model.dismissEraseSheet() }
                .keyboardShortcut(.defaultAction)
                .disabled(isErasing)
        }
    }

    private var driveSummary: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Capacity").foregroundStyle(.secondary)
                Spacer()
                SizeText(drive.capacityBytes)
            }
            HStack {
                Text("Used").foregroundStyle(.secondary)
                Spacer()
                SizeText(max(drive.capacityBytes - drive.freeBytes, 0))
            }
        }
    }

    @ViewBuilder private var volumeList: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Volumes on this disk").font(.subheadline).foregroundStyle(.secondary)
            if let volumes, !volumes.isEmpty {
                ForEach(Array(volumes.enumerated()), id: \.offset) { _, name in
                    Label(name, systemImage: "externaldrive")
                }
            } else if volumesLoaded {
                Text(volumes == nil ? "Could not read the volumes on this disk." : "No volumes found.")
                    .foregroundStyle(.secondary)
            } else {
                ProgressView().controlSize(.small)
            }
        }
    }

    // MARK: Done

    @ViewBuilder private var doneContent: some View {
        Label("Erased", systemImage: "checkmark.circle.fill")
            .font(.title3)
            .foregroundStyle(.green)
        Text("To encrypt this drive, right-click it in Finder and choose Encrypt.")
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        HStack {
            Spacer()
            Button("Done") { model.dismissEraseSheet() }
                .keyboardShortcut(.defaultAction)
        }
    }

    // MARK: Erase

    private func startErase() {
        guard canErase else { return }
        model.startErase(drive, newName: newName)
    }
}
