import Foundation

public protocol VolumeResolving: Sendable {
    func volume(for url: URL) -> VolumeRef
}

/// Reads the volume a path lives on. Internal volumes map to `.internalDisk`; others to `.drive(uuid:)`.
public struct SystemVolumeResolver: VolumeResolving {
    public init() {}

    public func volume(for url: URL) -> VolumeRef {
        // Resolve links so a relocated folder reports the drive it really lives on.
        let target = url.resolvingSymlinksInPath()
        let values = try? target.resourceValues(forKeys: [.volumeIsInternalKey, .volumeUUIDStringKey])
        if values?.volumeIsInternal == false, let uuid = values?.volumeUUIDString {
            return .drive(uuid: uuid)
        }
        return .internalDisk
    }
}
