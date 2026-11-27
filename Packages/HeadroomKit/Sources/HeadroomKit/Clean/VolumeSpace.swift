import Foundation

/// Reads free and total space of the volume a path lives on.
public protocol VolumeSpaceReading: Sendable {
    func freeBytes(at url: URL) -> Int64?
    func totalBytes(at url: URL) -> Int64?
}

public struct SystemVolumeSpace: VolumeSpaceReading {
    public init() {}

    /// The figure Finder shows: available capacity for important usage, which counts purgeable space.
    public func freeBytes(at url: URL) -> Int64? {
        Self.values(at: url, .volumeAvailableCapacityForImportantUsageKey)?.volumeAvailableCapacityForImportantUsage
    }

    public func totalBytes(at url: URL) -> Int64? {
        (Self.values(at: url, .volumeTotalCapacityKey)?.volumeTotalCapacity).map(Int64.init)
    }

    /// Reads from the nearest existing ancestor, so a path that a clean just removed still reads its volume.
    private static func values(at url: URL, _ key: URLResourceKey) -> URLResourceValues? {
        var current = url.standardizedFileURL
        while true {
            if FileManager.default.fileExists(atPath: current.path(percentEncoded: false)) {
                return try? current.resourceValues(forKeys: [key])
            }
            let parent = current.deletingLastPathComponent()
            if parent.path(percentEncoded: false) == current.path(percentEncoded: false) { return nil }
            current = parent
        }
    }
}
