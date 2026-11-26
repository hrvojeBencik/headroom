import Darwin
import Foundation

public enum GuardOperation: Sendable { case remove, copy, rename, link }

/// Why `PathGuard` refused a path. The payload is the resolved path, or the given path when it did not resolve.
public enum GuardRefusal: Error, Equatable {
    case protectedPath(String), gitFolder(String), outsideLocation(String), outsideAllowedZone(String), unresolvable(String)
}

/// A folder outside the home folder where Headroom may act.
public struct DriveZone: Sendable, Equatable {
    public enum Kind: Sendable {
        /// `<drive>/Headroom`: every operation strictly inside it.
        case headroomFolder
        /// A relocation's destination folder: every operation on it and inside it.
        case relocationDestination
        /// A project root on a drive: `.remove` strictly inside it.
        case projectRoot
    }

    public let root: URL
    public let kind: Kind

    public init(root: URL, kind: Kind) {
        self.root = root
        self.kind = kind
    }
}

/// Checks every removal, copy, rename and link creation immediately before it runs.
///
/// Paths are resolved with `realpath(3)` and compared by component, case-insensitively, never by string prefix.
public struct PathGuard: Sendable {
    private struct Zone: Sendable {
        let root: [String]
        let kind: DriveZone.Kind
    }

    private static let protectedNames = ["Library", "Documents", "Desktop", "Downloads", "Pictures", "Movies", "Music"]
    /// Same bound as the kernel's MAXSYMLINKS.
    private static let maxHops = 32

    private let home: [String]
    private let protected: [[String]]
    private let zones: [Zone]

    public init(home: URL, driveZones: [DriveZone]) {
        let home = Self.resolvedComponents(home)
        self.home = home
        var protected: [[String]] = [[], home]
        for name in Self.protectedNames {
            let lexical = home + [name]
            protected.append(lexical)
            let resolved = Self.resolvedComponents(URL(filePath: "/" + lexical.joined(separator: "/")))
            if !Self.same(resolved, lexical) { protected.append(resolved) }
        }
        self.protected = protected
        // Valid zones are on a drive. A zone that does not resolve, that overlaps home (home, inside it, or one
        // of its ancestors such as `/`) is ignored.
        self.zones = driveZones.compactMap { zone in
            guard let root = try? Self.resolve(zone.root) else { return nil }
            let components = Self.components(root.path(percentEncoded: false))
            if Self.isInside(home, components, allowEqual: true) || Self.isInside(components, home, allowEqual: true) {
                return nil
            }
            return Zone(root: components, kind: zone.kind)
        }
    }

    // MARK: Check

    @discardableResult
    public func check(_ url: URL, for operation: GuardOperation, within location: URL?) throws(GuardRefusal) -> URL {
        // 1. The path must resolve.
        let resolved = try Self.resolve(url)
        let path = resolved.path(percentEncoded: false)
        let components = Self.components(path)

        // 2. No `.git` component, before or after resolution.
        let given = Self.components(url.path(percentEncoded: false))
        if (given + components).contains(where: { Self.same($0, ".git") }) {
            throw .gitFolder(path)
        }

        // 3. Never a protected path, for any operation.
        if protected.contains(where: { Self.same($0, components) }) {
            throw .protectedPath(path)
        }

        // Ruling 7: a given location must be valid, and the path must equal or sit inside it, wherever it is.
        if let location {
            let locationComponents = try validLocation(location)
            guard Self.isInside(components, locationComponents, allowEqual: true) else { throw .outsideLocation(path) }
        }

        if Self.isInside(components, home, allowEqual: true) {
            // 4. Inside home, removal needs a location (checked above). 5. Other operations are allowed.
            guard operation != .remove || location != nil else { throw .outsideLocation(path) }
            return resolved
        }

        // 6. Outside home, the path must sit inside a zone that allows the operation.
        if zones.contains(where: { Self.allows($0, components, operation) }) { return resolved }
        throw .outsideAllowedZone(path)
    }

    /// A location is strictly inside home, or inside a zone. It is never protected and never contains home.
    private func validLocation(_ location: URL) throws(GuardRefusal) -> [String] {
        let resolved = try Self.resolve(location).path(percentEncoded: false)
        let components = Self.components(resolved)
        if protected.contains(where: { Self.same($0, components) }) || Self.isInside(home, components, allowEqual: true) {
            throw .protectedPath(resolved)
        }
        if Self.isInside(components, home, allowEqual: false) { return components }
        guard zones.contains(where: { Self.isInside(components, $0.root, allowEqual: true) }) else {
            throw .outsideAllowedZone(resolved)
        }
        return components
    }

