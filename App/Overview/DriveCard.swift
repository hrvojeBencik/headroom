import SwiftUI
import HeadroomKit

/// A connected drive: name, free space and an Eject button. The compact form is a single row for the menu bar panel.
struct DriveCard: View {
    let drive: Drive
    var compact = false

    var body: some View {
        if compact {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(drive.name).fontWeight(.medium).lineLimit(1)
                    Spacer()
                    freeSpace.foregroundStyle(.secondary)
                }
                HStack {
                    Spacer()
                    EjectButton(drive: drive, showsName: true)
                }
            }
        } else {
            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(drive.name).font(.headline).lineLimit(1)
                        RatingBadge(rating: drive.format.rating)
                        Spacer()
                        freeSpace.foregroundStyle(.secondary)
                    }
                    UsageBar(used: max(drive.capacityBytes - drive.freeBytes, 0), reclaimable: 0, total: drive.capacityBytes)
                    HStack {
                        Spacer()
                        EjectButton(drive: drive)
                    }
                }
                .padding(4)
            }
        }
    }

    private var freeSpace: some View {
        HStack(spacing: 4) {
            SizeText(drive.freeBytes)
            Text("free")
        }
    }
}

/// Ejects a drive and reports a failure in an alert. Disabled for a drive whose physical disk is unknown.
struct EjectButton: View {
    @Environment(AppModel.self) private var model
    let drive: Drive
    var showsName = false
    @State private var isEjecting = false
    @State private var errorMessage: String?

    var body: some View {
        Button(showsName ? "Eject \(drive.name)" : "Eject") {
            isEjecting = true
            Task {
                defer { isEjecting = false }
                do throws(EjectError) {
                    try await model.eject(drive)
                } catch {
                    errorMessage = Self.message(for: error, drive: drive.name)
                }
            }
        }
        .accessibilityLabel("Eject \(drive.name)")
        .disabled(isEjecting || !drive.physicalDiskResolved || model.isErasing(drive) || model.isRelocating(on: drive))
        .helpIf(drive.physicalDiskResolved ? nil : Drive.unresolvedHelp)
        .alert("Could not eject", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    static func message(for error: EjectError, drive: String) -> String {
        switch error {
        case .busy(let process?):
            String(localized: "\(drive) is in use by \(process). Quit it and try again.")
        case .busy(nil):
            String(localized: "\(drive) could not be ejected: Another app is using it.")
        case .failed(let text):
            String(localized: "\(drive) could not be ejected: \(text)")
        }
    }
}

extension View {
    /// Adds a tooltip only when there is text for it.
    @ViewBuilder func helpIf(_ text: String?) -> some View {
        if let text { help(text) } else { self }
    }
}
