import Darwin
import Foundation
#if canImport(CoreServices)
import CoreServices
#endif

/// Finds the apps in the Applications folders and measures each app and the data it keeps in `~/Library`.
///
/// Only `.app` bundles directly in an Applications folder, or one folder below it (such as `/Applications/Utilities`),
/// are listed. Data is matched by exact name in a fixed set of `~/Library` folders, never by a partial match.
public struct AppInventory: Sendable {
    /// `/Applications` and `~/Applications`.
    public static func defaultAppFolders(home: URL) -> [URL] {
        [URL(filePath: "/Applications", directoryHint: .isDirectory),
         home.appending(path: "Applications", directoryHint: .isDirectory)]
    }

    /// The `~/Library` folder each kind of data lives in.
    public static func libraryFolder(for kind: AppDataItem.Kind) -> String {
        switch kind {
        case .applicationSupport: "Application Support"
        case .caches: "Caches"
        case .preferences: "Preferences"
        case .containers: "Containers"
        case .savedState: "Saved Application State"
        case .httpStorage: "HTTPStorages"
        case .webKit: "WebKit"
        case .logs: "Logs"
        case .scripts: "Application Scripts"
        }
    }

    /// Names that are never taken as an app's data folder, even when an app has that name, because other apps share them.
    static let sharedNames: Set<String> = [
        "apple", "com.apple", "google", "microsoft", "adobe", "mozilla", "jetbrains", "crashreporter", "diagnosticreports",
        "headroom", "cloudkit", "familycircle", "homebrew", "yarn", "cocoapods", "pip", "default", "app", "application",
    ]

    /// SIP-protected files carry `SF_RESTRICTED` in `st_flags`.
    static let restrictedFlag: UInt32 = 0x0008_0000
    /// Bundle ids that are always treated as part of macOS.
    static let systemBundleIDs: Set<String> = ["com.apple.Safari", "com.apple.finder"]

    private let appFolders: [URL]
    private let home: URL
    private let sizes: SizeCalculator
    private let selfBundleID: String?
    private let readLastUsed: Bool

    public init(appFolders: [URL], home: URL, sizes: SizeCalculator = SizeCalculator(), selfBundleID: String?,
                readLastUsed: Bool = true) {
        self.appFolders = appFolders
        self.home = home
        self.sizes = sizes
        self.selfBundleID = selfBundleID
        self.readLastUsed = readLastUsed
    }

    /// Every app found, largest total first. `progress` is called with (measured, total) as apps finish.
    public func scan(progress: (@Sendable (Int, Int) -> Void)? = nil) async -> [InstalledApp] {
        let bundles = findBundles()
        progress?(0, bundles.count)
        var apps: [InstalledApp] = []
        await withTaskGroup(of: InstalledApp?.self) { group in
            // A few at a time: measuring is disk bound, and many walks at once only compete.
            var pending = bundles.makeIterator()
            for _ in 0..<4 {
                guard let url = pending.next() else { break }
                group.addTask { await self.inspect(url) }
            }
            var done = 0
            for await app in group {
                done += 1
                if let app { apps.append(app) }
                progress?(done, bundles.count)
                guard !Task.isCancelled, let url = pending.next() else { continue }
                group.addTask { await self.inspect(url) }
            }
        }
        return apps.sorted { $0.totalBytes != $1.totalBytes ? $0.totalBytes > $1.totalBytes : $0.name < $1.name }
    }

    // MARK: Finding bundles

    /// `.app` bundles in the Applications folders and one folder below, resolved, without duplicates.
    func findBundles() -> [URL] {
        var seen = Set<String>()
        var result: [URL] = []
        func add(_ url: URL) {
            guard let resolved = try? PathGuard.resolve(url) else { return }
            if seen.insert(resolved.path(percentEncoded: false).lowercased()).inserted { result.append(resolved) }
        }
        for folder in appFolders {
            for entry in Self.children(of: folder) {
                if Self.isAppBundle(entry) {
                    add(entry)
                } else if Self.isPlainFolder(entry) {
                    for inner in Self.children(of: entry) where Self.isAppBundle(inner) { add(inner) }
                }
            }
        }
        return result
    }

