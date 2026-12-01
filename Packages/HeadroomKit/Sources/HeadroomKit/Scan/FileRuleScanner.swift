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

    private struct Match {
        let url: URL
        let location: URL
        let denied: Bool
    }

    public func scan(_ rule: Rule) async -> [Finding] {
        guard rule.method == .files else { return [] }
        let excludes = (rule.excludes ?? []).map { Self.key(Self.components(of: paths.expand($0))) }
        var findings: [Finding] = []
        for location in rule.locations ?? [] {
            for match in matches(for: location) {
                if Task.isCancelled { return findings }
                let parts = Self.key(Self.components(of: match.url))
                if excludes.contains(where: { parts.starts(with: $0) }) { continue }
                if match.denied {
                    findings.append(makeFinding(rule: rule, url: match.url, location: match.location, size: nil, modified: nil, status: .needsAccess))
                } else if let finding = await finding(for: match, rule: rule) {
                    findings.append(finding)
                }
            }
        }
        return findings
    }

    private func finding(for match: Match, rule: Rule) async -> Finding? {
        do {
            let m = try await sizes.measure(match.url)
            guard m.allocatedBytes >= ByteUnits.findingCutoff else { return nil }
            return makeFinding(rule: rule, url: match.url, location: match.location, size: m.allocatedBytes, modified: m.newestModification, status: .ready)
        } catch MeasureError.missing {
            return nil
        } catch is CancellationError {
            return nil
        } catch {
            return makeFinding(rule: rule, url: match.url, location: match.location, size: nil, modified: nil, status: .needsAccess)
        }
    }

    private func makeFinding(rule: Rule, url: URL, location: URL, size: Int64?, modified: Date?, status: FindingStatus) -> Finding {
        Finding(
            ruleId: rule.id, group: rule.group, path: url, location: location, commandLine: nil,
            sizeBytes: size, sizeIsUpperBound: false, lastModified: modified,
            volume: volumes.volume(for: url), action: rule.defaultAction,
            isChecked: status == .ready && rule.checkedByDefault, status: status)
    }

    private static func components(of url: URL) -> [String] {
        url.standardizedFileURL.pathComponents
    }

    private static func key(_ components: [String]) -> [String] {
        components.map { $0.precomposedStringWithCanonicalMapping.lowercased() }
    }

    private static func isLink(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFLNK
    }

    private static func realpathString(_ path: String) -> String? {
        guard let raw = realpath(path, nil) else { return nil }
        defer { free(raw) }
        return String(cString: raw)
    }

    /// An intermediate link is followed only when it leads outside the home folder (a relocation link).
    private func mayFollow(_ path: String) -> Bool {
        guard Self.isLink(path) else { return true }
        guard let resolved = Self.realpathString(path) else { return true }  // dangling: nothing below it exists anyway
        let homePath = Self.realpathString(paths.home.path(percentEncoded: false)) ?? paths.home.path(percentEncoded: false)
        let target = Self.key(URL(filePath: resolved).pathComponents)
        return !target.starts(with: Self.key(URL(filePath: homePath).pathComponents))
    }

    /// Walks the expanded pattern; components containing `*` are matched with fnmatch against directory entries.
    private func matches(for location: String) -> [Match] {
        let parts = Array(paths.expand(location).pathComponents.dropFirst())
        let hasStar = parts.contains { $0.contains("*") }
        var candidates: [[String]] = [["/"]]
        var denied: [[String]] = []
        for (index, part) in parts.enumerated() {
            let isLast = index == parts.count - 1
            var next: [[String]] = []
            for base in candidates {
                if part.contains("*") {
                    let dir = Self.url(base).path(percentEncoded: false)
                    let entries: [String]
                    do {
                        entries = try FileManager.default.contentsOfDirectory(atPath: dir)
                    } catch {
                        let code = (error as NSError).userInfo[NSUnderlyingErrorKey].flatMap { ($0 as? NSError)?.code }
                            ?? ((error as NSError).domain == NSPOSIXErrorDomain ? (error as NSError).code : nil)
                        let cocoa = (error as NSError).code
                        let missing = code == Int(ENOENT) || code == Int(ENOTDIR)
                            || cocoa == NSFileReadNoSuchFileError || cocoa == NSFileNoSuchFileError
                        if !missing { denied.append(base) }
                        continue
                    }
                    for name in entries.sorted()
                    where fnmatch(part, name, 0) == 0 && !HeadroomArtifacts.isHeadroomArtifact(name: name) {
                        let path = Self.url(base + [name]).path(percentEncoded: false)
                        if isLast ? Self.isLink(path) : !mayFollow(path) { continue }
                        next.append(base + [name])
                    }
                } else {
                    let path = Self.url(base + [part]).path(percentEncoded: false)
                    if isLast ? Self.isLink(path) : !mayFollow(path) { continue }
                    next.append(base + [part])
                }
            }
            candidates = next
        }
        let found = candidates.map { c -> Match in
            let url = Self.url(c)
            return Match(url: url, location: hasStar ? Self.url(Array(c.dropLast())) : url, denied: false)
        }
        return denied.map { Match(url: Self.url($0), location: Self.url($0), denied: true) } + found
    }

    private static func url(_ components: [String]) -> URL {
        var path = components.first == "/" ? "" : components.first ?? ""
        for c in components.dropFirst() { path += "/" + c }
        return URL(filePath: path.isEmpty ? "/" : path, directoryHint: .notDirectory)
    }
}
