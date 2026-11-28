import SwiftUI
import HeadroomKit

/// Shown when a clean run finishes: what was freed, what sits in the Trash, and what failed.
struct CleanSummarySheet: View {
    @Environment(AppModel.self) private var model
    let run: CleanRun
    @State private var confirmEmpty = false
    @State private var emptyError: String?

    private var failures: [(offset: Int, item: CleanRunItem)] {
        Array(run.items.enumerated()).filter { $0.element.result != .removed }.map { (offset: $0.offset, item: $0.element) }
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
                    Button("Empty Trash…") { confirmEmpty = true }
                }
            }
            if !failures.isEmpty {
                List(failures, id: \.offset) { entry in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.item.path).lineLimit(1).truncationMode(.middle)
                        Text(entry.item.error ?? String(localized: "Failed")).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(minHeight: 100, maxHeight: 200)
            }
            HStack {
                Button("View in History") {
                    model.selection = .history
                    model.dismissSummary()
                }
                Spacer()
                Button("Done") { model.dismissSummary() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 440)
        .confirmationDialog("Empty the Trash?", isPresented: $confirmEmpty, titleVisibility: .visible) {
            Button("Empty Trash", role: .destructive) {
                Task {
                    do { try await model.emptyTrash() } catch { emptyError = error.localizedDescription }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Everything in the Trash, not only Headroom's items, is permanently deleted.")
        }
        .alert("Could not empty the Trash", isPresented: Binding(
            get: { emptyError != nil }, set: { if !$0 { emptyError = nil } })) {
            Button("OK") { emptyError = nil }
        } message: {
            Text(emptyError ?? "")
        }
    }
}
