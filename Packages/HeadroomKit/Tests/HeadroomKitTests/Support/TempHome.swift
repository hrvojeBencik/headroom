import Foundation

/// A throwaway home directory for tests. `root` is realpath-resolved.
final class TempHome {
    let root: URL

    init() {
        let raw = FileManager.default.temporaryDirectory
            .appending(path: "headroom-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try! FileManager.default.createDirectory(at: raw, withIntermediateDirectories: true)
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let resolved = realpath(raw.path, &buffer).map { String(cString: $0) } ?? raw.path
        root = URL(filePath: resolved, directoryHint: .isDirectory)
    }

    @discardableResult
    func file(_ rel: String, bytes: Int, modified: Date? = nil) -> URL {
        let url = root.appending(path: rel)
        try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! Data(count: bytes).write(to: url)
        if let modified {
            try! FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        }
        return url
    }

    @discardableResult
    func dir(_ rel: String) -> URL {
        let url = root.appending(path: rel, directoryHint: .isDirectory)
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @discardableResult
    func link(_ rel: String, to target: URL) -> URL {
        let url = root.appending(path: rel)
        try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
        return url
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}
