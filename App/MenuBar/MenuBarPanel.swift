import SwiftUI
import HeadroomKit

/// The menu bar window: startup disk status, last scan and the basic commands.
struct MenuBarPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            diskSection
            lastScanLine
                .font(.callout)
                .foregroundStyle(.secondary)
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                Button("Quick Scan", action: quickScan)
                Button("Open Headroom") { openWindow(id: "main") }
            }
            .buttonStyle(.plain)
            Divider()
            HStack {
                SettingsLink { Text("Settings…") }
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
            let used = max(disk.totalBytes - disk.freeBytes, 0)
            let reclaimable = min(model.settings.lastScanReclaimableBytes ?? 0, used)
            HStack {
                Text(model.internalDiskName).fontWeight(.medium)
                Spacer()
                HStack(spacing: 4) {
                    SizeText(disk.freeBytes)
                    Text("free")
                }
                .foregroundStyle(.secondary)
            }
            UsageBar(used: used, reclaimable: reclaimable, total: disk.totalBytes)
        } else {
            Text(model.internalDiskName).fontWeight(.medium)
        }
    }

    @ViewBuilder private var lastScanLine: some View {
        if let date = model.settings.lastScanAt {
            HStack(spacing: 4) {
                Text("Last scan:")
                SizeText(model.settings.lastScanReclaimableBytes ?? 0)
                Text("reclaimable,")
                Text(date, format: .relative(presentation: .named))
            }
        } else {
            Text("Not scanned yet")
        }
    }

    private func quickScan() {
        openWindow(id: "main")
        model.selection = .clean
        model.startScan()
        dismiss()
    }
}
