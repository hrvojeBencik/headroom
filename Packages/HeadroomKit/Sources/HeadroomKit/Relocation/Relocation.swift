import Foundation

public enum RelocationState: String, Codable, Sendable {
    case awaitingConfirmation, active, driveMissing, destinationMissing, broken
}

public struct Relocation: Codable, Sendable, Identifiable, Equatable {
    public let id: UUID
    public let targetId: String
    public let sourcePath: String
    /// Folder path relative to the drive mount path.
    public let destinationPath: String
    public let driveVolumeUUID: String
    public var driveName: String
    public var state: RelocationState
    public let sizeBytes: Int64
    public var backupPath: String?
    public let createdAt: Date

    public init(id: UUID = UUID(), targetId: String, sourcePath: String, destinationPath: String,
                driveVolumeUUID: String, driveName: String, state: RelocationState, sizeBytes: Int64,
                backupPath: String? = nil, createdAt: Date = Date()) {
        self.id = id
        self.targetId = targetId
        self.sourcePath = sourcePath
        self.destinationPath = destinationPath
        self.driveVolumeUUID = driveVolumeUUID
        self.driveName = driveName
        self.state = state
        self.sizeBytes = sizeBytes
        self.backupPath = backupPath
        self.createdAt = createdAt
    }
}

public extension DriveZone {
    /// Zones for every mounted drive: its Headroom folder, then its relocation destinations (input order),
    /// then the project roots that resolve to a path strictly inside the mount path.
    static func zones(drives: [Drive], relocations: [Relocation], projectRoots: [URL]) -> [DriveZone] {
        var result: [DriveZone] = []
        for drive in drives {
            guard let mount = drive.mountPath else { continue }
            result.append(DriveZone(root: mount.appending(path: "Headroom", directoryHint: .notDirectory), kind: .headroomFolder))
            for r in relocations where r.driveVolumeUUID == drive.volumeUUID {
                result.append(DriveZone(root: mount.appending(path: r.destinationPath, directoryHint: .notDirectory), kind: .relocationDestination))
            }
            let mountComponents = comparable((try? PathGuard.resolve(mount)) ?? mount.standardizedFileURL)
            for root in projectRoots {
                guard let resolved = try? PathGuard.resolve(root) else { continue }
                let c = comparable(resolved)
                if c.count > mountComponents.count, zip(c, mountComponents).allSatisfy({ $0 == $1 }) {
                    result.append(DriveZone(root: resolved, kind: .projectRoot))
                }
            }
        }
        return result
    }

    private static func comparable(_ url: URL) -> [String] {
        url.path(percentEncoded: false).split(separator: "/", omittingEmptySubsequences: true)
            .map { $0.precomposedStringWithCanonicalMapping.lowercased() }
    }
}
