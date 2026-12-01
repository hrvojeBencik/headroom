import SwiftUI
import HeadroomKit

/// One relocation on the Drives screen: source path, size, state, and the actions its state allows.
struct RelocationRow: View {
    @Environment(AppModel.self) private var model
    let relocation: Relocation

    @State private var confirmDeleteBackup = false
    @State private var confirmUndo = false

    private var driveName: String { model.driveName(for: relocation) }
    private var activity: RelocationActivity? {
        model.relocationActivity?.relocationID == relocation.id ? model.relocationActivity : nil
    }
    private var targetName: String { RelocationTarget.named(relocation.targetId)?.displayName ?? relocation.targetId }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.displayPath(relocation.sourcePath))
                        .font(.callout)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(targetName).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                SizeText(relocation.sizeBytes).font(.callout).foregroundStyle(.secondary)
                StateBadge(state: relocation.state)
            }
            if let explanation = RelocationText.explanation(
                relocation.state, driveName: driveName, destination: relocation.destinationPath) {
                Text(explanation).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            notes
            if let activity {
                HStack {
                    ProgressRow(title: activity.step, state: .running)
                    if activity.stoppable {
                        Button("Stop") { model.stopRelocationOperation() }
                            .controlSize(.small)
                    }
                }
            } else {
                actions
            }
            if let issue = model.relocationIssues[relocation.id] {
                if let failure = issue.failure, failure.hasFix {
                    RelocationFailureView(failure: failure) { model.clearIssue(relocation.id) }
                } else {
                    Text(issue.message).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .sheet(isPresented: $confirmDeleteBackup) {
            DestructiveConfirmSheet(
                title: "Delete backup?",
                message: Text("The backup of \(model.displayPath(relocation.sourcePath)) on this Mac (\(size)) is deleted permanently. The folder stays on \(driveName). After this, Undo is no longer possible."),
                confirmTitle: "Delete backup"
            ) { model.deleteBackup(relocation) }
        }
        .sheet(isPresented: $confirmUndo) {
            DestructiveConfirmSheet(
                title: "Undo this move?",
                message: Text("Undo moves the folder back and deletes the copy on \(driveName)."),
                confirmTitle: "Undo"
            ) { model.undo(relocation) }
        }
    }

    private var size: String { relocation.sizeBytes.formatted(ByteCountFormatStyle(style: .file)) }

    @ViewBuilder private var notes: some View {
        if model.rewriteFailures.contains(relocation.id) {
            Text("Headroom could not point the link at \(driveName)'s new location.")
                .font(.caption).foregroundStyle(.secondary)
        } else if model.rewrittenLinks.contains(relocation.id) {
            Text("The link now points at \(driveName)'s new location.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var actions: some View {
        switch relocation.state {
        case .awaitingConfirmation:
            HStack {
                Spacer()
                Button("Undo") { confirmUndo = true }
                Button("Delete backup") { confirmDeleteBackup = true }
            }
            .disabled(model.relocationActionsDisabled)
        case .active:
            HStack {
                Spacer()
                Button("Move back") { model.restore(relocation) }
            }
            .disabled(model.relocationActionsDisabled)
        case .broken:
            HStack {
                Spacer()
                Button("Repair") { model.repair(relocation) }
            }
            .disabled(model.relocationActionsDisabled)
        case .driveMissing, .destinationMissing:
            EmptyView()
        }
    }
}

extension RelocationFailure {
    /// Whether `RelocationFailureView` offers a fix for it.
    var hasFix: Bool {
        switch self {
        case .appsRunning, .gradleDaemonsRunning, .simulatorsBooted: true
        default: false
        }
    }
}