    static func children(of folder: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]
        )) ?? []
    }

    static func isAppBundle(_ url: URL) -> Bool {
        guard url.pathExtension.lowercased() == "app" else { return false }
        var info = stat()
        return lstat(url.path(percentEncoded: false), &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    private static func isPlainFolder(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path(percentEncoded: false), &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    // MARK: One app

    func inspect(_ bundle: URL) async -> InstalledApp? {
        let plist = Self.infoPlist(bundle)
        let fileName = bundle.deletingPathExtension().lastPathComponent
        let bundleID = (plist["CFBundleIdentifier"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let bundleName = plist["CFBundleName"] as? String
        let version = plist["CFBundleShortVersionString"] as? String
        guard let measurement = try? await sizes.measure(bundle) else { return nil }
        var items: [AppDataItem] = []
        for (url, kind) in dataCandidates(bundleID: bundleID, names: [fileName, bundleName].compactMap { $0 }) {
            guard let size = try? await sizes.measure(url) else { continue }
            items.append(AppDataItem(url: url, kind: kind, sizeBytes: size.allocatedBytes))
        }
        return InstalledApp(
            bundleURL: bundle, name: fileName, bundleID: bundleID, version: version,
            appBytes: measurement.allocatedBytes, dataItems: items,
            lastUsed: readLastUsed ? Self.lastUsed(bundle) : nil, protection: protection(bundle, bundleID: bundleID))
    }

    func protection(_ bundle: URL, bundleID: String?) -> AppProtection? {
        if let bundleID, let selfBundleID, bundleID == selfBundleID { return .headroom }
        if let bundleID, Self.systemBundleIDs.contains(bundleID) { return .system }
        var info = stat()
        if lstat(bundle.path(percentEncoded: false), &info) == 0, info.st_flags & Self.restrictedFlag != 0 { return .system }
        return nil
    }

    /// The `~/Library` items that exist for this app, each once.
    func dataCandidates(bundleID: String?, names: [String]) -> [(URL, AppDataItem.Kind)] {
        let library = home.appending(path: "Library", directoryHint: .isDirectory)
        let usableNames = Self.unique(names.filter { Self.isUsableName($0) })
        var result: [(URL, AppDataItem.Kind)] = []
        var seen = Set<String>()
        for kind in AppDataItem.Kind.allCases {
            let folder = library.appending(path: Self.libraryFolder(for: kind), directoryHint: .isDirectory)
            for entry in Self.entryNames(kind: kind, bundleID: bundleID, names: usableNames) {
                let url = folder.appending(path: entry)
                var info = stat()
                guard lstat(url.path(percentEncoded: false), &info) == 0 else { continue }
                if seen.insert(url.path(percentEncoded: false).lowercased()).inserted { result.append((url, kind)) }
            }
        }
        return result
    }

    /// The names to look for in a kind's folder. Bundle ids are used everywhere; app names only where apps commonly
    /// name their folder after themselves.
    static func entryNames(kind: AppDataItem.Kind, bundleID: String?, names: [String]) -> [String] {
        let id = bundleID.flatMap { isUsableBundleID($0) ? $0 : nil }
        switch kind {
        case .applicationSupport, .caches: return unique([id].compactMap { $0 } + names)
        case .logs: return names
        case .preferences: return [id.map { "\($0).plist" }].compactMap { $0 }
        case .savedState: return [id.map { "\($0).savedState" }].compactMap { $0 }
        case .httpStorage: return [id, id.map { "\($0).binarycookies" }].compactMap { $0 }
        case .containers, .webKit, .scripts: return [id].compactMap { $0 }
        }
    }

    /// A name that is safe to match as a single folder name: not empty, no path separators, not shared.
    static func isUsableName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 3, !trimmed.contains("/"), !trimmed.hasPrefix("."), trimmed != ".." else { return false }
        return !sharedNames.contains(trimmed.lowercased())
    }

    /// A reverse-DNS id with at least two dots-separated parts, and not a bare vendor prefix.
    static func isUsableBundleID(_ id: String) -> Bool {
        guard isUsableName(id), !id.contains(" ") else { return false }
        return id.split(separator: ".").count >= 2
    }

    private static func unique(_ names: [String]) -> [String] {
        var seen = Set<String>()
        return names.filter { seen.insert($0.lowercased()).inserted }
    }

    static func infoPlist(_ bundle: URL) -> [String: Any] {
        let url = bundle.appending(path: "Contents/Info.plist")
        guard let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return [:] }
        return plist
    }

    static func lastUsed(_ bundle: URL) -> Date? {
        #if canImport(CoreServices)
        guard let item = MDItemCreateWithURL(nil, bundle as CFURL) else { return nil }
        return MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
        #else
        return nil
        #endif
    }
}
