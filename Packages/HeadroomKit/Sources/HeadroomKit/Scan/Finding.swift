import Foundation

public enum FindingStatus: String, Codable, Sendable { case ready, needsAccess, toolNotRunning }

public enum VolumeRef: Hashable, Codable, Sendable {
    case internalDisk
    case drive(uuid: String)
}

/// One thing the user can review and clean: a folder with a size, or a command.
public struct Finding: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let ruleId: String
    public let group: RuleGroup
    public let path: URL?
    /// Files findings: the folder the match was found in (the path itself when the rule location has no `*`). Nil for commands.
    public let location: URL?
    public let commandLine: [String]?
    public let sizeBytes: Int64?
    public let sizeIsUpperBound: Bool
    public let lastModified: Date?
    public let volume: VolumeRef
    public var action: CleanAction
    public var isChecked: Bool
    public let status: FindingStatus

    public init(
        id: UUID = UUID(), ruleId: String, group: RuleGroup, path: URL?, location: URL? = nil, commandLine: [String]?,
        sizeBytes: Int64?, sizeIsUpperBound: Bool, lastModified: Date?, volume: VolumeRef,
        action: CleanAction, isChecked: Bool, status: FindingStatus
    ) {
        self.id = id; self.ruleId = ruleId; self.group = group; self.path = path; self.location = location
        self.commandLine = commandLine; self.sizeBytes = sizeBytes
        self.sizeIsUpperBound = sizeIsUpperBound; self.lastModified = lastModified
        self.volume = volume; self.action = action; self.isChecked = isChecked; self.status = status
    }
}
