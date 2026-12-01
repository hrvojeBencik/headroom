import SwiftUI

/// One step of a longer operation: waiting, running, done or failed.
struct ProgressRow: View {
    enum State: Equatable {
        case waiting
        case running
        case done
        case failed(String)
    }

    let title: String
    let state: State

    var body: some View {
        HStack(spacing: 8) {
            switch state {
            case .waiting:
                Image(systemName: "circle").foregroundStyle(.tertiary)
            case .running:
                ProgressView().controlSize(.small)
            case .done:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            case .failed:
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
            }
            Text(title)
            if case .failed(let reason) = state {
                Text(reason).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .accessibilityElement(children: .combine)
    }
}
