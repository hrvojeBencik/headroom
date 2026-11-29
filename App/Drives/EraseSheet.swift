import SwiftUI
import AppKit
import HeadroomKit

/// Confirms and runs "Erase as APFS". The Erase button enables only when the typed text equals the drive name
/// exactly. Return and Esc cancel; the destructive button has no shortcut.
struct EraseSheet: View {
    private enum Phase: Equatable {
        case confirm
        case erasing
        case done
        case failed(String, needsAdministrator: Bool)
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let drive: Drive

    @State private var newName: String
    @State private var typedName = ""
    @State private var volumes: [String]?
    @State private var volumesLoaded = false
    @State private var phase = Phase.confirm

    init(drive: Drive) {
        self.drive = drive
        _newName = State(initialValue: drive.name)
    }

    private var isErasing: Bool { phase == .erasing }
    private var nameIsValid: Bool { DriveEraser.isValidName(newName) }
    private var canErase: Bool { typedName == drive.name && nameIsValid && phase != .erasing }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Erase \(drive.name) as APFS").font(.headline)
            switch phase {
            case .done:
                doneContent
            default:
                confirmContent
            }
        }
        .padding(20)
        .frame(width: 440)
        .interactiveDismissDisabled(isErasing)
        .onExitCommand { if !isErasing { dismiss() } }
        .task {
            volumes = await model.volumeNames(on: drive)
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
        if case .failed(let message, let needsAdministrator) = phase {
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
        HStack {
            if isErasing { ProgressView().controlSize(.small) }
            Spacer()
            Button("Erase", role: .destructive, action: startErase)
                .tint(.red)
                .disabled(!canErase)
            Button("Cancel", role: .cancel) { dismiss() }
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
            Button("Done") { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
    }

    // MARK: Erase

    private func startErase() {
        guard canErase else { return }
        phase = .erasing
        let name = newName
        Task {
            do {
                try await model.erase(drive, newName: name)
                phase = .done
            } catch {
                phase = Self.failure(for: error)
            }
        }
    }

    private static func failure(for error: Error) -> Phase {
        if let refusal = error as? EraseRefusal {
            return .failed(message(for: refusal), needsAdministrator: false)
        }
        if let eraseError = error as? EraseError {
            switch eraseError {
            case .needsAdministrator:
                return .failed(
                    String(localized: "macOS needs administrator rights to erase this drive. Open Disk Utility, select the drive, and click Erase."),
                    needsAdministrator: true)
            case .failed(let text):
                return .failed(text, needsAdministrator: false)
            }
        }
        if let processError = error as? ProcessError {
            return .failed(message(for: processError), needsAdministrator: false)
        }
        if error is CancellationError {
            return .failed(String(localized: "Cancelled"), needsAdministrator: false)
        }
        return .failed(error.localizedDescription, needsAdministrator: false)
    }

    static func message(for refusal: EraseRefusal) -> String {
        switch refusal {
        case .driveChanged:
            String(localized: "The drive changed since you confirmed. Nothing was erased.")
        case .unresolvedDisk:
            Drive.unresolvedHelp
        case .holdsRelocations(let count):
            String(localized: "This drive holds \(count) relocated folders. Move them back first.")
        case .invalidName:
            String(localized: "Use a name of 1 to 255 bytes without / or : or control characters.")
        case .startupDisk, .internalDisk:
            String(localized: "Headroom does not erase internal or startup disks.")
        case .invalidDisk:
            String(localized: "This is not an external physical disk.")
        }
    }

    private static func message(for error: ProcessError) -> String {
        switch error {
        case .notFound(let executable): String(localized: "Not found: \(executable)")
        case .timedOut(let seconds): String(localized: "Timed out after \(seconds) seconds")
        case .launchFailed(let text): text
        }
    }
}
