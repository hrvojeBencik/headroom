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
    /// Regular files this many levels below the project folder count as activity.
    public static let activityDepth = 3

    private let sizes: SizeCalculator
    private let volumes: any VolumeResolving
    private let staleDays: Int
    private let now: @Sendable () -> Date

    public init(sizes: SizeCalculator, volumes: any VolumeResolving, staleDays: Int, now: @escaping @Sendable () -> Date) {
        self.sizes = sizes; self.volumes = volumes; self.staleDays = staleDays; self.now = now
    }

    public func find(in roots: [URL]) async -> [Finding] {
        let threshold = now().addingTimeInterval(-TimeInterval(staleDays) * 86_400)
        let home = (try? PathGuard.resolve(FileManager.default.homeDirectoryForCurrentUser))?
            .path(percentEncoded: false)
        var findings: [Finding] = []
        for root in roots {
            var candidates: [(URL, ArtifactKind)] = []
            search(root, depth: 0, into: &candidates)
            var newestByProject: [String: Date?] = [:]
            for (project, kind) in candidates {
                if Task.isCancelled { return findings }
                let key = project.path(percentEncoded: false)
                if let resolved = try? PathGuard.resolve(project), resolved.path(percentEncoded: false) == home { continue }
                let newest: Date?
                if let known = newestByProject[key] { newest = known } else {
                    newest = Self.newestActivity(in: project)
                    newestByProject[key] = newest
                }
                guard let newest, newest < threshold else { continue }
                let artifact = project.appending(path: kind.folderName, directoryHint: .notDirectory)
                guard let m = try? await sizes.measure(artifact), m.allocatedBytes >= ByteUnits.findingCutoff else { continue }
                findings.append(Finding(
                    ruleId: "projects.\(kind.folderName)", group: .projects, path: artifact, location: project,
                    commandLine: nil, sizeBytes: m.allocatedBytes, sizeIsUpperBound: false, lastModified: newest,
                    volume: volumes.volume(for: artifact), action: .delete, isChecked: true, status: .ready))
            }
        }
        return findings
    }

    // MARK: Search

    private static let artifactNames = Set(ArtifactKind.all.map(\.folderName))

    private func search(_ dir: URL, depth: Int, into out: inout [(URL, ArtifactKind)]) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path(percentEncoded: false)) else { return }
        let nameSet = Set(names)
        for name in names.sorted() {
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

    private static func newestActivity(in project: URL) -> Date? {
        var newest: Date?
        func note(_ date: Date?) { if let date, newest.map({ date > $0 }) ?? true { newest = date } }
        walk(project, level: 1) { note($0) }
        for kind in ArtifactKind.all { for m in kind.manifests { note(regularFileDate(project, m)) } }
        note(regularFileDate(project, ".git/HEAD"))
        note(regularFileDate(project, ".git/index"))
        return newest
    }

    private static func walk(_ dir: URL, level: Int, _ visit: (Date) -> Void) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path(percentEncoded: false)) else { return }
        for name in names {
            var st = stat()
            guard lstat(dir.appending(path: name, directoryHint: .notDirectory).path(percentEncoded: false), &st) == 0 else { continue }
            switch st.st_mode & S_IFMT {
            case S_IFREG: visit(Date(timeIntervalSince1970: modTime(st)))
            case S_IFDIR where level < activityDepth && name != ".git" && !artifactNames.contains(name):
                walk(dir.appending(path: name, directoryHint: .notDirectory), level: level + 1, visit)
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
