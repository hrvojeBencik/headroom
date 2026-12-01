import Foundation

public enum JournalOperation: String, Codable, Sendable { case relocate, restore, repair }
public enum JournalPhase: String, Codable, Sendable { case copying, verified, sourceMoved, linked }

public struct JournalEntry: Codable, Sendable, Equatable {
    /// The operation in flight.
    public let operation: JournalOperation
    /// The relocation the operation belongs to.
    public let relocationId: UUID
    /// Written before the step it names (write-ahead), so that step may be partly done: `copying` before the copy,
    /// `sourceMoved` before the source is renamed (relocate) or the link removed (restore), `linked` before the link
    /// is created (relocate) or the restore copy renamed into place (restore). `verified` is written once the copy
    /// has been verified; it changes nothing on disk. Recovery decides from the file system, with the phase as a hint.
    public var phase: JournalPhase
    /// The internal path: the folder being relocated, or the link being restored.
    public let source: String
    /// The absolute path of the drive folder at operation time.
    public let destination: String
    /// The drive that holds `destination`.
    public let driveVolumeUUID: String
    /// Relocate: the hidden backup the source is renamed to. Restore: the `<source>.headroom-restore` copy.
    public let backup: String?
    /// What this operation creates and may delete on rollback. Relocate: the drive destination. Restore: the
    /// `.headroom-restore` copy.
    public let createdPath: String
    /// What recovery must never delete. Relocate: the source (at `backup` once renamed). Restore: the drive copy.
    public let preservedPath: String

    /// Without `createdPath` and `preservedPath`, they follow from the operation as described on those fields.
    public init(operation: JournalOperation, relocationId: UUID, phase: JournalPhase, source: String,
                destination: String, driveVolumeUUID: String, backup: String?,
                createdPath: String? = nil, preservedPath: String? = nil) {
        self.operation = operation
        self.relocationId = relocationId
        self.phase = phase
        self.source = source
        self.destination = destination
        self.driveVolumeUUID = driveVolumeUUID
        self.backup = backup
        let defaults = Self.defaultPaths(operation: operation, source: source, destination: destination, backup: backup)
        self.createdPath = createdPath ?? defaults.created
        self.preservedPath = preservedPath ?? defaults.preserved
    }

    private enum CodingKeys: String, CodingKey {
        case operation, relocationId, phase, source, destination, driveVolumeUUID, backup, createdPath, preservedPath
    }

    /// Journals written before `createdPath` and `preservedPath` existed get the defaults.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(operation: try c.decode(JournalOperation.self, forKey: .operation),
                  relocationId: try c.decode(UUID.self, forKey: .relocationId),
                  phase: try c.decode(JournalPhase.self, forKey: .phase),
                  source: try c.decode(String.self, forKey: .source),
                  destination: try c.decode(String.self, forKey: .destination),
                  driveVolumeUUID: try c.decode(String.self, forKey: .driveVolumeUUID),
                  backup: try c.decodeIfPresent(String.self, forKey: .backup),
                  createdPath: try c.decodeIfPresent(String.self, forKey: .createdPath),
                  preservedPath: try c.decodeIfPresent(String.self, forKey: .preservedPath))
    }

    private static func defaultPaths(operation: JournalOperation, source: String, destination: String,
                                     backup: String?) -> (created: String, preserved: String) {
        switch operation {
        case .relocate: (destination, source)
        case .restore: (backup ?? source + ".headroom-restore", destination)
        // Repair merges into the drive copy and creates nothing that may be deleted.
        case .repair: ("", destination)
        }
    }
}

public enum JournalError: Error, Equatable { case entryExists, noEntry }

/// Holds at most one in-flight operation in `journal.json`, so a quit mid-move can be recovered.
public actor RelocationJournal {
    private let fileURL: URL
    private let store: JSONFileStore<JournalEntry>

    public init(fileURL: URL) {
        self.fileURL = fileURL
        store = JSONFileStore(fileURL: fileURL)
    }

    public func begin(_ e: JournalEntry) throws {
        guard try store.load() == nil else { throw JournalError.entryExists }
        try store.save(e)
    }

    public func advance(to phase: JournalPhase) throws {
        guard var e = try store.load() else { throw JournalError.noEntry }
        e.phase = phase
        try store.save(e)
    }

    public func clear() throws {
        if FileManager.default.fileExists(atPath: fileURL.path) { try FileManager.default.removeItem(at: fileURL) }
    }

    public func current() throws -> JournalEntry? { try store.load() }
}
