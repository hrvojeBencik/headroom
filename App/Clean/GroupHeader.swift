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

    private enum CheckState { case unchecked, mixed, checked }

    private var checkState: CheckState {
        let checkedCount = checkable.filter(\.isChecked).count
        if checkedCount == 0 { return .unchecked }
        return checkedCount == checkable.count ? .checked : .mixed
    }

    /// Reads the group's ready findings from the model at click time, then writes them in one call.
    /// A click in the mixed state checks everything.
    private func toggleGroup() {
        let ready = model.findings.filter { $0.group == group && $0.status == .ready }
        let allChecked = !ready.isEmpty && ready.allSatisfy(\.isChecked)
        model.setChecked(Set(ready.map(\.id)), !allChecked)
    }

    private var checkboxSymbol: String {
        switch checkState {
        case .unchecked: "square"
        case .mixed: "minus.square.fill"
        case .checked: "checkmark.square.fill"
        }
    }

    private var checkboxValue: LocalizedStringKey {
        switch checkState {
        case .unchecked: "unchecked"
        case .mixed: "mixed"
        case .checked: "checked"
        }
    }

    private var commonAction: CleanAction? {
        let actions = Set(fileFindings.map(\.action))
        return actions.count == 1 ? actions.first : nil
    }

    var body: some View {
        HStack(spacing: 8) {
            Button(action: toggleGroup) {
                Image(systemName: checkboxSymbol)
                    .foregroundStyle(checkState == .unchecked ? Color.secondary : Color.accentColor)
                    .imageScale(.large)
            }
            .buttonStyle(.plain)
            .disabled(checkable.isEmpty)
            .accessibilityLabel(Text(verbatim: group.displayName))
            .accessibilityValue(checkboxValue)
            Text(verbatim: group.displayName).font(.headline)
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
