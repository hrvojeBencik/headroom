import SwiftUI
import HeadroomKit

struct CleanView: View {
    @Environment(AppModel.self) private var model
    @State private var selection = Set<Finding.ID>()
    @State private var collapsed = Set<RuleGroup>()
    @State private var confirmClean = false
    @State private var confirmPermanent = false

    private var isCleaning: Bool {
        if case .running = model.cleanState { return true }
        return false
    }

    private var summaryShown: Binding<Bool> {
        Binding(
            get: { if case .finished = model.cleanState { true } else { false } },
            set: { if !$0 { model.dismissSummary() } })
    }

    private func total(_ items: [Finding]) -> String {
        let bytes = items.reduce(Int64(0)) { $0 + ($1.sizeBytes ?? 0) }
        return "\(items.count) items (\(bytes.formatted(ByteCountFormatStyle(style: .file))))"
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
                let hasPermanent = checked.contains { $0.action == .delete }
                Button(hasPermanent ? "Continue" : "Clean") {
                    if hasPermanent { confirmPermanent = true } else { model.clean() }
                }
                Button("Cancel", role: .cancel) {}
                    .keyboardShortcut(.defaultAction)
            } message: {
                Text(confirmationSummary(checked))
            }
            .confirmationDialog("Delete permanently?", isPresented: $confirmPermanent, titleVisibility: .visible) {
                Button("Delete permanently", role: .destructive) { model.clean() }
                Button("Cancel", role: .cancel) {}
                    .keyboardShortcut(.defaultAction)
            } message: {
                Text("\(total(checked.filter { $0.action == .delete })) will be deleted and cannot be recovered.")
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
                            confirmClean = true
                        } label: {
                            Text("Clean \(checkedBytes.formatted(ByteCountFormatStyle(style: .file)))")
                        }
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(checked.isEmpty || isScanning)
                    }
                }
            }
    }

    private func confirmationSummary(_ checked: [Finding]) -> String {
        var lines: [String] = []
        let trash = checked.filter { $0.action == .trash }
        let delete = checked.filter { $0.action == .delete }
        let run = checked.filter { $0.action == .run }
        if !trash.isEmpty { lines.append(String(localized: "Move to Trash: \(total(trash))")) }
        if !delete.isEmpty { lines.append(String(localized: "Delete permanently: \(total(delete))")) }
        if !run.isEmpty { lines.append(String(localized: "Run commands: \(total(run))")) }
        return lines.joined(separator: "\n")
    }

    private func heldBanner() -> some View {
        let names = model.heldApps.map(\.name).joined(separator: ", ")
        return HStack {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text("Quit \(names) to clean \(model.heldCount) items")
            Spacer()
            Button("Retry") { model.retryHeld() }.disabled(isCleaning)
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
            if !model.heldApps.isEmpty {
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
                            FindingRow(finding: finding, runState: model.itemStates[finding.id]).tag(finding.id)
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
