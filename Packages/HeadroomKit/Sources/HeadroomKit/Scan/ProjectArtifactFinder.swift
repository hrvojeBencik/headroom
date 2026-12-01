import Foundation

/// A build artifact folder and the sibling manifest files that prove it belongs to a project.
public struct ArtifactKind: Sendable, Equatable {
    public let folderName: String
    public let manifests: [String]

    public static let all: [ArtifactKind] = [
        ArtifactKind(folderName: "node_modules", manifests: ["package.json"]),
        ArtifactKind(folderName: "build", manifests: ["pubspec.yaml", "build.gradle", "build.gradle.kts"]),
        ArtifactKind(folderName: ".dart_tool", manifests: ["pubspec.yaml"]),
        ArtifactKind(folderName: "Pods", manifests: ["Podfile"]),
        ArtifactKind(folderName: ".gradle", manifests: [
            "settings.gradle", "settings.gradle.kts", "build.gradle", "build.gradle.kts",
        ]),
        ArtifactKind(folderName: "target", manifests: ["Cargo.toml"]),
        ArtifactKind(folderName: ".next", manifests: ["next.config.js", "next.config.mjs", "next.config.ts"]),
    ]
}

/// Finds build artifact folders in projects that have not been touched for `staleDays`.
public struct ProjectArtifactFinder: Sendable {
    /// The project folder may sit this many levels below a root (the root is level 0).
    public static let maxSearchDepth = 5
    /// Entries this many levels below the project folder count as activity.
    public static let activityDepth = 8
    /// A project with more entries than this, none of them fresh, is treated as fresh: huge trees are never judged stale.
    public static let activityEntryCap = 20_000

    private let sizes: SizeCalculator
    private let volumes: any VolumeResolving
    private let staleDays: Int
    private let now: @Sendable () -> Date
    private let home: URL
    private let entryCap: Int

    public init(
        sizes: SizeCalculator, volumes: any VolumeResolving, staleDays: Int, now: @escaping @Sendable () -> Date,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        self.init(sizes: sizes, volumes: volumes, staleDays: staleDays, now: now, home: home, entryCap: Self.activityEntryCap)
    }

    init(
        sizes: SizeCalculator, volumes: any VolumeResolving, staleDays: Int, now: @escaping @Sendable () -> Date,
        home: URL, entryCap: Int
    ) {
        self.sizes = sizes; self.volumes = volumes; self.staleDays = staleDays; self.now = now
        self.home = home; self.entryCap = entryCap
    }

    public func find(in roots: [URL]) async -> [Finding] {
        let threshold = now().addingTimeInterval(-TimeInterval(staleDays) * 86_400)
        let homeKey = Self.comparable(home)
        var findings: [Finding] = []
        var seen = Set<String>()
        for given in roots {
            let root = Self.normalized(given)
            var candidates: [(URL, ArtifactKind)] = []
            search(root, depth: 0, into: &candidates)
            var newestByProject: [String: Date?] = [:]
            for (project, kind) in candidates {
                if Task.isCancelled { return findings }
                let key = project.path(percentEncoded: false)
                if let resolved = try? PathGuard.resolve(project), Self.comparable(resolved) == homeKey { continue }
                let artifact = project.appending(path: kind.folderName, directoryHint: .notDirectory)
                guard seen.insert(artifact.path(percentEncoded: false)).inserted else { continue }
                let newest: Date?
                if let known = newestByProject[key] { newest = known } else {
                    newest = staleActivity(in: project, threshold: threshold)
                    newestByProject[key] = newest
                }
                guard let newest else { continue }
                guard let m = try? await sizes.measure(artifact), m.allocatedBytes >= ByteUnits.findingCutoff else { continue }
                findings.append(Finding(
                    ruleId: "projects.\(kind.folderName)", group: .projects, path: artifact, location: project,
                    commandLine: nil, sizeBytes: m.allocatedBytes, sizeIsUpperBound: false, lastModified: newest,
                    volume: volumes.volume(for: artifact), action: .delete, isChecked: true, status: .ready))
            }
        }
        return findings
    }

