import SwiftUI

/// A byte count as Finder shows it. Nil shows a dash; an upper bound is prefixed with "up to".
struct SizeText: View {
    private let bytes: Int64?
    private let upperBound: Bool

    init(_ bytes: Int64?, upperBound: Bool = false) {
        self.bytes = bytes
        self.upperBound = upperBound
    }

    var body: some View {
        Group {
            if let bytes {
                let formatted = bytes.formatted(ByteCountFormatStyle(style: .file))
                if upperBound { Text("up to \(formatted)") } else { Text(formatted) }
            } else {
                Text("—")
            }
        }
        .monospacedDigit()
    }
}
