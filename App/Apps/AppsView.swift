import SwiftUI
import AppKit
import HeadroomKit

/// Every app in the Applications folders with the space it and its data take, largest first. An app can be moved to
/// the Trash together with the data the user keeps checked.
struct AppsView: View {
    @Environment(AppModel.self) private var model
    @State private var search = ""
    @State private var selection: InstalledApp.ID?
    @State private var sortOrder = [KeyPathComparator(\InstalledApp.totalBytes, order: .reverse)]
    @State private var pending: InstalledApp?

    private var shownApps: [InstalledApp] {
        let query = search.trimmingCharacters(in: .whitespaces)
        let filtered = query.isEmpty ? model.installedApps : model.installedApps.filter {
            $0.name.localizedCaseInsensitiveContains(query) || ($0.bundleID?.localizedCaseInsensitiveContains(query) ?? false)
        }
        return filtered.sorted(using: sortOrder)
    }

    private var selectedApp: InstalledApp? { model.installedApps.first { $0.id == selection } }

    var body: some View {
        content
            .navigationTitle("Apps")
            .searchable(text: $search, placement: .toolbar, prompt: "Search apps")
            .toolbar {
                ToolbarItemGroup {
                    Button("Scan", systemImage: "arrow.clockwise") { model.scanApps() }
                        .keyboardShortcut("r")
                        .disabled(model.isScanningApps || model.uninstallingAppID != nil)
                    Button("Move to Trash…", systemImage: "trash") { pending = selectedApp }
                        .disabled(!canUninstall(selectedApp))
                }
            }
            .sheet(item: $pending) { app in AppUninstallSheet(app: app) }
            .task { if model.appsScanState == .idle { model.scanApps() } }
    }

    @ViewBuilder private var content: some View {
        switch model.appsScanState {
        case .idle where model.installedApps.isEmpty:
            ContentUnavailableView {
                Label("Scan to see your apps", systemImage: "square.grid.2x2")
            } actions: {
                Button("Scan") { model.scanApps() }
            }
        case .scanning(let done, let total) where model.installedApps.isEmpty:
            VStack(spacing: 12) {
                if total > 0 {
                    ProgressView(value: Double(done), total: Double(total)).frame(width: 240)
                    Text("Measuring \(done.formatted()) of \(total.formatted()) apps").foregroundStyle(.secondary)
                } else {
                    ProgressView()
                }
                Button("Stop") { model.cancelAppsScan() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        default:
            VStack(spacing: 0) {
                if let result = model.lastUninstall { UninstallBanner(result: result) }
                if case .scanning(let done, let total) = model.appsScanState {
                    HStack {
                        ProgressView(value: Double(done), total: Double(max(total, 1))).frame(width: 160)
                        Text("Measuring \(done.formatted()) of \(total.formatted()) apps").foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(8)
                }
                table
                Divider()
                footer
            }
        }
    }

    private var table: some View {
        Table(shownApps, selection: $selection, sortOrder: $sortOrder) {
            TableColumn("Name", value: \.name) { app in
                HStack(spacing: 8) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: app.bundleURL.path(percentEncoded: false)))
                        .resizable()
                        .frame(width: 20, height: 20)
                    Text(app.name).lineLimit(1)
                    if app.protection != nil {
                        Image(systemName: "lock.fill").foregroundStyle(.secondary).help(protectionText(app))
                    }
                    if model.uninstallingAppID == app.id { ProgressView().controlSize(.small) }
                }
            }
            .width(min: 180, ideal: 240)
            TableColumn("App", value: \.appBytes) { app in SizeText(app.appBytes).foregroundStyle(.secondary) }
                .width(min: 70, ideal: 80)
            TableColumn("Data", value: \.dataBytes) { app in SizeText(app.dataBytes).foregroundStyle(.secondary) }
                .width(min: 70, ideal: 80)
            TableColumn("Total", value: \.totalBytes) { app in SizeText(app.totalBytes) }
                .width(min: 70, ideal: 80)
            TableColumn("Last opened") { app in
                if let date = app.lastUsed {
                    Text(date, format: .relative(presentation: .named)).foregroundStyle(.secondary)
                } else {
                    Text("—").foregroundStyle(.secondary)
                }
            }
            .width(min: 90, ideal: 110)
        }
        .contextMenu(forSelectionType: InstalledApp.ID.self) { ids in
            if let id = ids.first, let app = model.installedApps.first(where: { $0.id == id }) {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([app.bundleURL]) }
                Divider()
                Button("Move to Trash…") { pending = app }.disabled(!canUninstall(app))
            }
        } primaryAction: { ids in
            if let id = ids.first { NSWorkspace.shared.activateFileViewerSelecting([id]) }
        }
    }

    private var footer: some View {
        let apps = shownApps
        let bytes = apps.reduce(Int64(0)) { $0 + $1.totalBytes }
        return HStack {
            Text("^[\(apps.count) app](inflect: true), \(bytes.formatted(ByteCountFormatStyle(style: .file)))")
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private func canUninstall(_ app: InstalledApp?) -> Bool {
        guard let app else { return false }
        return app.canUninstall && model.uninstallingAppID == nil
    }

    private func protectionText(_ app: InstalledApp) -> String {
        switch app.protection {
        case .system: String(localized: "Part of macOS")
        case .headroom: String(localized: "Headroom cannot remove itself")
        case nil: ""
        }
    }
}

/// What the last "Move to Trash" did, with any item that stayed and why.
private struct UninstallBanner: View {
    @Environment(AppModel.self) private var model
    let result: AppUninstallResult

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                if result.appRemoved {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    let size = result.run.trashedBytes.formatted(ByteCountFormatStyle(style: .file))
                    Text("Moved \(result.appName) to the Trash (\(size)). Empty the Trash to free the space.")
                } else {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text("\(result.appName) was not moved to the Trash.")
                }
                Spacer()
                Button("View in History") {
                    model.selectedHistoryRunID = result.run.id
                    model.selection = .history
                }
                Button("Dismiss") { model.lastUninstall = nil }
            }
            ForEach(Array(result.problems.enumerated()), id: \.offset) { _, item in
                Text("\(FindingRow.displayPath(URL(filePath: item.path), home: model.homePath)): \(item.error ?? "")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.5))
    }
}