    private static func normalized(_ url: URL) -> URL {
        var path = url.path(percentEncoded: false)
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return URL(filePath: path, directoryHint: .notDirectory)
    }

    private static func comparable(_ url: URL) -> [String] {
        url.path(percentEncoded: false).precomposedStringWithCanonicalMapping.lowercased()
            .split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    }

    // MARK: Search

    private static let artifactNames = Set(ArtifactKind.all.map(\.folderName))

    private func search(_ dir: URL, depth: Int, into out: inout [(URL, ArtifactKind)]) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path(percentEncoded: false)) else { return }
        let nameSet = Set(names)
        if Task.isCancelled { return }
        for name in names.sorted() where !HeadroomArtifacts.isHeadroomArtifact(name: name) {
            if Self.artifactNames.contains(name), Self.isDirectory(dir, name) {
                for kind in ArtifactKind.all where kind.folderName == name && kind.manifests.contains(where: nameSet.contains) {
                    out.append((dir, kind))
                }
            } else if depth < Self.maxSearchDepth, !name.hasPrefix("."), Self.isDirectory(dir, name) {
                search(dir.appending(path: name, directoryHint: .notDirectory), depth: depth + 1, into: &out)
            }
        }
    }

    // MARK: Activity

    private struct Activity {
        let threshold: Date
        var newest: Date?
        var count = 0
        var fresh = false
        mutating func note(_ date: Date) {
            if newest.map({ date > $0 }) ?? true { newest = date }
            if date >= threshold { fresh = true }
        }
    }

    /// The project's newest activity date when it is stale; nil when anything is newer than `threshold`
    /// (or the walk hits the entry cap, or there is nothing to judge).
    private func staleActivity(in project: URL, threshold: Date) -> Date? {
        var state = Activity(threshold: threshold)
        for kind in ArtifactKind.all { for m in kind.manifests { Self.regularFileDate(project, m).map { state.note($0) } } }
        for rel in [".git/HEAD", ".git/index", ".git/logs/HEAD"] { Self.regularFileDate(project, rel).map { state.note($0) } }
        if !state.fresh { walk(project, level: 1, &state) }
        return state.fresh ? nil : state.newest
    }

    private func walk(_ dir: URL, level: Int, _ state: inout Activity) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path(percentEncoded: false)) else { return }
        for name in names {
            if state.fresh || Task.isCancelled { return }
            state.count += 1
            if state.count > entryCap { state.fresh = true; return }
            let child = dir.appending(path: name, directoryHint: .notDirectory)
            var st = stat()
            guard lstat(child.path(percentEncoded: false), &st) == 0 else { continue }
            switch st.st_mode & S_IFMT {
            case S_IFREG: state.note(Date(timeIntervalSince1970: Self.modTime(st)))
            case S_IFDIR where !name.hasPrefix(".") && !Self.artifactNames.contains(name):
                state.note(Date(timeIntervalSince1970: Self.modTime(st)))
                if level < Self.activityDepth { walk(child, level: level + 1, &state) }
            default: break
            }
        }
    }

    private static func regularFileDate(_ dir: URL, _ rel: String) -> Date? {
        var st = stat()
        guard lstat(dir.appending(path: rel, directoryHint: .notDirectory).path(percentEncoded: false), &st) == 0,
              st.st_mode & S_IFMT == S_IFREG else { return nil }
        return Date(timeIntervalSince1970: modTime(st))
    }

    private static func modTime(_ st: stat) -> TimeInterval {
        TimeInterval(st.st_mtimespec.tv_sec) + TimeInterval(st.st_mtimespec.tv_nsec) / 1e9
    }

    /// A real folder (not a link), by lstat.
    private static func isDirectory(_ dir: URL, _ name: String) -> Bool {
        var st = stat()
        return lstat(dir.appending(path: name, directoryHint: .notDirectory).path(percentEncoded: false), &st) == 0
            && st.st_mode & S_IFMT == S_IFDIR
    }
}
