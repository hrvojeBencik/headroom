import SwiftUI
import HeadroomKit

/// Shown when a clean run finishes: what was freed, what sits in the Trash, and what failed.
struct CleanSummarySheet: View {
    @Environment(AppModel.self) private var model
    let run: CleanRun
    @State private var confirmEmpty = false
    @State private var emptyError: String?
    @State private var trashEmptied = false

    private var failures: [(offset: Int, item: CleanRunItem)] {
        Array(run.items.enumerated()).filter { $0.element.result != .removed }.map { (offset: $0.offset, item: $0.element) }
    }

    private func displayPath(_ path: String) -> String {
        guard path.hasPrefix("/") else { return path }
        return FindingRow.displayPath(URL(fileURLWithPath: path), home: model.homePath)
    }

    var body: some View {
        VStack(spacing: 16) {
            VStack(spacing: 4) {
                SizeText(max(run.measuredFreedBytes, 0)).font(.title.bold())
                Text("Freed on disk").foregroundStyle(.secondary)
            }
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                GridRow {
                    Text("Estimated removed")
                    SizeText(run.freedBytes)
                }
                GridRow {
                    Text("Moved to Trash")
                    SizeText(run.trashedBytes)
                }
            }
            if run.trashedBytes > 0 {
                VStack(spacing: 8) {
                    Text("Space in the Trash returns after you empty it.").foregroundStyle(.secondary)
                    if trashEmptied {
                        Text("Trash emptied").foregroundStyle(.secondary)
                    } else {
                        Button("Empty Trash…") { confirmEmpty = true }
                    }
                }
            }
            if !failures.isEmpty {
                List(failures, id: \.offset) { entry in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(displayPath(entry.item.path)).lineLimit(1).truncationMode(.middle)
                        Text(entry.item.error ?? String(localized: "Failed")).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(minHeight: 100, maxHeight: 200)
            }
            HStack {
                Button("View in History") {
                    model.selectedHistoryRunID = run.id
                    model.selection = .history
                    model.dismissSummary()
                }
                Spacer()
                Button("Done") { model.dismissSummary() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 440)
        .sheet(isPresented: $confirmEmpty) {
            DestructiveConfirmSheet(
                title: "Empty the Trash?",
                message: Text("Everything in the Trash, not only Headroom's items, is permanently deleted."),
                confirmTitle: "Empty Trash"
            ) {
                Task {
                    do {
                        try await model.emptyTrash()
                        trashEmptied = true
                    } catch { emptyError = error.localizedDescription }
                }
            }
        }
        .alert("Could not empty the Trash", isPresented: Binding(
            get: { emptyError != nil }, set: { if !$0 { emptyError = nil } })) {
            Button("OK") { emptyError = nil }
        } message: {
            Text(emptyError ?? "")
        }
    }
}
