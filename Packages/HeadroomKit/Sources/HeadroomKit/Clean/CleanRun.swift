import Foundation

public enum CleanItemResult: String, Codable, Sendable { case removed, failed, skipped }

/// How one finding ended in a clean run.
public struct CleanRunItem: Codable, Sendable, Equatable {
    public let ruleId: String
    /// The finding's path, or for a command finding its command line joined with single spaces.
    public let path: String
    public let sizeBytes: Int64?
    public let action: CleanAction
    public let result: CleanItemResult
    public let error: String?

    public init(ruleId: String, path: String, sizeBytes: Int64?, action: CleanAction, result: CleanItemResult, error: String?) {
        self.ruleId = ruleId; self.path = path; self.sizeBytes = sizeBytes
        self.action = action; self.result = result; self.error = error
    }
}

/// One clean run, as shown in the summary and kept in History.
public struct CleanRun: Codable, Sendable, Identifiable, Equatable {
    public let id: UUID
    public let startedAt: Date
    public var finishedAt: Date?
    public var items: [CleanRunItem]
    /// Estimated bytes removed by deleting and by commands.
    public var freedBytes: Int64
    /// Estimated bytes moved to the Trash; they return only after the Trash is emptied.
    public var trashedBytes: Int64
    /// Measured change in free space over the affected volumes (after minus before; can be negative).
    public var measuredFreedBytes: Int64

    public init(
        id: UUID = UUID(), startedAt: Date, finishedAt: Date? = nil, items: [CleanRunItem] = [],
        freedBytes: Int64 = 0, trashedBytes: Int64 = 0, measuredFreedBytes: Int64 = 0
    ) {
        self.id = id; self.startedAt = startedAt; self.finishedAt = finishedAt; self.items = items
        self.freedBytes = freedBytes; self.trashedBytes = trashedBytes; self.measuredFreedBytes = measuredFreedBytes
    }
}
