import Darwin
import Foundation

/// Turns the `files` locations of a rule into findings with sizes.
public struct FileRuleScanner: Sendable {
    private let paths: HomePaths
    private let sizes: SizeCalculator
    private let volumes: any VolumeResolving

    public init(paths: HomePaths, sizes: SizeCalculator, volumes: any VolumeResolving) {
        self.paths = paths
        self.sizes = sizes
        self.volumes = volumes
    }

    public func scan(_ rule: Rule) async -> [Finding] {
        guard rule.method == .files else { return [] }
        let excludes = (rule.excludes ?? []).map { Self.components(of: paths.expand($0)) }
        var findings: [Finding] = []
        for location in rule.locations ?? [] {
            for match in matches(for: location) {
                if Task.isCancelled { return findings }
                let parts = Self.components(of: match)
                if excludes.contains(where: { parts.starts(with: $0) }) { continue }
                if let finding = await finding(for: match, rule: rule) { findings.append(finding) }
            }
        }
        return findings
    }

    private func finding(for url: URL, rule: Rule) async -> Finding? {
        let size: Int64?
        let modified: Date?
        let status: FindingStatus
        do {
            let m = try await sizes.measure(url)
            guard m.allocatedBytes >= ByteUnits.findingCutoff else { return nil }
            size = m.allocatedBytes; modified = m.newestModification; status = .ready
        } catch MeasureError.missing {
            return nil
        } catch is CancellationError {
            return nil
        } catch {
            size = nil; modified = nil; status = .needsAccess
        }
        return Finding(
            ruleId: rule.id, group: rule.group, path: url, commandLine: nil,
            sizeBytes: size, sizeIsUpperBound: false, lastModified: modified,
            volume: volumes.volume(for: url), action: rule.defaultAction,
            isChecked: status == .ready && rule.checkedByDefault, status: status)
    }

    private static func components(of url: URL) -> [String] {
        url.standardizedFileURL.pathComponents
    }

    /// Walks the expanded pattern; components containing `*` are matched with fnmatch against directory entries.
    private func matches(for location: String) -> [URL] {
        let parts = paths.expand(location).pathComponents.dropFirst()
        var candidates: [[String]] = [["/"]]
        for part in parts {
            var next: [[String]] = []
            for base in candidates {
                if part.contains("*") {
                    let dir = Self.url(base)
                    guard let entries = try? FileManager.default.contentsOfDirectory(atPath: dir.path(percentEncoded: false)) else { continue }
                    for name in entries.sorted() where fnmatch(part, name, 0) == 0 {
                        next.append(base + [name])
                    }
                } else {
                    next.append(base + [part])
                }
            }
            candidates = next
        }
        return candidates.map(Self.url)
    }

    private static func url(_ components: [String]) -> URL {
        var path = components.first == "/" ? "" : components.first ?? ""
        for c in components.dropFirst() { path += "/" + c }
        return URL(filePath: path.isEmpty ? "/" : path, directoryHint: .notDirectory)
    }
}
