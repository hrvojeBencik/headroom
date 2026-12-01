import SwiftUI
import HeadroomKit

/// Backups waiting for confirmation, relocations in a warning state, and unreadable relocation files. Shown in the
/// menu bar panel and as a box on Overview.
struct RelocationWarnings: View {
    @Environment(AppModel.self) private var model
    /// The menu bar form leaves out the explanations.
    var compact = false

    @MainActor static func hasContent(_ model: AppModel) -> Bool {
        model.backupsAwaitingCount > 0 || !model.relocationWarnings.isEmpty || model.journalUnreadable
            || model.relocationsUnreadable
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if model.backupsAwaitingCount > 0 {
                Label {
                    Text("^[\(model.backupsAwaitingCount) backup](inflect: true) waiting for confirmation")
                } icon: {
                    Image(systemName: "clock.fill").foregroundStyle(.yellow)
                }
            }
            ForEach(model.relocationWarnings) { relocation in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(model.displayPath(relocation.sourcePath)).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        StateBadge(state: relocation.state)
                    }
                    if !compact, let explanation = RelocationText.explanation(
                        relocation.state, driveName: model.driveName(for: relocation),
                        destination: relocation.destinationPath) {
                        Text(explanation).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if model.journalUnreadable {
                warning(RelocationText.journalUnreadable(model.journalPath, home: model.homePath))
            }
            if model.relocationsUnreadable {
                warning(RelocationText.recordsUnreadable(model.relocationsPath, home: model.homePath))
            }
        }
        .font(.callout)
    }

    private func warning(_ text: String) -> some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
        }
    }
}
