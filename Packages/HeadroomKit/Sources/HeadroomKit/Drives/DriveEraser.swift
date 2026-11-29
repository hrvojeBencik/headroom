import Foundation

/// Why an erase was refused before any command ran.
public enum EraseRefusal: Error, Equatable {
    case startupDisk, internalDisk, holdsRelocations(Int), invalidName, invalidDisk
    /// The drive's physical disk was never identified with certainty (see `Drive.physicalDiskResolved`).
    case unresolvedDisk
    /// Right before erasing, the volume no longer sits on `physicalDiskBsdName`, or that disk
    /// is internal, or the check could not be completed. Nothing was erased.
    case driveChanged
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
    private static let infoTimeout: Duration = .seconds(10)

    private let runner: any ProcessRunning

    public init(runner: any ProcessRunning) {
        self.runner = runner
    }

    /// 1 to 255 characters and at most 255 UTF-8 bytes, no `/`, no `:` and no control characters.
    public static func isValidName(_ name: String) -> Bool {
        (1...255).contains(name.count)
            && name.utf8.count <= 255
            && !name.contains("/") && !name.contains(":")
            && !name.unicodeScalars.contains { $0.properties.generalCategory == .control }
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

    /// Refuses in order: startup disk, internal disk, drive holding relocations, invalid name, invalid disk,
    /// unresolved disk. Then re-verifies the drive's identity and erases as the user; on a permission
    /// error it re-verifies again and reruns through the administrator prompt.
    public func erase(_ drive: Drive, newName: String, relocationCount: Int, isInternal: Bool, isStartup: Bool) async throws {
        if isStartup { throw EraseRefusal.startupDisk }
        if isInternal { throw EraseRefusal.internalDisk }
        if relocationCount > 0 { throw EraseRefusal.holdsRelocations(relocationCount) }
        guard Self.isValidName(newName) else { throw EraseRefusal.invalidName }
        let disk = drive.physicalDiskBsdName
        guard Self.isPhysicalDisk(disk) else { throw EraseRefusal.invalidDisk }
        guard drive.physicalDiskResolved else { throw EraseRefusal.unresolvedDisk }

        try await verifyIdentity(of: drive)
        let result = try await runner.run(Self.diskutil, Self.eraseArguments(name: newName, physicalDisk: disk),
                                          timeout: .commandTimeout)
        if result.exitCode == 0 { return }
        guard Self.isPermissionError(result, name: newName) else { throw EraseError.failed(Self.message(result)) }

        try await verifyIdentity(of: drive)
        let admin = try await runner.run(Self.osascript, ["-e", Self.adminScript(name: newName, physicalDisk: disk)],
                                         timeout: .commandTimeout)
        if admin.exitCode == 0 { return }
        if (admin.stderr + admin.stdout).contains("(-128)") { throw EraseError.failed("Cancelled") }
        throw EraseError.failed(Self.message(admin))
    }

    public func eject(_ drive: Drive) async throws(EjectError) {
        guard drive.physicalDiskResolved else { throw .failed("Could not identify the drive's physical disk") }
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

    /// Guards against BSD name reuse: disk numbers are reassigned when drives come and go, so the
    /// recorded `physicalDiskBsdName` may now name a different disk. Asks diskutil where the volume
    /// (by UUID) lives now, and whether that whole disk is internal. Any doubt throws `.driveChanged`.
    private func verifyIdentity(of drive: Drive) async throws {
        let disk = drive.physicalDiskBsdName
        guard UUID(uuidString: drive.volumeUUID) != nil,
              let volume = await info(drive.volumeUUID),
              DiskutilParsing.physicalDisk(fromInfoPlist: volume) == disk,
              DiskutilParsing.apfsPhysicalStoreCount(fromInfoPlist: volume) <= 1,
              let whole = await info(disk),
              DiskutilParsing.isInternal(fromInfoPlist: whole) == false
        else { throw EraseRefusal.driveChanged }
    }

    /// `diskutil info -plist <identifier>` output, or nil on any failure.
    private func info(_ identifier: String) async -> Data? {
        guard let result = try? await runner.run(Self.diskutil, ["info", "-plist", identifier], timeout: Self.infoTimeout),
              result.exitCode == 0 else { return nil }
        return Data(result.stdout.utf8)
    }

    /// A whole disk such as `disk4`: no slice, no path, nothing else.
    static func isPhysicalDisk(_ name: String) -> Bool {
        name.wholeMatch(of: /disk[0-9]+/) != nil
    }

    /// Permission text in stderr only, after removing the new name so a name cannot trigger the rerun.
    private static func isPermissionError(_ result: ProcessResult, name: String) -> Bool {
        let text = result.stderr.replacingOccurrences(of: name, with: "", options: .caseInsensitive).lowercased()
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
