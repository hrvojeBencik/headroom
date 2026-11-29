import Foundation

public enum JournalOperation: String, Codable, Sendable { case relocate, restore, repair }
public enum JournalPhase: String, Codable, Sendable { case copying, verified, sourceMoved, linked }

public struct JournalEntry: Codable, Sendable, Equatable {
    public let operation: JournalOperation
    public let relocationId: UUID
    public var phase: JournalPhase
    public let source: String
    public let destination: String
    public let driveVolumeUUID: String
    public let backup: String?

    public init(operation: JournalOperation, relocationId: UUID, phase: JournalPhase, source: String,
                destination: String, driveVolumeUUID: String, backup: String?) {
        self.operation = operation
        self.relocationId = relocationId
        self.phase = phase
        self.source = source
        self.destination = destination
        self.driveVolumeUUID = driveVolumeUUID
        self.backup = backup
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
