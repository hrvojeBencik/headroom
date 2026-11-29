import Foundation

/// Copies a folder to a destination that does not exist yet, creating it.
public protocol FolderCopying: Sendable {
    func copy(from: URL, to: URL) async throws
}

public enum FolderCopyError: Error, Equatable {
    case failed(exitCode: Int32, stderr: String)
}

/// Copies with `ditto`, which keeps metadata, permissions, extended attributes, ACLs and links.
public struct DittoCopier: FolderCopying {
    /// A large folder on a slow drive can take hours; the copy is cancelled through the task, not the clock.
    static let timeout: Duration = .seconds(86_400)

    private let runner: any ProcessRunning

    public init(runner: any ProcessRunning) { self.runner = runner }

    public func copy(from source: URL, to destination: URL) async throws {
        let result = try await runner.run(
            "/usr/bin/ditto", [source.path(percentEncoded: false), destination.path(percentEncoded: false)], timeout: Self.timeout)
        guard result.exitCode == 0 else { throw FolderCopyError.failed(exitCode: result.exitCode, stderr: result.stderr) }
    }
}
