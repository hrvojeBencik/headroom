import Foundation

/// Full Disk Access detection. macOS gives no API for it; reading the TCC database succeeds only with access.
public enum FullDiskAccess {
    public static let settingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!

    /// True when `<home>/Library/Application Support/com.apple.TCC/TCC.db` opens for reading.
    public static func isGranted(home: URL) -> Bool {
        let url = home.appending(path: "Library/Application Support/com.apple.TCC/TCC.db")
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        try? handle.close()
        return true
    }
}
