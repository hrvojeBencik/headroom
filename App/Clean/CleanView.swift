import SwiftUI
import HeadroomKit

struct CleanView: View {
    @Environment(AppModel.self) private var model
    @State private var selection = Set<Finding.ID>()
    @State private var collapsed = Set<RuleGroup>()
    @State private var confirmClean = false
    @State private var confirmPermanent = false
    /// What the user saw in the first dialog: the checked ready findings, and which of them delete permanently.
    @State private var snapshotIDs = Set<Finding.ID>()
    @State private var snapshotDeleteIDs = Set<Finding.ID>()

    private var isCleaning: Bool {
        if case .running = model.cleanState { return true }
        return false
    }

    private var summaryShown: Binding<Bool> {
        Binding(
            get: { if case .finished = model.cleanState { true } else { false } },
            set: { if !$0 { model.dismissSummary() } })
    }

    private func total(_ items: [Finding]) -> Text {
        let bytes = items.reduce(Int64(0)) { $0 + ($1.sizeBytes ?? 0) }
        let size = bytes.formatted(ByteCountFormatStyle(style: .file))
        return Text("^[\(items.count) item](inflect: true) (\(size))")
    }

    private var isScanning: Bool {
        if case .scanning = model.scanState { return true }
        return false
    }

    var body: some View {
        let checked = model.findings.filter { $0.isChecked && $0.status == .ready }
        let checkedBytes = checked.reduce(Int64(0)) { $0 + ($1.sizeBytes ?? 0) }
        let byGroup = Dictionary(grouping: model.findings, by: \.group)
        return content(byGroup)
            .navigationTitle("Clean")
            .confirmationDialog("Clean?", isPresented: $confirmClean, titleVisibility: .visible) {
                Button(snapshotDeleteIDs.isEmpty ? "Clean" : "Continue") {
                    if snapshotDeleteIDs.isEmpty {
                        model.clean(only: snapshotIDs, confirmedDeletes: snapshotDeleteIDs)
                    } else {
                        confirmPermanent = true
                    }
                }
                Button("Cancel", role: .cancel) {}
                    .keyboardShortcut(.defaultAction)
            } message: {
                confirmationSummary(snapshotFindings)
            }
            .sheet(isPresented: $confirmPermanent) {
                DestructiveConfirmSheet(
                    title: "Delete permanently?",
                    message: Text("\(total(snapshotFindings.filter { snapshotDeleteIDs.contains($0.id) })) will be deleted and cannot be recovered."),
                    confirmTitle: "Delete permanently"
                ) {
                    model.clean(only: snapshotIDs, confirmedDeletes: snapshotDeleteIDs)
                }
            }
            .sheet(isPresented: summaryShown) {
                if case .finished(let run) = model.cleanState { CleanSummarySheet(run: run) }
            }
            .toolbar {
                ToolbarItemGroup {
                    Button("Scan", systemImage: "arrow.clockwise") { model.startScan() }
                        .keyboardShortcut("r")
                        .disabled(isScanning || isCleaning)
                    if isCleaning {
                        Button("Stop") { model.stopClean() }
                            .keyboardShortcut(".", modifiers: .command)
                    } else {
                        Button {
                            snapshotIDs = Set(checked.map(\.id))
                            snapshotDeleteIDs = Set(checked.filter { $0.action == .delete }.map(\.id))
                            confirmClean = true
                        } label: {
                            Text("Clean \(checkedBytes.formatted(ByteCountFormatStyle(style: .file)))")
                        }
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(checked.isEmpty || isScanning || model.isRelocationBusy)
                    }
                }
            }
    }

    private var snapshotFindings: [Finding] { model.findings.filter { snapshotIDs.contains($0.id) } }

    private func confirmationSummary(_ items: [Finding]) -> Text {
        let groups: [(LocalizedStringKey, [Finding])] = [
            ("Move to Trash", items.filter { $0.action == .trash }),
            ("Delete permanently", items.filter { $0.action == .delete }),
            ("Run commands", items.filter { $0.action == .run }),
        ].filter { !$0.1.isEmpty }
        var result = Text("")
        for (index, group) in groups.enumerated() {
            if index > 0 { result = result + Text("\n") }
            result = result + Text(group.0) + Text(": ") + total(group.1)
        }
        return result
    }

    private func heldBanner() -> some View {
        let names = model.heldApps.map(\.name).joined(separator: ", ")
        return VStack(alignment: .leading, spacing: 4) {
            if !model.heldApps.isEmpty {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text("Quit \(names) to clean ^[\(model.heldCount) item](inflect: true)")
                    Spacer()
                    Button("Retry") { model.retryHeld() }.disabled(isCleaning || model.isRelocationBusy)
                }
            }
            if model.deleteNotice || model.heldNeedsConfirmation {
                Text("Items set to Delete permanently need confirmation — press Clean.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func content(_ byGroup: [RuleGroup: [Finding]]) -> some View {
        if model.findings.isEmpty && !isScanning {
            if model.scanState == .done {
                ContentUnavailableView("Nothing to clean", systemImage: "checkmark.circle")
            } else {
                ContentUnavailableView {
                    Label("Scan to find what you can clean", systemImage: "sparkles")
                } actions: {
                    Button("Scan") { model.startScan() }
                }
            }
        } else {
            list(byGroup)
        }
    }

    private func list(_ byGroup: [RuleGroup: [Finding]]) -> some View {
        List(selection: $selection) {
            if !model.heldApps.isEmpty || model.deleteNotice {
                Section { heldBanner() }
            }
            if case .scanning(let finished) = model.scanState {
                Section {
                    ForEach(RuleGroup.allCases, id: \.self) { group in
                        ProgressRow(
                            title: group.displayName,
                            state: finished.contains(group) ? .done : .running)
                    }
                    Button("Stop") { model.cancelScan() }
                }
            }
            ForEach(RuleGroup.allCases, id: \.self) { group in
                let groupFindings = byGroup[group] ?? []
                if !groupFindings.isEmpty {
                    DisclosureGroup(isExpanded: expansion(for: group)) {
                        ForEach(groupFindings) { finding in
                            FindingRow(finding: finding).tag(finding.id)
                        }
                    } label: {
                        GroupHeader(group: group, findings: groupFindings)
                    }
                }
            }
        }
        .onKeyPress(.space) {
            toggleSelection()
        }
    }

    private func expansion(for group: RuleGroup) -> Binding<Bool> {
        Binding(
            get: { !collapsed.contains(group) },
            set: { if $0 { collapsed.remove(group) } else { collapsed.insert(group) } })
    }

    /// Space: if every selected finding is checked, uncheck them all; otherwise check them all.
    private func toggleSelection() -> KeyPress.Result {
        let chosen = model.findings.filter { selection.contains($0.id) && $0.status == .ready }
        guard !chosen.isEmpty else { return .ignored }
        let allChecked = chosen.allSatisfy(\.isChecked)
        model.setChecked(Set(chosen.map(\.id)), !allChecked)
        return .handled
    }
}
