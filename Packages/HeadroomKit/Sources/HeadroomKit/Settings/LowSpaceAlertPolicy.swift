/// Decides when the low space notification fires: once per crossing below the threshold.
/// It re-arms when free space rises above the threshold + 5 GB.
public struct LowSpaceAlertPolicy: Sendable, Equatable {
    private let thresholdBytes: Int64
    private var armed = true

    public init(thresholdGB: Int) {
        thresholdBytes = Int64(thresholdGB) * ByteUnits.gigabyte
    }

    /// True once when `freeBytes` drops below the threshold while armed; it then disarms.
    public mutating func shouldAlert(freeBytes: Int64) -> Bool {
        if freeBytes > thresholdBytes + 5 * ByteUnits.gigabyte {
            armed = true
            return false
        }
        guard armed, freeBytes < thresholdBytes else { return false }
        armed = false
        return true
    }
}
