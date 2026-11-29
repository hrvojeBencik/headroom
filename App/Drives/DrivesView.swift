import SwiftUI
import HeadroomKit

struct DrivesView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if model.drives.isEmpty {
                ContentUnavailableView("Connect an external drive", systemImage: "externaldrive.badge.plus")
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(model.drives) { drive in
                            driveBox(drive)
                        }
                    }
                    .padding()
                }
            }
        }
        .navigationTitle("Drives")
    }

    private func driveBox(_ drive: Drive) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(drive.name).font(.headline).lineLimit(1)
                    RatingBadge(rating: drive.format.rating)
                    Spacer()
                    Text(drive.format.displayName).foregroundStyle(.secondary)
                }
                Text(drive.format.ratingMessage)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                HStack(spacing: 4) {
                    SizeText(drive.freeBytes)
                    Text("free of")
                    SizeText(drive.capacityBytes)
                }
                .foregroundStyle(.secondary)
                UsageBar(used: max(drive.capacityBytes - drive.freeBytes, 0), reclaimable: 0, total: drive.capacityBytes)
                HStack {
                    if !drive.physicalDiskResolved {
                        Text(Drive.unresolvedHelp).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if drive.format.rating != .ready {
                        Button("Erase as APFS…") { model.presentErase(drive) }
                            .disabled(!drive.physicalDiskResolved || model.erasingDriveID != nil)
                            .helpIf(drive.physicalDiskResolved ? nil : Drive.unresolvedHelp)
                    }
                    EjectButton(drive: drive)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        }
    }
}
