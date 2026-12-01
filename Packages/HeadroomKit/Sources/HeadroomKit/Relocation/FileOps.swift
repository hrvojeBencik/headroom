import Darwin
import Foundation

/// File-system steps of a relocation, shared with `RelocationHealthChecker`. Paths carry no trailing slash, so the
/// guard treats a final link as the link itself only when it dangles; a final link that resolves is checked at its
/// target.
enum Files {
    enum Kind { case missing, directory, link, other }

    /// What is at `url`; with `followingLinks`, what a link leads to. An error other than "not there" counts as present.
    static func kind(_ url: URL, followingLinks: Bool = false) -> Kind {
        var info = stat()
        let path = url.path(percentEncoded: false)
        guard (followingLinks ? stat(path, &info) : lstat(path, &info)) == 0 else {
            return errno == ENOENT || errno == ENOTDIR ? .missing : .other
        }
        switch info.st_mode & S_IFMT {
        case S_IFDIR: return .directory
        case S_IFLNK: return .link
        default: return .other
        }
    }

    /// The path as given, without empty or "." components and without a trailing "/". Never `standardizedFileURL`,
    /// which rewrites `/private/var` to `/var` and so would act on a different spelling than the one checked.
    static func plain(_ url: URL) -> URL {
        let parts = url.path(percentEncoded: false).split(separator: "/", omittingEmptySubsequences: true).filter { $0 != "." }
        return URL(filePath: "/" + parts.joined(separator: "/"), directoryHint: .notDirectory)
    }

    /// A source as `plain`, with its last component spelled as on disk, so `~/projects` names the backup, the
    /// destination and the link `Projects` as Finder shows it.
    static func source(_ url: URL) -> URL {
        let given = plain(url)
        guard kind(given) != .missing, let name = try? given.resourceValues(forKeys: [.nameKey]).name,
              name.precomposedStringWithCanonicalMapping.lowercased()
                == given.lastPathComponent.precomposedStringWithCanonicalMapping.lowercased()
        else { return given }
        return plain(given.deletingLastPathComponent().appending(path: name, directoryHint: .notDirectory))
    }

    static func destination(_ mount: URL, _ relative: String) -> URL {
        plain(mount.appending(path: relative, directoryHint: .notDirectory))
    }

    /// `<parent>/.<name>.headroom-deleting`: a backup being deleted, which no record points to.
    static func tombstoneURL(for source: URL) -> URL {
        plain(source.deletingLastPathComponent().appending(path: "." + source.lastPathComponent + ".headroom-deleting",
                                                           directoryHint: .notDirectory))
    }

    /// `<parent>/.<name>.headroom-repair-tombstone`: a folder Repair merged into the drive copy and is removing.
    static func repairTombstoneURL(for source: URL) -> URL {
        plain(source.deletingLastPathComponent().appending(path: "." + source.lastPathComponent + ".headroom-repair-tombstone",
                                                           directoryHint: .notDirectory))
    }

    /// `<source>.headroom-restore`: the copy Restore builds next to the source.
    static func restoreCopyURL(for source: URL) -> URL {
        plain(URL(filePath: source.path(percentEncoded: false) + ".headroom-restore"))
    }

    /// The drive's mount path when it is mounted, outside home and not an ancestor of home.
    static func connectedMount(_ drive: Drive, home: URL) -> URL? {
        guard let mount = drive.mountPath.map(plain), kind(mount) == .directory else { return nil }
        let m = comparable(mount), h = comparable(home)
        guard !m.isEmpty, !isInside(m, h), !isInside(h, m) else { return nil }
        return mount
    }

    /// Where the link at `url` points, as an absolute plain URL; nil when `url` is not a link.
    static func linkTarget(_ url: URL) -> URL? {
        guard kind(url) == .link,
              let target = try? FileManager.default.destinationOfSymbolicLink(atPath: url.path(percentEncoded: false))
        else { return nil }
        return plain(target.hasPrefix("/") ? URL(filePath: target)
                                           : url.deletingLastPathComponent().appending(path: target, directoryHint: .notDirectory))
    }

