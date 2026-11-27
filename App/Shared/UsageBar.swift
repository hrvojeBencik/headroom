import SwiftUI

/// Disk usage in three segments: used, reclaimable, free.
struct UsageBar: View {
    let used: Int64
    let reclaimable: Int64
    let total: Int64

    init(used: Int64, reclaimable: Int64, total: Int64) {
        self.used = used
        self.reclaimable = reclaimable
        self.total = total
    }

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let totalValue = Double(max(total, 1))
            let usedFraction = min(max(Double(used) / totalValue, 0), 1)
            let reclaimFraction = min(max(Double(reclaimable) / totalValue, 0), 1 - usedFraction)
            HStack(spacing: 0) {
                Rectangle().fill(Color.accentColor).frame(width: width * usedFraction)
                Rectangle().fill(Color.orange).frame(width: width * reclaimFraction)
                Rectangle().fill(.quaternary)
            }
            .clipShape(RoundedRectangle(cornerRadius: 4))
        }
        .frame(height: 8)
    }
}
