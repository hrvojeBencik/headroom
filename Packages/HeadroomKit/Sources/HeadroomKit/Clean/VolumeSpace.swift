import Foundation

/// Free bytes on a volume, with the volume's identifier so two readings can be checked to come from the same volume.
public struct FreeSpaceReading: Sendable, Equatable {
    public let bytes: Int64
    public let volumeID: String

    public init(bytes: Int64, volumeID: String) {
        self.bytes = bytes
        self.volumeID = volumeID
    }
}

/// Reads free and total space of the volume a path lives on.
public protocol VolumeSpaceReading: Sendable {
    func freeBytes(at url: URL) -> Int64?
    func totalBytes(at url: URL) -> Int64?
    /// Free bytes read at `url`, or at its nearest existing ancestor when `url` no longer exists, with the volume
    /// the reading came from. Callers compare `volumeID` so a reading never silently moves to another volume.
    func freeSpace(at url: URL) -> FreeSpaceReading?
}

public struct SystemVolumeSpace: VolumeSpaceReading {
    public init() {}

    /// The figure Finder shows: available capacity for important usage, which counts purgeable space.
    public func freeBytes(at url: URL) -> Int64? {
        (try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage
    }

    public func totalBytes(at url: URL) -> Int64? {
        ((try? url.resourceValues(forKeys: [.volumeTotalCapacityKey]))?.volumeTotalCapacity).map(Int64.init)
    }

    public func freeSpace(at url: URL) -> FreeSpaceReading? {
        guard let existing = Self.nearestExisting(url),
              let values = try? existing.resourceValues(
                  forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeIdentifierKey]),
              let bytes = values.volumeAvailableCapacityForImportantUsage,
              let id = values.volumeIdentifier
        else { return nil }
        let token = (id as? Data)?.base64EncodedString() ?? String(describing: id)
        return FreeSpaceReading(bytes: bytes, volumeID: token)
    }

    private static func nearestExisting(_ url: URL) -> URL? {
        var current = url.standardizedFileURL
        while true {
            if FileManager.default.fileExists(atPath: current.path(percentEncoded: false)) { return current }
            let parent = current.deletingLastPathComponent()
            if parent.path(percentEncoded: false) == current.path(percentEncoded: false) { return nil }
            current = parent
        }
    }
}
