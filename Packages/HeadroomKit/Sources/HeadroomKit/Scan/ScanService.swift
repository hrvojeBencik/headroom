import Foundation

public enum ScanEvent: Sendable {
    case groupStarted(RuleGroup)
    case groupFinished(RuleGroup, [Finding])
    case finished([Finding])
}

/// Runs a full quick scan: every catalog rule plus stale project artifacts, one concurrent task per rule group.
public actor ScanService {
    private let catalog: RuleCatalog
    private let fileScanner: FileRuleScanner
    private let commandSizer: CommandRuleSizer
    private let artifactFinderFactory: @Sendable (_ staleDays: Int) -> ProjectArtifactFinder

    public init(
        catalog: RuleCatalog, fileScanner: FileRuleScanner, commandSizer: CommandRuleSizer,
        artifactFinderFactory: @escaping @Sendable (_ staleDays: Int) -> ProjectArtifactFinder
    ) {
        self.catalog = catalog
        self.fileScanner = fileScanner
        self.commandSizer = commandSizer
        self.artifactFinderFactory = artifactFinderFactory
    }

    /// Events from different groups may interleave. `finished` is always last, and is not sent when the scan is cancelled.
    public func scan(projectRoots: [URL], staleDays: Int) -> AsyncStream<ScanEvent> {
        let rules = catalog.rules
        let fileScanner = fileScanner
        let commandSizer = commandSizer
        let finder = artifactFinderFactory(staleDays)
        return AsyncStream { continuation in
            let task = Task.detached {
                let all = await withTaskGroup(of: (RuleGroup, [Finding]).self) { taskGroup in
                    for group in RuleGroup.allCases {
                        taskGroup.addTask {
                            continuation.yield(.groupStarted(group))
                            var findings: [Finding] = []
                            if group == .projects {
                                findings = await finder.find(in: projectRoots)
                            }
                            for rule in rules where rule.group == group {
                                if Task.isCancelled { break }
                                switch rule.method {
                                case .files: findings += await fileScanner.scan(rule)
                                case .command:
                                    if let f = Self.finding(for: await commandSizer.measure(rule), rule: rule) {
                                        findings.append(f)
                                    }
                                }
                            }
                            let sorted = Self.sortedBySize(findings)
                            if !Task.isCancelled { continuation.yield(.groupFinished(group, sorted)) }
                            return (group, sorted)
                        }
                    }
                    var byGroup: [RuleGroup: [Finding]] = [:]
                    for await (group, findings) in taskGroup { byGroup[group] = findings }
                    return byGroup
                }
                if !Task.isCancelled {
                    continuation.yield(.finished(RuleGroup.allCases.flatMap { all[$0] ?? [] }))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func sortedBySize(_ findings: [Finding]) -> [Finding] {
        findings.enumerated().sorted { a, b in
            switch (a.element.sizeBytes, b.element.sizeBytes) {
            case let (x?, y?): x != y ? x > y : a.offset < b.offset
            case (_?, nil): true
            case (nil, _?): false
            case (nil, nil): a.offset < b.offset
            }
        }.map(\.element)
    }

    static func finding(for measurement: CommandMeasurement, rule: Rule) -> Finding? {
        switch measurement {
        case .notInstalled, .failed:
            return nil
        case .toolNotRunning:
            return commandFinding(rule, size: nil, upperBound: false, checked: false, status: .toolNotRunning)
        case .bytes(let bytes, let upperBound):
            guard bytes >= ByteUnits.findingCutoff else { return nil }
            return commandFinding(rule, size: bytes, upperBound: upperBound, checked: rule.checkedByDefault, status: .ready)
        }
    }

    private static func commandFinding(
        _ rule: Rule, size: Int64?, upperBound: Bool, checked: Bool, status: FindingStatus
    ) -> Finding {
        Finding(
            ruleId: rule.id, group: rule.group, path: nil, location: nil, commandLine: rule.command,
            sizeBytes: size, sizeIsUpperBound: upperBound, lastModified: nil, volume: .internalDisk,
            action: .run, isChecked: checked, status: status)
    }
}
