import AppKit

/// An app that is running now.
public struct RunningApp: Sendable, Equatable {
    public let bundleID: String
    public let name: String

    public init(bundleID: String, name: String) {
        self.bundleID = bundleID
        self.name = name
    }
}

/// Tells which of the given apps are running, so their findings can be held back until the user quits them.
public protocol RunningAppChecking: Sendable {
    func running(among bundleIDs: [String]) -> [RunningApp]
}

/// Reads the running apps of the logged-in user.
public struct WorkspaceRunningAppCheck: RunningAppChecking {
    public init() {}

    /// One entry per running bundle id, in the order given.
    public func running(among bundleIDs: [String]) -> [RunningApp] {
        var seen = Set<String>()
        return bundleIDs.compactMap { id in
            guard seen.insert(id).inserted,
                  let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first(where: { !$0.isTerminated })
            else { return nil }
            return RunningApp(bundleID: id, name: KnownApps.names[id] ?? app.localizedName ?? id)
        }
    }
}
