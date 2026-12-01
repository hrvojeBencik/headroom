import SwiftUI
import HeadroomKit

/// A drive format's rating: Ready, Usable or Not suitable.
struct RatingBadge: View {
    let rating: DriveRating

    var body: some View {
        Label(title, systemImage: symbol)
            .font(.caption)
            .foregroundStyle(color)
    }

    private var title: LocalizedStringKey {
        switch rating {
        case .ready: "Ready"
        case .usable: "Usable"
        case .notSuitable: "Not suitable"
        }
    }

    private var symbol: String {
        switch rating {
        case .ready: "checkmark.circle.fill"
        case .usable: "exclamationmark.circle.fill"
        case .notSuitable: "xmark.circle.fill"
        }
    }

    private var color: Color {
        switch rating {
        case .ready: .green
        case .usable: .orange
        case .notSuitable: .red
        }
    }
}

extension DriveFormat {
    var displayName: String {
        switch self {
        case .apfs: String(localized: "APFS")
        case .hfs: String(localized: "Mac OS Extended")
        case .exfat: String(localized: "ExFAT")
        case .msdos: String(localized: "MS-DOS (FAT)")
        case .ntfs: String(localized: "NTFS")
        case .other: String(localized: "Other")
        }
    }
}

extension Drive {
    static let unresolvedHelp = String(localized: "Headroom could not identify this drive's physical disk.")
}
