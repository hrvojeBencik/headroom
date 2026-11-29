import Foundation

public enum DriveFormat: String, Codable, Sendable { case apfs, hfs, exfat, msdos, ntfs, other }

public enum DriveRating: String, Sendable { case ready, usable, notSuitable }

public extension DriveFormat {
    /// `kDADiskDescriptionVolumeKindKey` value: "apfs", "hfs", "exfat", "msdos", "ntfs".
    init(volumeKind: String) {
        self = DriveFormat(rawValue: volumeKind.lowercased()) ?? .other
    }

    var rating: DriveRating {
        switch self {
        case .apfs: .ready
        case .hfs: .usable
        case .exfat, .msdos, .ntfs, .other: .notSuitable
        }
    }

    var ratingMessage: String {
        switch rating {
        case .ready: "Ready for projects and caches."
        case .usable: "Works. APFS is faster on SSDs."
        case .notSuitable: "Breaks file permissions and links that git, Xcode and Gradle need."
        }
    }
}

public struct Drive: Identifiable, Sendable, Equatable {
    public var id: String { volumeUUID }
    public let volumeUUID: String
    public let name: String
    public let bsdName: String
    public let physicalDiskBsdName: String
    /// False when the physical disk could not be named with certainty: an APFS volume whose
    /// disk came from the DiskArbitration fallback (the synthesized container), or an APFS
    /// container with more than one physical store. Erase and Eject refuse such drives.
    public let physicalDiskResolved: Bool
    public let format: DriveFormat
    public let capacityBytes: Int64
    public let freeBytes: Int64
    public let mountPath: URL?

    public init(volumeUUID: String, name: String, bsdName: String, physicalDiskBsdName: String,
                physicalDiskResolved: Bool, format: DriveFormat, capacityBytes: Int64, freeBytes: Int64,
                mountPath: URL?) {
        self.volumeUUID = volumeUUID
        self.name = name
        self.bsdName = bsdName
        self.physicalDiskBsdName = physicalDiskBsdName
        self.physicalDiskResolved = physicalDiskResolved
        self.format = format
        self.capacityBytes = capacityBytes
        self.freeBytes = freeBytes
        self.mountPath = mountPath
    }
}
