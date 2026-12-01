import Foundation

/// Full Disk Access detection. macOS gives no API for it; the TCC databases open for reading only with access.
public enum FullDiskAccess {
    public static let settingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!

    /// True when any TCC database opens for reading.
    /// The system database under `systemRoot` exists on every Mac; the per-user one is gone on macOS 27.
    public static func isGranted(home: URL, systemRoot: URL = URL(filePath: "/")) -> Bool {
        let database = "Library/Application Support/com.apple.TCC/TCC.db"
        return [systemRoot.appending(path: database), home.appending(path: database)].contains { url in
            guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
            try? handle.close()
            return true
        }
    }
}
