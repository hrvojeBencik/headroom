import SwiftUI
import HeadroomKit

struct CleanView: View {
    @Environment(AppModel.self) private var model
    @State private var selection = Set<Finding.ID>()
    @State private var collapsed = Set<RuleGroup>()
    /// Task 14 turns this into the confirmation sheet and the clean run.
    @State private var cleanRequested = false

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
            .toolbar {
                ToolbarItemGroup {
                    Button("Scan", systemImage: "arrow.clockwise") { model.startScan() }
                        .keyboardShortcut("r")
                        .disabled(isScanning)
                    Button {
                        cleanRequested = true
                    } label: {
                        Text("Clean \(checkedBytes.formatted(ByteCountFormatStyle(style: .file)))")
                    }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(checked.isEmpty || isScanning)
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
