import Foundation

/// Emptying the Trash failed; the message is the script's error output.
public struct EmptyTrashFailed: Error, Equatable {
    public let message: String
}

/// Empties the user's Trash through Finder, so Finder shows its usual progress and handles locked items.
public struct TrashEmptier: Sendable {
    private let runner: any ProcessRunning

    public init(runner: any ProcessRunning) {
        self.runner = runner
    }

    public func emptyTrash() async throws {
        let result = try await runner.run(
            "/usr/bin/osascript", ["-e", "tell application \"Finder\" to empty the trash"], timeout: .commandTimeout)
        guard result.exitCode == 0 else {
            let stderr = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw EmptyTrashFailed(message: stderr.isEmpty ? "Exited with code \(result.exitCode)" : stderr)
        }
    }
}
