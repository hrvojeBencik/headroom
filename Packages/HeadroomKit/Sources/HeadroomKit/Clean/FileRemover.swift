import Foundation

/// Removes one path. Callers pass a path `PathGuard` has just approved.
public protocol FileRemoving: Sendable {
    func trash(_ url: URL) throws
    func delete(_ url: URL) throws
}

public struct FileManagerRemover: FileRemoving {
    public init() {}

    /// Moves the item to the user's Trash.
    public func trash(_ url: URL) throws {
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }

    /// Deletes the item permanently. Links, at the top or inside a folder, are removed as links and never followed.
    public func delete(_ url: URL) throws {
        try FileManager.default.removeItem(at: url)
    }
}