    /// `link` is a link whose target is `dest`, compared as the guard compares paths.
    static func linksTo(_ link: URL, _ dest: URL) -> Bool {
        linkTarget(link).map { comparable($0) == comparable(dest) } ?? false
    }

    /// The size of the item itself (links not followed).
    static func size(_ url: URL) -> Int64? {
        var info = stat()
        guard lstat(url.path(percentEncoded: false), &info) == 0 else { return nil }
        return info.st_size
    }

    /// The modification time of the item itself (links not followed), in whole seconds since 1970.
    static func modifiedSeconds(_ url: URL) -> Int? {
        var info = stat()
        guard lstat(url.path(percentEncoded: false), &info) == 0 else { return nil }
        return info.st_mtimespec.tv_sec
    }

    /// `<parent>/.<name>.headroom-backup`.
    static func backupURL(for source: URL) -> URL {
        plain(source.deletingLastPathComponent().appending(path: "." + source.lastPathComponent + ".headroom-backup",
                                                           directoryHint: .notDirectory))
    }

    static func createHeadroomFolder(in mount: URL) throws {
        let folder = mount.appending(path: "Headroom", directoryHint: .notDirectory)
        if kind(folder) == .missing { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false) }
    }

    /// Creates `url` as a new folder only this process can enter, creating missing parents first. Never adopts what
    /// is already there: anything at `url` (a folder, a file or a link) throws `RelocationFailure.destinationExists`,
    /// so a later discard only ever removes a folder Headroom created.
    static func createExclusiveDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard mkdir(url.path(percentEncoded: false), 0o700) == 0 else {
            let code = errno
            if code == EEXIST { throw RelocationFailure.destinationExists }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }

    /// Renames atomically, refusing to replace anything at `to`.
    static func rename(_ from: URL, to: URL) throws {
        guard renamex_np(from.path(percentEncoded: false), to.path(percentEncoded: false), UInt32(RENAME_EXCL)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    /// Renames atomically, replacing a file at `to`.
    static func replace(_ from: URL, to: URL) throws {
        guard Darwin.rename(from.path(percentEncoded: false), to.path(percentEncoded: false)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    static func createLink(_ link: URL, _ target: URL) throws {
        try FileManager.default.createSymbolicLink(atPath: link.path(percentEncoded: false),
                                                   withDestinationPath: target.path(percentEncoded: false))
    }

    /// Removes the link itself, never what it leads to.
    static func removeLink(_ url: URL) throws {
        guard kind(url) == .link else { throw RelocatorError.sourceNotLink }
        guard unlink(url.path(percentEncoded: false)) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    /// Removes `url` through the guard, with the location set to `url` itself. Nothing there is not an error.
    static func removeIfPresent(_ url: URL, guard pathGuard: PathGuard) throws {
        guard kind(url) != .missing else { return }
        try pathGuard.check(url, for: .remove, within: url)
        try FileManager.default.removeItem(at: url)
    }

    /// Resolved path components, canonically composed and lowercased, as the guard compares them.
    static func comparable(_ url: URL) -> [String] {
        ((try? PathGuard.resolve(url)) ?? url.standardizedFileURL).path(percentEncoded: false)
            .split(separator: "/", omittingEmptySubsequences: true)
            .map { $0.precomposedStringWithCanonicalMapping.lowercased() }
    }

    /// `path` equals `root` or sits inside it.
    static func isInside(_ path: [String], _ root: [String]) -> Bool {
        path.count >= root.count && zip(path, root).allSatisfy(==)
    }
}

/// Names of the working folders Headroom creates beside user folders and inside drive copies (Ruling 24): the
/// relocation backup, the backup being deleted, the repair tombstone, the restore copy and repair's temporary names.
/// Scanning never offers them for cleaning; they belong to a relocation.
enum HeadroomArtifacts {
    static let patterns = [".*.headroom-backup", ".*.headroom-deleting", ".*.headroom-repair-tombstone",
                           "*.headroom-restore", ".*.headroom-repair-*"]

    /// `name` (one path component) matches one of `patterns`.
    static func isHeadroomArtifact(name: String) -> Bool {
        patterns.contains { fnmatch($0, name, 0) == 0 }
    }
}
