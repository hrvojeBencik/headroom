import Foundation

/// A folder or file in `~/Library` that belongs to an installed app, such as its caches or preferences.
public struct AppDataItem: Sendable, Equatable, Hashable, Identifiable {
    public enum Kind: String, Sendable, CaseIterable {
        case applicationSupport, caches, preferences, containers, savedState, httpStorage, webKit, logs, scripts
    }

    public var id: URL { url }
    public let url: URL
    public let kind: Kind
    public let sizeBytes: Int64

    public init(url: URL, kind: Kind, sizeBytes: Int64) {
        self.url = url
        self.kind = kind
        self.sizeBytes = sizeBytes
    }
}

/// Why an app cannot be moved to the Trash from Headroom.
public enum AppProtection: String, Sendable, Equatable {
    /// Part of macOS, protected by System Integrity Protection.
    case system
    /// Headroom itself.
    case headroom
}

/// An app bundle found in an Applications folder, with the space it and its data take.
public struct InstalledApp: Sendable, Equatable, Identifiable {
    public var id: URL { bundleURL }
    public let bundleURL: URL
    public let name: String
    public let bundleID: String?
    public let version: String?
    /// Space the `.app` bundle takes on disk.
    public let appBytes: Int64
    public let dataItems: [AppDataItem]
    public let lastUsed: Date?
    public let protection: AppProtection?

    public init(
        bundleURL: URL, name: String, bundleID: String?, version: String?, appBytes: Int64,
        dataItems: [AppDataItem], lastUsed: Date?, protection: AppProtection?
    ) {
        self.bundleURL = bundleURL; self.name = name; self.bundleID = bundleID; self.version = version
        self.appBytes = appBytes; self.dataItems = dataItems; self.lastUsed = lastUsed; self.protection = protection
    }

    public var dataBytes: Int64 { dataItems.reduce(0) { $0 + $1.sizeBytes } }
    public var totalBytes: Int64 { appBytes + dataBytes }
    public var canUninstall: Bool { protection == nil }
}
