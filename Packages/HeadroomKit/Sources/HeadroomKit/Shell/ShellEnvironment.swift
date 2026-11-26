import Foundation

/// The executable search path used for every external command.
/// GUI apps start with a minimal `PATH`, so the login shell's `PATH` is read once
/// and extended with the directories developer tools commonly install into.
public struct ShellEnvironment: Sendable, Equatable {
    public let searchPath: [String]

    public static let fallbackPath = "/usr/bin:/bin:/usr/sbin:/sbin"

    public init(searchPath: [String]) {
        self.searchPath = searchPath
    }

    public static func merged(loginPath: String?, home: URL) -> ShellEnvironment {
        let base = (loginPath?.isEmpty == false) ? loginPath! : fallbackPath
        var entries = base.split(separator: ":", omittingEmptySubsequences: true).map(String.init)
        let paths = HomePaths(home: home)
        let extras = [
            "/usr/local/go/bin",
            paths.expand("~/.docker/bin").path,
            paths.expand("~/Library/pnpm").path,
            "/opt/homebrew/bin",
            "/usr/local/bin",
        ]
        for extra in extras where !entries.contains(extra) {
            entries.append(extra)
        }
        return ShellEnvironment(searchPath: entries)
    }

    /// Reads the login shell's `PATH` (5 s timeout) and merges it; falls back on any failure.
    public static func load(home: URL) async -> ShellEnvironment {
        let bootstrap = ShellEnvironment(searchPath: fallbackPath.split(separator: ":").map(String.init))
        let result = try? await ProcessRunner(environment: bootstrap).run(
            "/bin/zsh", ["-l", "-c", "printf %s \"$PATH\""], timeout: .seconds(5)
        )
        var loginPath: String?
        if let result, result.exitCode == 0 {
            // Login shells may print banners first; PATH is the last line.
            loginPath = result.stdout.split(whereSeparator: \.isNewline).last.map(String.init)
        }
        return merged(loginPath: loginPath, home: home)
    }

    /// Resolves a bare command name to an executable file, or nil.
    public func resolve(_ executable: String) -> URL? {
        for directory in searchPath {
            let candidate = URL(filePath: directory, directoryHint: .isDirectory).appending(path: executable)
            if FileManager.default.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }

    public var pathVariable: String {
        searchPath.joined(separator: ":")
    }
}

public extension Duration {
    /// Maximum time any single external command may run.
    static let commandTimeout: Duration = .seconds(600)
}
