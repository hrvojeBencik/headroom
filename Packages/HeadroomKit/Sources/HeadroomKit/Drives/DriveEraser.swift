import Foundation

/// Why an erase was refused before any command ran.
public enum EraseRefusal: Error, Equatable {
    case startupDisk, internalDisk, holdsRelocations(Int), invalidName, invalidDisk
    /// The drive's physical disk was never identified with certainty (see `Drive.physicalDiskResolved`).
    case unresolvedDisk
    /// Right before erasing, the volume no longer sits on `physicalDiskBsdName`, or that disk
    /// is internal, or the check could not be completed. Nothing was erased.
    case driveChanged
    /// The volumes of the drive's physical disk could not be listed, so relocations on an unmounted
    /// volume of that disk cannot be ruled out. Nothing was erased.
    case cannotListVolumes
}

/// The erase command ran and failed.
public enum EraseError: Error, Equatable {
    /// macOS refused the erase for lack of rights; the user can erase the drive in Disk Utility.
    case needsAdministrator
    /// Any other failure; the message is the command's error output.
    case failed(String)
}

public enum EjectError: Error, Equatable {
    case busy(process: String?), failed(String)
}

/// Erases a whole external physical disk as APFS (GUID partition scheme), and ejects drives.
/// Both act on `Drive.physicalDiskBsdName`, never on a volume or container.
public struct DriveEraser: Sendable {
    private static let diskutil = "/usr/sbin/diskutil"
    private static let ejectTimeout: Duration = .seconds(60)
    private static let infoTimeout: Duration = .seconds(10)
    private static let listTimeout: Duration = .seconds(30)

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

    /// Erases after counting relocations on every volume of the drive's physical disk, mounted or not
    /// (Ruling 23). `relocationVolumeUUIDs` are the `driveVolumeUUID`s of all recorded relocations.
    /// Refuses startup and internal disks first; an invalid or unresolved disk is refused without listing.
    /// The volume UUIDs come from the full `diskutil list -plist`; when they cannot be read the erase is
    /// refused with `.cannotListVolumes`.
    public func erase(_ drive: Drive, newName: String, relocationVolumeUUIDs: [String],
                      isInternal: Bool, isStartup: Bool) async throws {
        if isStartup { throw EraseRefusal.startupDisk }
        if isInternal { throw EraseRefusal.internalDisk }
        var onDisk: Set<String> = [drive.volumeUUID.uppercased()]
        if drive.physicalDiskResolved, Self.isPhysicalDisk(drive.physicalDiskBsdName) {
            guard let listed = await volumeUUIDs(onPhysicalDisk: drive.physicalDiskBsdName) else {
                throw EraseRefusal.cannotListVolumes
            }
            onDisk.formUnion(listed)
        }
        let count = relocationVolumeUUIDs.filter { onDisk.contains($0.uppercased()) }.count
        // An invalid or unresolved disk is refused below before any command runs.
        try await erase(drive, newName: newName, relocationCount: count, isInternal: isInternal, isStartup: isStartup)
    }

    /// Refuses in order: startup disk, internal disk, drive holding relocations, invalid name, invalid disk,
    /// unresolved disk. Then re-verifies the drive's identity and runs the user-level erase exactly once.
    /// There is no administrator fallback: a password prompt would leave a human-paced gap between
    /// the identity check and the irreversible erase, in which the disk number could be reused.
    /// Internal: the app goes through `erase(_:newName:relocationVolumeUUIDs:isInternal:isStartup:)`,
    /// which counts relocations on unmounted volumes too.
    func erase(_ drive: Drive, newName: String, relocationCount: Int, isInternal: Bool, isStartup: Bool) async throws {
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
        if Self.isPermissionError(result) { throw EraseError.needsAdministrator }
        throw EraseError.failed(Self.message(result))
    }

    /// Volume names on the drive's physical disk, from the full `diskutil list -plist` (read-only, no disk
    /// argument: APFS volumes live in a separate synthesized disk that a per-disk listing leaves out).
    public func volumeNames(on drive: Drive) async throws -> [String] {
        let disk = drive.physicalDiskBsdName
        guard drive.physicalDiskResolved, Self.isPhysicalDisk(disk) else { throw EraseRefusal.unresolvedDisk }
        let result = try await runner.run(Self.diskutil, ["list", "-plist"], timeout: Self.listTimeout)
        guard result.exitCode == 0 else { throw EraseError.failed(Self.message(result)) }
        return DiskutilParsing.volumeNames(onPhysicalDisk: disk, fromFullListPlist: Data(result.stdout.utf8))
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

    /// Volume UUIDs on `disk` from the full `diskutil list -plist`, or nil on any failure.
    private func volumeUUIDs(onPhysicalDisk disk: String) async -> Set<String>? {
        guard let result = try? await runner.run(Self.diskutil, ["list", "-plist"], timeout: Self.listTimeout),
              result.exitCode == 0 else { return nil }
        return DiskutilParsing.volumeUUIDs(onPhysicalDisk: disk, fromFullListPlist: Data(result.stdout.utf8))
    }

    /// Guards against BSD name reuse: disk numbers are reassigned when drives come and go, so the
    /// recorded `physicalDiskBsdName` may now name a different disk. Asks diskutil where the volume
    /// (by UUID) lives now, and whether that whole disk is internal. An APFS volume must have exactly
    /// one physical store. Any doubt throws `.driveChanged`.
    private func verifyIdentity(of drive: Drive) async throws {
        let disk = drive.physicalDiskBsdName
        guard UUID(uuidString: drive.volumeUUID) != nil,
              let volume = await info(drive.volumeUUID),
              DiskutilParsing.physicalDisk(fromInfoPlist: volume) == disk,
              Self.storeCountMatches(DiskutilParsing.apfsPhysicalStoreCount(fromInfoPlist: volume), format: drive.format),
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

    private static func storeCountMatches(_ count: Int, format: DriveFormat) -> Bool {
        format == .apfs ? count == 1 : count <= 1
    }

    /// Permission text in stderr. It only picks the message; nothing is rerun.
    private static func isPermissionError(_ result: ProcessResult) -> Bool {
        let text = result.stderr.lowercased()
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
