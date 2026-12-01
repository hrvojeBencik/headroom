import SwiftUI
import HeadroomKit

struct OverviewView: View {
    @Environment(AppModel.self) private var model

    /// Checked, ready bytes per group, from the current findings. Groups with nothing are left out.
    private var groupTotals: [(group: RuleGroup, bytes: Int64)] {
        RuleGroup.allCases.compactMap { group in
            let bytes = model.findings
                .filter { $0.group == group && $0.isChecked && $0.status == .ready }
                .reduce(Int64(0)) { $0 + ($1.sizeBytes ?? 0) }
            return bytes > 0 ? (group, bytes) : nil
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                diskBox
                ForEach(model.drives) { drive in
                    DriveCard(drive: drive)
                }
                if RelocationWarnings.hasContent(model) {
                    GroupBox("Moved folders") {
                        RelocationWarnings()
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(4)
                    }
                }
                if model.settings.lastScanAt != nil {
                    lastScanBox
                } else {
                    quickScanBox
                }
            }
            .padding()
        }
        .navigationTitle("Overview")
    }

    private var diskBox: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                if let disk = model.internalDisk {
                    let usage = disk.usage(reclaimable: model.settings.lastScanReclaimableBytes)
                    HStack {
                        Text(model.internalDiskName).font(.headline)
                        Spacer()
                        HStack(spacing: 4) {
                            SizeText(disk.freeBytes)
                            Text("free of")
                            SizeText(disk.totalBytes)
                        }
                        .foregroundStyle(.secondary)
                    }
                    UsageBar(used: usage.used, reclaimable: usage.reclaimable, total: disk.totalBytes)
                } else {
                    Text(model.internalDiskName).font(.headline)
                }
            }
            .padding(4)
        }
    }

    private var lastScanBox: some View {
        GroupBox("Last scan") {
            VStack(alignment: .leading, spacing: 6) {
                if let date = model.settings.lastScanAt {
                    let size = (model.settings.lastScanReclaimableBytes ?? 0).formatted(ByteCountFormatStyle(style: .file))
                    Text("\(size) reclaimable, \(date, format: .relative(presentation: .named))")
                        .foregroundStyle(.secondary)
                }
                ForEach(groupTotals, id: \.group) { entry in
                    HStack {
                        Text(entry.group.displayName)
                        Spacer()
                        SizeText(entry.bytes).foregroundStyle(.secondary)
                    }
                }
                if groupTotals.isEmpty {
                    HStack {
                        Text("Reclaimable")
                        Spacer()
                        SizeText(model.settings.lastScanReclaimableBytes ?? 0).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        }
    }

    private var quickScanBox: some View {
        GroupBox("Quick Scan") {
            VStack(alignment: .leading, spacing: 8) {
                Text("Find developer caches you can clean.")
                    .foregroundStyle(.secondary)
                Button("Quick Scan") {
                    model.selection = .clean
                    model.startScan()
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.isCleaning)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        }
    }
}