    private static func allows(_ zone: Zone, _ components: [String], _ operation: GuardOperation) -> Bool {
        switch zone.kind {
        case .relocationDestination:
            return isInside(components, zone.root, allowEqual: true)
        case .headroomFolder:
            return isInside(components, zone.root, allowEqual: false)
        case .projectRoot:
            return operation == .remove && isInside(components, zone.root, allowEqual: false)
        }
    }

    // MARK: Resolve

    /// Resolves `url` with `realpath(3)`. When the path does not exist, the nearest existing ancestor is resolved
    /// and the remaining components are appended, with `.` dropped and `..` popping a component. A dangling link
    /// with more components after it is followed to its target. A dangling link that is the final component
    /// resolves to the link itself (its resolved parent plus its name), so a stale link can be rewritten; with a
    /// trailing `/` it is followed like any other.
    public static func resolve(_ url: URL) throws(GuardRefusal) -> URL {
        let path = url.path(percentEncoded: false)
        guard url.isFileURL, path.hasPrefix("/"), !path.contains("\0") else { throw .unresolvable(path) }
        return URL(filePath: try resolvePath(path, hops: 0, given: path))
    }

    private static func resolvePath(_ path: String, hops: Int, given: String) throws(GuardRefusal) -> String {
        guard hops <= maxHops else { throw .unresolvable(given) }
        let parts = components(path)

        // Find the longest prefix that realpath(3) resolves.
        var base = "/"
        var rest = parts[...]
        for end in stride(from: parts.count, to: 0, by: -1) {
            let prefix = "/" + parts[..<end].joined(separator: "/")
            switch realPath(prefix) {
            case .success(let real):
                base = real
                rest = parts[end...]
            case .failure(let code) where code == ENOENT || code == ENOTDIR:
                switch linkTarget(prefix) {
                case .some(.some(let target)):
                    let parent = "/" + parts[..<(end - 1)].joined(separator: "/")
                    if end == parts.count && !given.hasSuffix("/") {
                        // The final component is a dangling link: the path is the link itself.
                        guard case .success(let realParent) = realPath(parent) else { throw .unresolvable(given) }
                        return "/" + (components(realParent) + [parts[end - 1]]).joined(separator: "/")
                    }
                    // A dangling link with components after it: continue from its target.
                    let start = target.hasPrefix("/") ? target : parent + "/" + target
                    let next = ([start] + parts[end...]).joined(separator: "/")
                    return try resolvePath(next, hops: hops + 1, given: given)
                case .some(.none):
                    continue // Does not exist; try the parent.
                case .none:
                    throw .unresolvable(given)
                }
            case .failure:
                throw .unresolvable(given)
            }
            break
        }

        // Nothing after the existing ancestor exists, so it is appended lexically. A `..` can lead back into
        // existing folders, where a link may follow, so the normalised path is resolved again.
        var result = components(base)
        var popped = false
        for part in rest {
            switch part {
            case ".": continue
            case "..":
                popped = true
                _ = result.popLast()
            default:
                result.append(part)
            }
        }
        let joined = "/" + result.joined(separator: "/")
        return popped ? try resolvePath(joined, hops: hops + 1, given: given) : joined
    }

    private enum RealPath { case success(String), failure(Int32) }

    private static func realPath(_ path: String) -> RealPath {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard let real = realpath(path, &buffer) else { return .failure(errno) }
        return .success(String(cString: real))
    }

    /// `.some(target)` for a link, `.some(nil)` when nothing is there, `nil` when it cannot be told.
    private static func linkTarget(_ path: String) -> String?? {
        var info = stat()
        guard lstat(path, &info) == 0 else {
            return errno == ENOENT || errno == ENOTDIR ? .some(nil) : nil
        }
        guard info.st_mode & S_IFMT == S_IFLNK else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        let length = readlink(path, &buffer, buffer.count - 1)
        guard length > 0 else { return nil }
        let bytes = buffer[..<length].map { UInt8(bitPattern: $0) }
        return .some(String(decoding: bytes, as: UTF8.self))
    }

    // MARK: Components

    private static func resolvedComponents(_ url: URL) -> [String] {
        let resolved = (try? resolve(url)) ?? url.standardizedFileURL
        return components(resolved.path(percentEncoded: false))
    }

    private static func components(_ path: String) -> [String] {
        path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    }

    /// Canonically equivalent (NFC equals NFD) and equal after simple lowercasing; no full case folding, so ß ≠ SS.
    private static func same(_ a: String, _ b: String) -> Bool {
        a.precomposedStringWithCanonicalMapping.lowercased() == b.precomposedStringWithCanonicalMapping.lowercased()
    }

    private static func same(_ a: [String], _ b: [String]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { same($0, $1) }
    }

    private static func isInside(_ path: [String], _ root: [String], allowEqual: Bool) -> Bool {
        guard allowEqual ? path.count >= root.count : path.count > root.count else { return false }
        return zip(path, root).allSatisfy { same($0, $1) }
    }
}
