import SwiftUI
import AppKit
import HeadroomKit

/// One finding: a file or folder, a command, or a row that cannot be measured yet.
struct FindingRow: View {
    @Environment(AppModel.self) private var model
    let finding: Finding

    private static let fullDiskAccessURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Toggle("Include", isOn: Binding(
                get: { finding.isChecked },
                set: { model.setChecked([finding.id], $0) }))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .disabled(finding.status != .ready)
            VStack(alignment: .leading, spacing: 2) {
                title
                Text(rebuiltBy).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            trailing
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder private var title: some View {
        if let commandLine = finding.commandLine {
            Text(commandLine.joined(separator: " ")).font(.callout.monospaced())
        } else if let path = finding.path {
            HStack(spacing: 6) {
                Text(Self.displayPath(path, home: model.homePath)).lineLimit(1).truncationMode(.middle)
                if case .drive = finding.volume {
                    Text("External drive").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private var trailing: some View {
        switch finding.status {
        case .needsAccess:
            HStack(spacing: 8) {
                Text("Needs access").foregroundStyle(.secondary)
                Button("Open Settings…") { NSWorkspace.shared.open(Self.fullDiskAccessURL) }
            }
        case .toolNotRunning:
            Text("Start \(toolName) to measure").foregroundStyle(.secondary)
        case .ready:
            HStack(spacing: 12) {
                if let modified = finding.lastModified {
                    Text(modified, style: .relative).foregroundStyle(.secondary)
                }
                SizeText(finding.sizeBytes, upperBound: finding.sizeIsUpperBound)
                    .frame(minWidth: 72, alignment: .trailing)
                if finding.action == .run {
                    Text("Run").foregroundStyle(.secondary).frame(minWidth: 100, alignment: .trailing)
                } else {
                    ActionPicker(selection: finding.action) { model.setAction($0, for: [finding.id]) }
                }
            }
        }
    }

    private var rebuiltBy: String {
        if finding.ruleId.hasPrefix("projects.") {
            return String(localized: "Rebuilt by the next install or build")
        }
        return model.catalog.rule(id: finding.ruleId)?.rebuiltBy ?? ""
    }

    private var toolName: String {
        let command = finding.commandLine ?? model.catalog.rule(id: finding.ruleId)?.command ?? []
        let first = (command.first.map { ($0 as NSString).lastPathComponent }) ?? ""
        return first.prefix(1).uppercased() + first.dropFirst()
    }

    /// The path with the home folder shown as "~".
    static func displayPath(_ url: URL, home: String) -> String {
        let path = url.path
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }
}
