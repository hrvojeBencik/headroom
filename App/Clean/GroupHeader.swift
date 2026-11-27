import SwiftUI
import HeadroomKit

/// A rule group's tri-state checkbox, name, checked total and the action for all its file findings.
struct GroupHeader: View {
    @Environment(AppModel.self) private var model
    let group: RuleGroup
    let findings: [Finding]

    private var checkable: [Finding] { findings.filter { $0.status == .ready } }
    private var fileFindings: [Finding] { checkable.filter { $0.action != .run } }
    private var checkedBytes: Int64 {
        checkable.filter(\.isChecked).reduce(0) { $0 + ($1.sizeBytes ?? 0) }
    }

    /// `Toggle(sources:)` sets every binding to the new value. Only the first one writes, and it writes the whole
    /// group in one batched call; the rest are no-ops. Reads stay per finding, so the mixed state still shows.
    private var sources: [Binding<Bool>] {
        let ids = Set(checkable.map(\.id))
        return checkable.enumerated().map { offset, finding in
            Binding(
                get: { finding.isChecked },
                set: { if offset == 0 { model.setChecked(ids, $0) } })
        }
    }

    private var commonAction: CleanAction? {
        let actions = Set(fileFindings.map(\.action))
        return actions.count == 1 ? actions.first : nil
    }

    var body: some View {
        HStack(spacing: 8) {
            Toggle(sources: sources, isOn: \.self) {
                Text(verbatim: group.displayName).font(.headline)
            }
            .toggleStyle(.checkbox)
            .disabled(checkable.isEmpty)
            Spacer()
            if !fileFindings.isEmpty {
                ActionPicker(selection: commonAction) { action in
                    model.setAction(action, for: Set(fileFindings.map(\.id)))
                }
            }
            SizeText(checkedBytes)
                .foregroundStyle(.secondary)
                .frame(minWidth: 72, alignment: .trailing)
        }
    }
}

extension RuleGroup {
    var displayName: String {
        switch self {
        case .xcode: String(localized: "Xcode")
        case .android: String(localized: "Android")
        case .packages: String(localized: "Packages")
        case .docker: String(localized: "Docker")
        case .projects: String(localized: "Projects (stale)")
        case .general: String(localized: "General")
        }
    }
}
