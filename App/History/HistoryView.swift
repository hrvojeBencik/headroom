import SwiftUI
import HeadroomKit

/// Past clean runs, newest first, with the items of the selected run below.
struct HistoryView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Group {
            if model.history.isEmpty {
                ContentUnavailableView("No clean runs yet", systemImage: "clock")
            } else {
                VStack(spacing: 0) {
                    Table(model.history, selection: $model.selectedHistoryRunID) {
                        TableColumn("Date") { run in
                            Text(run.startedAt.formatted(date: .abbreviated, time: .shortened))
                        }
                        TableColumn("Freed on disk") { run in SizeText(max(run.measuredFreedBytes, 0)) }
                        TableColumn("Moved to Trash") { run in SizeText(run.trashedBytes) }
                        TableColumn("Items") { run in Text(run.items.count.formatted()).monospacedDigit() }
                    }
                    if let run = model.history.first(where: { $0.id == model.selectedHistoryRunID }) {
                        Divider()
                        RunItemsList(run: run, home: model.homePath)
                    }
                }
            }
        }
        .task { await model.reloadHistory() }
    }
}

private struct RunItemsList: View {
    let run: CleanRun
    let home: String

    var body: some View {
        List(Array(run.items.enumerated()), id: \.offset) { _, item in
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(displayPath(item.path)).lineLimit(1).truncationMode(.middle)
                    if let error = item.error {
                        Text(error).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                SizeText(item.sizeBytes).foregroundStyle(.secondary)
                Text(actionName(item.action)).foregroundStyle(.secondary).frame(width: 60, alignment: .leading)
                Text(resultName(item.result)).frame(width: 70, alignment: .leading)
            }
        }
        .frame(minHeight: 120, idealHeight: 200)
    }

    private func displayPath(_ path: String) -> String {
        guard path.hasPrefix("/") else { return path }
        return FindingRow.displayPath(URL(fileURLWithPath: path), home: home)
    }

    private func actionName(_ action: CleanAction) -> String {
        switch action {
        case .trash: String(localized: "Trash")
        case .delete: String(localized: "Delete")
        case .run: String(localized: "Run")
        }
    }

    private func resultName(_ result: CleanItemResult) -> String {
        switch result {
        case .removed: String(localized: "Removed")
        case .failed: String(localized: "Failed")
        case .skipped: String(localized: "Skipped")
        }
    }
}
