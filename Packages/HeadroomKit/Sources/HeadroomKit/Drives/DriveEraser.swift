import Foundation

/// Why an erase was refused before any command ran.
public enum EraseRefusal: Error, Equatable {
    case startupDisk, internalDisk, holdsRelocations(Int), invalidName, invalidDisk
}

/// The erase command ran and failed; the message is its error output, or "Cancelled".
public enum EraseError: Error, Equatable {
    case failed(String)
}

public enum EjectError: Error, Equatable {
    case busy(process: String?), failed(String)
}

/// Erases a whole external physical disk as APFS (GUID partition scheme), and ejects drives.
/// Both act on `Drive.physicalDiskBsdName`, never on a volume or container.
public struct DriveEraser: Sendable {
    private static let diskutil = "/usr/sbin/diskutil"
    private static let osascript = "/usr/bin/osascript"
    private static let ejectTimeout: Duration = .seconds(60)

    private let runner: any ProcessRunning

    public init(runner: any ProcessRunning) {
        self.runner = runner
    }

    /// 1 to 255 characters, no `/` and no `:`.
    public static func isValidName(_ name: String) -> Bool {
        (1...255).contains(name.count) && !name.contains("/") && !name.contains(":")
    }

    public static func eraseArguments(name: String, physicalDisk: String) -> [String] {
        ["eraseDisk", "APFS", name, "GPT", physicalDisk]
    }

    /// AppleScript that reruns the erase with administrator privileges.
    /// The shell text is fixed; only the name is user text, passed as an AppleScript string
    /// literal through `quoted form of`, so the shell sees it as one single-quoted word.
    public static func adminScript(name: String, physicalDisk: String) -> String {
        precondition(physicalDisk.wholeMatch(of: /disk[0-9]+/) != nil)
        let escaped = name
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "do shell script \"\(diskutil) eraseDisk APFS \" & quoted form of \"\(escaped)\" & \" GPT \(physicalDisk)\" with administrator privileges"
    }

    /// Refuses in order: startup disk, internal disk, drive holding relocations, invalid name, invalid disk.
    /// Then erases as the user, and reruns through the administrator prompt on a permission error.
    public func erase(_ drive: Drive, newName: String, relocationCount: Int, isInternal: Bool, isStartup: Bool) async throws {
        if isStartup { throw EraseRefusal.startupDisk }
        if isInternal { throw EraseRefusal.internalDisk }
        if relocationCount > 0 { throw EraseRefusal.holdsRelocations(relocationCount) }
        guard Self.isValidName(newName) else { throw EraseRefusal.invalidName }
        let disk = drive.physicalDiskBsdName
        guard Self.isPhysicalDisk(disk) else { throw EraseRefusal.invalidDisk }

        let result = try await runner.run(Self.diskutil, Self.eraseArguments(name: newName, physicalDisk: disk),
                                          timeout: .commandTimeout)
        if result.exitCode == 0 { return }
        guard Self.isPermissionError(result) else { throw EraseError.failed(Self.message(result)) }

        let admin = try await runner.run(Self.osascript, ["-e", Self.adminScript(name: newName, physicalDisk: disk)],
                                         timeout: .commandTimeout)
        if admin.exitCode == 0 { return }
        if (admin.stderr + admin.stdout).contains("(-128)") { throw EraseError.failed("Cancelled") }
        throw EraseError.failed(Self.message(admin))
    }

    public func eject(_ drive: Drive) async throws(EjectError) {
        let disk = drive.physicalDiskBsdName
        guard Self.isPhysicalDisk(disk) else { throw .failed("Not a physical disk: \(disk)") }

        let result: ProcessResult
        do {
            result = try await runner.run(Self.diskutil, ["eject", disk], timeout: Self.ejectTimeout)
        } catch let error as ProcessError {
            throw .failed(Self.describe(error))
        } catch is CancellationError {
            throw .failed("Cancelled")
        } catch {
            throw .failed(String(describing: error))
        }
        if result.exitCode == 0 { return }
        let output = result.stderr + "\n" + result.stdout
        if output.contains("dissented") {
            throw .busy(process: DiskutilParsing.blockingProcess(fromEjectError: output))
        }
        throw .failed(Self.message(result))
    }

    // MARK: Helpers

    /// A whole disk such as `disk4`: no slice, no path, nothing else.
    static func isPhysicalDisk(_ name: String) -> Bool {
        name.wholeMatch(of: /disk[0-9]+/) != nil
    }

    private static func isPermissionError(_ result: ProcessResult) -> Bool {
        let text = (result.stderr + "\n" + result.stdout).lowercased()
        return text.contains("permission denied") || text.contains("not permitted")
    }

    /// Trimmed stderr, else trimmed stdout, else the exit code.
    private static func message(_ result: ProcessResult) -> String {
        let stderr = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if !stderr.isEmpty { return stderr }
        let stdout = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        if !stdout.isEmpty { return stdout }
        return "Exited with code \(result.exitCode)"
    }

    private static func describe(_ error: ProcessError) -> String {
        switch error {
        case .notFound(let executable): "Not found: \(executable)"
        case .timedOut(let seconds): "Timed out after \(seconds) seconds"
        case .launchFailed(let message): message
        }
    }
}
