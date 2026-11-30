import SwiftUI
import HeadroomKit

struct DrivesView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if model.drives.isEmpty && model.relocations.isEmpty {
                ContentUnavailableView("Connect an external drive", systemImage: "externaldrive.badge.plus")
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(model.drives) { drive in
                            driveBox(drive)
                        }
                        ForEach(disconnectedDrives, id: \.volumeUUID) { entry in
                            disconnectedBox(name: entry.name, relocations: entry.relocations)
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
                            .disabled(!drive.physicalDiskResolved || model.erasingDriveID != nil || model.isRelocationBusy)
                            .helpIf(drive.physicalDiskResolved ? nil : Drive.unresolvedHelp)
                    }
                    if drive.format.rating != .notSuitable {
                        Button("Move folder…") { model.presentMoveSheet(drive) }
                            .disabled(model.relocationActionsDisabled || model.isErasing(drive))
                    }
                    EjectButton(drive: drive)
                }
                if let activity = model.relocationActivity, activity.relocationID == nil, !model.isMoving,
                   model.isRelocating(on: drive) {
                    ProgressRow(title: activity.step, state: .running)
                }
                relocationList(model.relocations(on: drive))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        }
    }

    /// Drives that hold relocations but are not connected, by volume UUID, named as saved with the relocations.
    private var disconnectedDrives: [(volumeUUID: String, name: String, relocations: [Relocation])] {
        let missing = model.relocations.filter { model.connectedDrive(for: $0) == nil }
        let byDrive = Dictionary(grouping: missing, by: \.driveVolumeUUID)
        return byDrive.map { (volumeUUID: $0.key, name: $0.value[0].driveName, relocations: $0.value) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func disconnectedBox(name: String, relocations: [Relocation]) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(name).font(.headline).lineLimit(1)
                    Spacer()
                    Text("Not connected").foregroundStyle(.secondary)
                }
                relocationList(relocations)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        }
    }

    @ViewBuilder private func relocationList(_ relocations: [Relocation]) -> some View {
        if !relocations.isEmpty {
            Divider()
            Text("Moved folders").font(.subheadline).foregroundStyle(.secondary)
            ForEach(relocations) { relocation in
                RelocationRow(relocation: relocation)
                if relocation.id != relocations.last?.id { Divider() }
            }
        }
    }
}
