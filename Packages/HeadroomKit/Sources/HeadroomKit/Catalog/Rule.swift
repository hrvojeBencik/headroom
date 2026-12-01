import Foundation

public enum RuleGroup: String, Codable, CaseIterable, Sendable { case xcode, android, packages, docker, projects, general }
public enum RuleMethod: String, Codable, Sendable { case files, command }
public enum CleanAction: String, Codable, Sendable { case trash, delete, run }

/// One developer-tool location the app scans and cleans. Decoded from `rules.json`.
public struct Rule: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let group: RuleGroup
    public let name: String
    public let summary: String
    public let rebuiltBy: String
    public let method: RuleMethod
    public let locations: [String]?
    public let excludes: [String]?
    public let command: [String]?
    public let sizeCommand: [String]?
    public let defaultAction: CleanAction
    public let checkedByDefault: Bool
    public let quitFirst: [String]?

    public init(
        id: String, group: RuleGroup, name: String, summary: String, rebuiltBy: String,
        method: RuleMethod, locations: [String]? = nil, excludes: [String]? = nil,
        command: [String]? = nil, sizeCommand: [String]? = nil,
        defaultAction: CleanAction, checkedByDefault: Bool, quitFirst: [String]? = nil
    ) {
        self.id = id; self.group = group; self.name = name; self.summary = summary
        self.rebuiltBy = rebuiltBy; self.method = method; self.locations = locations
        self.excludes = excludes; self.command = command; self.sizeCommand = sizeCommand
        self.defaultAction = defaultAction; self.checkedByDefault = checkedByDefault
        self.quitFirst = quitFirst
    }
}
