import SwiftUI
import HeadroomKit

/// The menu bar window: startup disk status, last scan and the basic commands.
struct MenuBarPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            diskSection
            ForEach(model.drives) { drive in
                DriveCard(drive: drive, compact: true)
            }
            if let message = model.recoveryMessage {
                VStack(alignment: .leading, spacing: 4) {
                    Text(message).font(.callout).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Spacer()
                        Button("OK") { model.recoveryMessage = nil }
                    }
                }
            }
            if RelocationWarnings.hasContent(model) {
                RelocationWarnings(compact: true)
            }
            lastScanLine
                .font(.callout)
                .foregroundStyle(.secondary)
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                Button("Quick Scan", action: quickScan)
                    .disabled(model.isCleaning)
                Button("Open Headroom") {
                    showApp()
                    openWindow(id: "main")
                }
            }
            .buttonStyle(.plain)
            Divider()
            HStack {
                Button("Settings…") {
                    showApp()
                    openSettings()
                }
                .buttonStyle(.plain)
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
                    .buttonStyle(.plain)
            }
        }
        .padding(12)
        .frame(width: 320)
    }

    @ViewBuilder private var diskSection: some View {
        if let disk = model.internalDisk {
            let usage = disk.usage(reclaimable: model.settings.lastScanReclaimableBytes)
            HStack {
                Text(model.internalDiskName).fontWeight(.medium)
                Spacer()
                HStack(spacing: 4) {
                    SizeText(disk.freeBytes)
                    Text("free")
                }
                .foregroundStyle(.secondary)
            }
            UsageBar(used: usage.used, reclaimable: usage.reclaimable, total: disk.totalBytes)
        } else {
            Text(model.internalDiskName).fontWeight(.medium)
        }
    }

    @ViewBuilder private var lastScanLine: some View {
        if let date = model.settings.lastScanAt {
            let size = (model.settings.lastScanReclaimableBytes ?? 0).formatted(ByteCountFormatStyle(style: .file))
            Text("Last scan: \(size) reclaimable, \(date, format: .relative(presentation: .named))")
        } else {
            Text("Not scanned yet")
        }
    }

    private func quickScan() {
        showApp()
        openWindow(id: "main")
        model.selection = .clean
        model.startScan()
        dismiss()
    }
}
