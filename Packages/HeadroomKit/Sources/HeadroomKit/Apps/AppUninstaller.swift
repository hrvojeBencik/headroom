import AppKit
import Foundation

/// Moves one item to the user's Trash.
public protocol AppTrashing: Sendable {
    func trash(_ url: URL) async throws
}

/// Moves items to the Trash through Finder, which asks for an administrator password when an app belongs to another
/// user (such as an app installed by an installer package).
public struct WorkspaceTrasher: AppTrashing {
    public init() {}

    public func trash(_ url: URL) async throws {
        try await Self.recycle(url)
    }

    @MainActor private static func recycle(_ url: URL) async throws {
        _ = try await NSWorkspace.shared.recycle([url])
    }
}

/// Why an app or one of its data items was not moved to the Trash.
public enum UninstallRefusal: Error, Equatable, LocalizedError {
    case protected
    case running(String)
    case notInApplications(String)
    case notAppData(String)
    case appKept

    public var errorDescription: String? {
        switch self {
        case .protected: String(localized: "This app is part of macOS or is Headroom, and cannot be removed.")
        case .running(let name): String(localized: "Quit \(name) first.")
        case .notInApplications(let path): String(localized: "\(path) is not in an Applications folder.")
        case .notAppData(let path): String(localized: "\(path) is not data of this app.")
        case .appKept: String(localized: "Kept because the app itself was not moved to the Trash.")
        }
    }
}

/// Moves an app and the data items the user chose to the Trash, and reports each item as a clean run for History.
///
/// Every item is checked immediately before it moves: the app must be a `.app` bundle in an Applications folder (or
/// one folder below it), must not be protected or running, and each data item must be one the inventory found,
/// directly inside its `~/Library` folder.
public struct AppUninstaller: Sendable {
    public static let bundleRuleID = "apps.bundle"
    public static let dataRuleID = "apps.data"

    private let appFolders: [URL]
    private let home: URL
    private let apps: any RunningAppChecking
    private let trasher: any AppTrashing

    public init(appFolders: [URL], home: URL, apps: any RunningAppChecking, trasher: any AppTrashing) {
        self.appFolders = appFolders
        self.home = home
        self.apps = apps
        self.trasher = trasher
    }

    /// The app, if it is running now.
    public func running(_ app: InstalledApp) -> RunningApp? {
        guard let id = app.bundleID else { return nil }
        return apps.running(among: [id]).first
    }

    /// Moves the app, then the chosen data items, to the Trash. Data items are kept when the app could not be moved.
    public func uninstall(_ app: InstalledApp, data chosen: [AppDataItem], now: @Sendable () -> Date = { Date() }) async -> CleanRun {
        var run = CleanRun(startedAt: now())
        let data = chosen.filter { item in app.dataItems.contains(item) }
        let rejected = chosen.filter { item in !app.dataItems.contains(item) }

        let appResult: CleanItemResult
        let appError: String?
        do {
            try validateApp(app)
            try await trasher.trash(app.bundleURL)
            appResult = .removed
            appError = nil
            run.trashedBytes += app.appBytes
        } catch let refusal as UninstallRefusal {
            appResult = .skipped
            appError = refusal.localizedDescription
        } catch {
            appResult = .failed
            appError = error.localizedDescription
        }
        run.items.append(CleanRunItem(
            ruleId: Self.bundleRuleID, path: app.bundleURL.path(percentEncoded: false), sizeBytes: app.appBytes,
            action: .trash, result: appResult, error: appError))

        for item in data {
            let result: CleanItemResult
            let error: String?
            if appResult != .removed {
                result = .skipped
                error = UninstallRefusal.appKept.localizedDescription
            } else {
                do {
                    try validateData(item)
                    try await trasher.trash(item.url)
                    result = .removed
                    error = nil
                    run.trashedBytes += item.sizeBytes
                } catch let refusal as UninstallRefusal {
                    result = .skipped
                    error = refusal.localizedDescription
                } catch let thrown {
                    result = .failed
                    error = thrown.localizedDescription
                }
            }
            run.items.append(item.runItem(result: result, error: error))
        }
        for item in rejected {
            let error = UninstallRefusal.notAppData(item.url.path(percentEncoded: false)).localizedDescription
            run.items.append(item.runItem(result: .skipped, error: error))
        }
        run.finishedAt = now()
        return run
    }

    // MARK: Checks

    func validateApp(_ app: InstalledApp) throws(UninstallRefusal) {
        if app.protection != nil { throw .protected }
        if let running = running(app) { throw .running(running.name) }
        let given = app.bundleURL.path(percentEncoded: false)
        guard let resolved = try? PathGuard.resolve(app.bundleURL), AppInventory.isAppBundle(resolved) else {
            throw .notInApplications(given)
        }
        let parent = resolved.deletingLastPathComponent()
        let folders = appFolders.compactMap { try? PathGuard.resolve($0) }
        let inFolder = folders.contains { Self.same(parent, $0) }
        let inSubfolder = parent.pathExtension.lowercased() != "app"
            && folders.contains { Self.same(parent.deletingLastPathComponent(), $0) }
        guard inFolder || inSubfolder else { throw .notInApplications(given) }
    }

    func validateData(_ item: AppDataItem) throws(UninstallRefusal) {
        let given = item.url.path(percentEncoded: false)
        let folder = home.appending(path: "Library", directoryHint: .isDirectory)
            .appending(path: AppInventory.libraryFolder(for: item.kind), directoryHint: .isDirectory)
        guard let resolvedFolder = try? PathGuard.resolve(folder),
              let resolvedParent = try? PathGuard.resolve(item.url.deletingLastPathComponent()),
              Self.same(resolvedParent, resolvedFolder)
        else { throw .notAppData(given) }
        do {
            try PathGuard(home: home, driveZones: []).check(item.url, for: .remove, within: folder)
        } catch {
            throw .notAppData(given)
        }
    }

    private static func same(_ a: URL, _ b: URL) -> Bool {
        let left = a.standardizedFileURL.pathComponents.map { $0.precomposedStringWithCanonicalMapping.lowercased() }
        let right = b.standardizedFileURL.pathComponents.map { $0.precomposedStringWithCanonicalMapping.lowercased() }
        return left == right
    }
}

extension AppDataItem {
    func runItem(result: CleanItemResult, error: String?) -> CleanRunItem {
        CleanRunItem(
            ruleId: AppUninstaller.dataRuleID, path: url.path(percentEncoded: false), sizeBytes: sizeBytes,
            action: .trash, result: result, error: error)
    }
}
