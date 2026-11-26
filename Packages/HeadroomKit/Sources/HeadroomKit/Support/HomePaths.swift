import Foundation

public struct HomePaths: Sendable {
    public let home: URL

    public init(home: URL) {
        self.home = home
    }

    public static var current: HomePaths {
        HomePaths(home: FileManager.default.homeDirectoryForCurrentUser)
    }

    /// Replaces a leading `~` with `home`; other paths are returned unchanged.
    public func expand(_ pattern: String) -> URL {
        if pattern == "~" { return home }
        if pattern.hasPrefix("~/") {
            return home.appending(path: String(pattern.dropFirst(2)))
        }
        return URL(filePath: pattern)
    }
}
