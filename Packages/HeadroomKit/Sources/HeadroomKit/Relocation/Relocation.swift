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

public extension Relocation {
    /// A destination is a relative path of plain components: non-empty, no leading "/", no ".", ".." or empty component.
    static func isValidDestinationPath(_ p: String) -> Bool {
        guard !p.isEmpty, !p.hasPrefix("/"), !p.contains("\0") else { return false }
        return p.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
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
            let mountComponents = comparable((try? PathGuard.resolve(mount)) ?? mount.standardizedFileURL)
            for r in relocations where r.driveVolumeUUID == drive.volumeUUID {
                guard Relocation.isValidDestinationPath(r.destinationPath) else { continue }
                let root = mount.appending(path: r.destinationPath, directoryHint: .notDirectory)
                guard let resolved = try? PathGuard.resolve(root), isStrictlyInside(comparable(resolved), mountComponents) else { continue }
                result.append(DriveZone(root: root, kind: .relocationDestination))
            }
            for root in projectRoots {
                guard let resolved = try? PathGuard.resolve(root) else { continue }
                let c = comparable(resolved)
                if isStrictlyInside(c, mountComponents) {
                    result.append(DriveZone(root: resolved, kind: .projectRoot))
                }
            }
        }
        return result
    }

    private static func isStrictlyInside(_ c: [String], _ root: [String]) -> Bool {
        c.count > root.count && zip(c, root).allSatisfy { $0 == $1 }
    }

    private static func comparable(_ url: URL) -> [String] {
        url.path(percentEncoded: false).split(separator: "/", omittingEmptySubsequences: true)
            .map { $0.precomposedStringWithCanonicalMapping.lowercased() }
    }
}
