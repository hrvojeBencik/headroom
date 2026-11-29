import Darwin
import Foundation

public struct FolderMeasurement: Sendable, Equatable {
    public let allocatedBytes: Int64
    public let logicalBytes: Int64
    /// Regular files only; folders and links are not counted.
    public let fileCount: Int
    public let linkCount: Int
    /// Folders inside the root, not counting the root itself or links to folders.
    public let directoryCount: Int
    /// Newest modification among regular files; nil when there are none.
    public let newestModification: Date?

    public init(allocatedBytes: Int64, logicalBytes: Int64, fileCount: Int, linkCount: Int, newestModification: Date?,
                directoryCount: Int = 0) {
        self.allocatedBytes = allocatedBytes
        self.logicalBytes = logicalBytes
        self.fileCount = fileCount
        self.linkCount = linkCount
        self.newestModification = newestModification
        self.directoryCount = directoryCount
    }
}

public enum MeasureError: Error, Equatable { case unreadable(String), missing(String) }

/// Measures a folder. Resolves the root once (so a root link is followed once) and never follows links inside it.
public struct SizeCalculator: Sendable {
    private static let checkInterval = 500
    private static let keys: [URLResourceKey] = [
        .totalFileAllocatedSizeKey, .fileSizeKey, .isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey, .contentModificationDateKey,
    ]

    private let onEntriesVisited: (@Sendable (Int) -> Void)?
    /// Lowercased names of regular files left out of every count.
    private let ignoredFileNames: Set<String>

    public init() {
        onEntriesVisited = nil
        ignoredFileNames = []
    }

    /// Leaves regular files with these names (compared case-insensitively) out of every count inside a folder.
    init(ignoringFileNames names: Set<String>) {
        onEntriesVisited = nil
        ignoredFileNames = Set(names.map { $0.lowercased() })
    }

    /// Test hook: called every `checkInterval` entries, just before the cancellation check.
    init(onEntriesVisited: (@Sendable (Int) -> Void)?) {
        self.onEntriesVisited = onEntriesVisited
        ignoredFileNames = []
    }

    public func measure(_ url: URL) async throws -> FolderMeasurement {
        try Task.checkCancellation()
        let given = url.path(percentEncoded: false)
        let root: URL
        do { root = try PathGuard.resolve(url) } catch { throw MeasureError.unreadable(given) }
        let path = root.path(percentEncoded: false)

        var info = stat()
        guard lstat(path, &info) == 0 else {
            throw errno == ENOENT || errno == ENOTDIR ? MeasureError.missing(path) : MeasureError.unreadable(path)
        }
        switch info.st_mode & S_IFMT {
        case S_IFLNK: throw MeasureError.missing(path)  // dangling root link
        case S_IFDIR: return try walk(root, path: path)
        default: return try Self.single(root, path: path)
        }
    }

    private static func single(_ url: URL, path: String) throws -> FolderMeasurement {
        guard let values = try? url.resourceValues(forKeys: Set(keys)) else { throw MeasureError.unreadable(path) }
        var total = Totals()
        total.add(values)
        return total.measurement
    }

    private func walk(_ root: URL, path: String) throws -> FolderMeasurement {
        guard let dir = opendir(path) else { throw MeasureError.unreadable(path) }
        closedir(dir)
        guard let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: Self.keys, options: [], errorHandler: { _, _ in true }
        ) else { throw MeasureError.unreadable(path) }

        let keySet = Set(Self.keys)
        var total = Totals()
        var seen = 0
        for case let item as URL in enumerator {
            seen += 1
            if seen % Self.checkInterval == 0 {
                onEntriesVisited?(seen)
                try Task.checkCancellation()
            }
            guard let values = try? item.resourceValues(forKeys: keySet) else { continue }
            if values.isRegularFile == true, !ignoredFileNames.isEmpty,
               ignoredFileNames.contains(item.lastPathComponent.lowercased()) { continue }
            total.add(values)
        }
        try Task.checkCancellation()
        return total.measurement
    }

    private struct Totals {
        var allocated: Int64 = 0
        var logical: Int64 = 0
        var files = 0
        var links = 0
        var directories = 0
        var newest: Date?

        mutating func add(_ values: URLResourceValues) {
            if values.isSymbolicLink == true {
                links += 1
            } else if values.isRegularFile == true {
                files += 1
                logical += Int64(values.fileSize ?? 0)
                allocated += Int64(values.totalFileAllocatedSize ?? 0)
                if let date = values.contentModificationDate, newest.map({ date > $0 }) ?? true { newest = date }
            } else if values.isDirectory == true {
                directories += 1
            }
        }

        var measurement: FolderMeasurement {
            FolderMeasurement(allocatedBytes: allocated, logicalBytes: logical, fileCount: files, linkCount: links, newestModification: newest,
                              directoryCount: directories)
        }
    }
}
