import SwiftUI
import HeadroomKit

/// A relocation's state: Awaiting confirmation, Active, Drive missing, Destination missing or Broken.
struct StateBadge: View {
    let state: RelocationState

    var body: some View {
        Label(Self.title(state), systemImage: symbol)
            .font(.caption)
            .foregroundStyle(color)
    }

    nonisolated static func title(_ state: RelocationState) -> String {
        switch state {
        case .awaitingConfirmation: String(localized: "Awaiting confirmation")
        case .active: String(localized: "Active")
        case .driveMissing: String(localized: "Drive missing")
        case .destinationMissing: String(localized: "Destination missing")
        case .broken: String(localized: "Broken")
        }
    }

    private var symbol: String {
        switch state {
        case .awaitingConfirmation: "clock.fill"
        case .active: "checkmark.circle.fill"
        case .driveMissing: "externaldrive.badge.xmark"
        case .destinationMissing: "questionmark.folder.fill"
        case .broken: "exclamationmark.triangle.fill"
        }
    }

    private var color: Color {
        switch state {
        case .awaitingConfirmation: .yellow
        case .active: .green
        case .driveMissing, .destinationMissing, .broken: .red
        }
    }
}

extension RelocationState {
    /// Drive missing, Destination missing and Broken: the states the menu bar and Overview warn about.
    var isWarning: Bool {
        switch self {
        case .driveMissing, .destinationMissing, .broken: true
        case .awaitingConfirmation, .active: false
        }
    }
}
