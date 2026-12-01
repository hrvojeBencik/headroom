import Foundation

public struct AppSettings: Codable, Sendable, Equatable {
    public var projectRoots: [String]
    public var staleDays: Int
    public var lowSpaceThresholdGB: Int
    public var launchAtLogin: Bool
    public var onboardingDone: Bool
    public var lastScanAt: Date?
    public var lastScanReclaimableBytes: Int64?

    public static let staleDaysRange = 7...365
    public static let lowSpaceRange = 5...200

    private static let candidateRoots = [
        "Projects", "Developer", "Documents/Projects", "code", "dev", "src", "workspace",
    ]

    public init(
        projectRoots: [String], staleDays: Int = 30, lowSpaceThresholdGB: Int = 20, launchAtLogin: Bool = false,
        onboardingDone: Bool = false, lastScanAt: Date? = nil, lastScanReclaimableBytes: Int64? = nil
    ) {
        self.projectRoots = projectRoots; self.staleDays = staleDays; self.lowSpaceThresholdGB = lowSpaceThresholdGB
        self.launchAtLogin = launchAtLogin; self.onboardingDone = onboardingDone
        self.lastScanAt = lastScanAt; self.lastScanReclaimableBytes = lastScanReclaimableBytes
    }

    /// The spec's default roots that exist as directories under `home`, written as "~/…".
    public static func defaults(home: URL) -> AppSettings {
        let roots = candidateRoots.filter { rel in
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: home.appending(path: rel).path, isDirectory: &isDir) && isDir.boolValue
        }.map { "~/" + $0 }
        return AppSettings(projectRoots: roots)
    }

    func clamped() -> AppSettings {
        var s = self
        s.staleDays = min(max(staleDays, Self.staleDaysRange.lowerBound), Self.staleDaysRange.upperBound)
        s.lowSpaceThresholdGB = min(max(lowSpaceThresholdGB, Self.lowSpaceRange.lowerBound), Self.lowSpaceRange.upperBound)
        return s
    }
}
