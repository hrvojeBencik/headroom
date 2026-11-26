import Foundation

public enum AppDirectories {
    public static func applicationSupport(home: URL) -> URL {
        home.appending(path: "Library/Application Support/Headroom", directoryHint: .isDirectory)
    }
}
