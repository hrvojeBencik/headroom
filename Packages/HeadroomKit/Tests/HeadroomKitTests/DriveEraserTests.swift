import Testing
import Foundation
@testable import HeadroomKit

/// Returns scripted results in order and records every call. Never runs a real process.
private final class FakeRunner: ProcessRunning, @unchecked Sendable {
    struct Call: Equatable {
        let executable: String
        let arguments: [String]
        let timeout: Duration
    }

    private let lock = NSLock()
    private var recorded: [Call] = []
    private var queue: [Result<ProcessResult, ProcessError>]

    init(_ results: [ProcessResult] = []) {
        queue = results.map { .success($0) }
    }

    init(throwing error: ProcessError) {
        queue = [.failure(error)]
    }

    var calls: [Call] { lock.withLock { recorded } }

    func run(_ executable: String, _ arguments: [String], timeout: Duration) async throws -> ProcessResult {
        let next: Result<ProcessResult, ProcessError>? = lock.withLock {
            recorded.append(Call(executable: executable, arguments: arguments, timeout: timeout))
            return queue.isEmpty ? nil : queue.removeFirst()
        }
        guard let next else {
            Issue.record("Unexpected call: \(executable) \(arguments)")
            throw ProcessError.notFound(executable)
        }
        return try next.get()
    }
}

private let volumeUUID = "21263988-E9A5-3CBA-9497-D36AC6A5ECF5"

private func drive(physicalDisk: String = "disk4", name: String = "T7", resolved: Bool = true,
                   uuid: String = volumeUUID, format: DriveFormat = .exfat) -> Drive {
    Drive(volumeUUID: uuid, name: name, bsdName: "\(physicalDisk)s2", physicalDiskBsdName: physicalDisk,
          physicalDiskResolved: resolved, format: format, capacityBytes: 1_000_000_000_000,
          freeBytes: 500_000_000_000, mountPath: URL(filePath: "/Volumes/\(name)"))
}

private let ok = ProcessResult(exitCode: 0, stdout: "Finished erase on disk4", stderr: "")

private func plistResult(_ dict: [String: Any]) -> ProcessResult {
    let data = try! PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
    return ProcessResult(exitCode: 0, stdout: String(decoding: data, as: UTF8.self), stderr: "")
}

/// The two `diskutil info -plist` answers of the identity check: the volume, then its whole disk.
private func identity(volumeOn disk: String = "disk4", isInternal: Bool = false) -> [ProcessResult] {
    [plistResult(["ParentWholeDisk": disk, "VolumeUUID": volumeUUID, "Internal": isInternal]),
     plistResult(["DeviceIdentifier": disk, "Internal": isInternal])]
}

private func identityCalls(disk: String = "disk4") -> [FakeRunner.Call] {
    [.init(executable: "/usr/sbin/diskutil", arguments: ["info", "-plist", volumeUUID], timeout: .seconds(10)),
     .init(executable: "/usr/sbin/diskutil", arguments: ["info", "-plist", disk], timeout: .seconds(10))]
}

private func erase(_ runner: FakeRunner, _ d: Drive = drive(), name: String = "T7") async throws {
    try await DriveEraser(runner: runner).erase(d, newName: name, relocationCount: 0, isInternal: false, isStartup: false)
}

@Suite struct DriveEraserTests {
    // MARK: Names

    @Test(arguments: ["T7", "My SSD 1", "Projekti č", String(repeating: "x", count: 255),
                      String(repeating: "č", count: 127) + "x", "emoji 🙂"])
    func validNames(_ n: String) { #expect(DriveEraser.isValidName(n)) }

    @Test(arguments: ["", "a/b", "a:b", String(repeating: "x", count: 256),
                      String(repeating: "č", count: 128), "a\u{0}b", "a\nb", "a\rb", "a\tb", "a\u{1B}[31mb", "a\u{7F}", "a\u{85}b"])
    func invalidNames(_ n: String) { #expect(!DriveEraser.isValidName(n)) }

    // MARK: Arguments and script

    @Test func eraseArgumentsMatchSpec() {
        #expect(DriveEraser.eraseArguments(name: "T7", physicalDisk: "disk4") == ["eraseDisk", "APFS", "T7", "GPT", "disk4"])
        #expect(DriveEraser.eraseArguments(name: "My SSD 1", physicalDisk: "disk12") == ["eraseDisk", "APFS", "My SSD 1", "GPT", "disk12"])
    }

    // MARK: Refusals

    @Test func refusesStartupDiskFirst() async {
        let runner = FakeRunner()
        await #expect(throws: EraseRefusal.startupDisk) {
            try await DriveEraser(runner: runner).erase(drive(physicalDisk: "bad"), newName: "", relocationCount: 3, isInternal: true, isStartup: true)
        }
        #expect(runner.calls.isEmpty)
    }

    @Test func refusesInternalDiskBeforeRelocations() async {
        let runner = FakeRunner()
        await #expect(throws: EraseRefusal.internalDisk) {
            try await DriveEraser(runner: runner).erase(drive(physicalDisk: "bad"), newName: "", relocationCount: 3, isInternal: true, isStartup: false)
        }
        #expect(runner.calls.isEmpty)
    }

    @Test func refusesDriveWithRelocations() async {
        let runner = FakeRunner()
        await #expect(throws: EraseRefusal.holdsRelocations(2)) {
            try await DriveEraser(runner: runner).erase(drive(), newName: "a/b", relocationCount: 2, isInternal: false, isStartup: false)
        }
        #expect(runner.calls.isEmpty)
    }

    @Test(arguments: ["", "a/b", "a:b", String(repeating: "x", count: 256)])
    func refusesInvalidNameBeforeInvalidDisk(_ name: String) async {
        let runner = FakeRunner()
        await #expect(throws: EraseRefusal.invalidName) {
            try await DriveEraser(runner: runner).erase(drive(physicalDisk: "disk4s2"), newName: name, relocationCount: 0, isInternal: false, isStartup: false)
        }
        #expect(runner.calls.isEmpty)
    }

    @Test(arguments: ["", "disk", "disk4s2", "disk4 ", " disk4", "disk4;rm", "/dev/disk4", "DISK4", "rdisk4", "disk4\n"])
    func refusesInvalidDisk(_ disk: String) async {
        let runner = FakeRunner()
        await #expect(throws: EraseRefusal.invalidDisk) {
            try await DriveEraser(runner: runner).erase(drive(physicalDisk: disk), newName: "T7", relocationCount: 0, isInternal: false, isStartup: false)
        }
        #expect(runner.calls.isEmpty)
    }

    @Test func refusesUnresolvedDiskWithoutRunningAnything() async {
        let runner = FakeRunner()
        await #expect(throws: EraseRefusal.unresolvedDisk) { try await erase(runner, drive(resolved: false)) }
        #expect(runner.calls.isEmpty)
    }

    @Test func invalidDiskComesBeforeUnresolved() async {
        let runner = FakeRunner()
        await #expect(throws: EraseRefusal.invalidDisk) { try await erase(runner, drive(physicalDisk: "disk4s2", resolved: false)) }
    }

    // MARK: Identity check

    @Test func reusedDiskNumberIsRefusedWithoutErase() async {
        // The drive's volume now lives on disk9; disk4 belongs to some other disk.
        let runner = FakeRunner(identity(volumeOn: "disk9"))
        await #expect(throws: EraseRefusal.driveChanged) { try await erase(runner) }
        #expect(runner.calls == Array(identityCalls().prefix(1)))
    }

    @Test func identityCheckPassesThenErases() async throws {
        let runner = FakeRunner(identity() + [ok])
        try await erase(runner)
        #expect(runner.calls == identityCalls() + [.init(executable: "/usr/sbin/diskutil",
                                                         arguments: ["eraseDisk", "APFS", "T7", "GPT", "disk4"],
                                                         timeout: .commandTimeout)])
    }

    @Test func apfsVolumeWithSingleStorePassesAndErases() async throws {
        let volume = plistResult(["APFSPhysicalStores": [["APFSPhysicalStore": "disk4s2"]],
                                  "ParentWholeDisk": "disk5", "VolumeUUID": volumeUUID, "FilesystemType": "apfs"])
        let runner = FakeRunner([volume, identity()[1], ok])
        try await erase(runner, drive(format: .apfs))
        let eraseCall = FakeRunner.Call(executable: "/usr/sbin/diskutil",
                                        arguments: ["eraseDisk", "APFS", "T7", "GPT", "disk4"], timeout: .commandTimeout)
        #expect(runner.calls == identityCalls() + [eraseCall])
    }

    @Test func apfsVolumeWithoutStoreIsRefused() async {
        // ParentWholeDisk names disk4, but an APFS volume must prove its disk through exactly one store.
        let runner = FakeRunner(identity())
        await #expect(throws: EraseRefusal.driveChanged) { try await erase(runner, drive(format: .apfs)) }
        #expect(runner.calls.count == 1)
    }

    @Test func internalWholeDiskIsRefused() async {
        let runner = FakeRunner(identity(isInternal: true))
        await #expect(throws: EraseRefusal.driveChanged) { try await erase(runner) }
        #expect(runner.calls == identityCalls())
    }

    @Test func missingInternalKeyIsRefused() async {
        let runner = FakeRunner([identity()[0], plistResult(["DeviceIdentifier": "disk4"])])
        await #expect(throws: EraseRefusal.driveChanged) { try await erase(runner) }
        #expect(runner.calls.count == 2)
    }

    @Test func volumeGoneIsRefused() async {
        let runner = FakeRunner([ProcessResult(exitCode: 1, stdout: "Could not find disk: \(volumeUUID)", stderr: "")])
        await #expect(throws: EraseRefusal.driveChanged) { try await erase(runner) }
        #expect(runner.calls.count == 1)
    }

    @Test func unparseableInfoIsRefused() async {
        let runner = FakeRunner([ProcessResult(exitCode: 0, stdout: "not a plist", stderr: "")])
        await #expect(throws: EraseRefusal.driveChanged) { try await erase(runner) }
    }

    @Test func multipleAPFSStoresAreRefused() async {
        let volume = plistResult(["APFSPhysicalStores": [["APFSPhysicalStore": "disk4s2"], ["APFSPhysicalStore": "disk5s2"]]])
        let runner = FakeRunner([volume, identity()[1]])
        await #expect(throws: EraseRefusal.driveChanged) { try await erase(runner) }
        #expect(runner.calls.count == 1)
    }

    @Test func infoCommandErrorIsRefused() async {
        let runner = FakeRunner(throwing: .timedOut(seconds: 10))
        await #expect(throws: EraseRefusal.driveChanged) { try await erase(runner) }
        #expect(runner.calls.count == 1)
    }

    @Test func malformedVolumeUUIDIsRefusedWithoutRunningAnything() async {
        let runner = FakeRunner()
        await #expect(throws: EraseRefusal.driveChanged) { try await erase(runner, drive(uuid: "-plist")) }
        #expect(runner.calls.isEmpty)
    }

    // MARK: Erase

    @Test func erasesAsUserWithSpecArguments() async throws {
        let runner = FakeRunner(identity(volumeOn: "disk12") + [ok])
        try await erase(runner, drive(physicalDisk: "disk12"), name: "My SSD")
        #expect(runner.calls == identityCalls(disk: "disk12") + [.init(executable: "/usr/sbin/diskutil",
                                                                       arguments: ["eraseDisk", "APFS", "My SSD", "GPT", "disk12"],
                                                                       timeout: .commandTimeout)])
    }

    @Test func permissionFailureNeedsAdministratorAfterExactlyOneErase() async {
        let denied = ProcessResult(exitCode: 1, stdout: "", stderr: "Error: -69877: Couldn't open device\nPermission denied")
        let runner = FakeRunner(identity() + [denied])
        await #expect(throws: EraseError.needsAdministrator) { try await erase(runner) }
        let eraseCall = FakeRunner.Call(executable: "/usr/sbin/diskutil",
                                        arguments: ["eraseDisk", "APFS", "T7", "GPT", "disk4"], timeout: .commandTimeout)
        #expect(runner.calls == identityCalls() + [eraseCall])
        #expect(runner.calls.filter { $0.arguments.first == "eraseDisk" }.count == 1)
        #expect(!runner.calls.map(\.executable).contains("/usr/bin/osascript"))
    }

    @Test func permissionTextIgnoresCase() async {
        let runner = FakeRunner(identity() + [ProcessResult(exitCode: 1, stdout: "", stderr: "Operation NOT PERMITTED")])
        await #expect(throws: EraseError.needsAdministrator) { try await erase(runner) }
        #expect(runner.calls.count == 3)
    }

    @Test func permissionTextInStdoutIsAGenericFailure() async {
        let runner = FakeRunner(identity() + [ProcessResult(exitCode: 1, stdout: "Permission denied", stderr: "")])
        await #expect(throws: EraseError.failed("Permission denied")) { try await erase(runner) }
        #expect(runner.calls.count == 3)
    }

    @Test func otherFailureThrowsTrimmedOutput() async {
        let runner = FakeRunner(identity() + [ProcessResult(exitCode: 1, stdout: "", stderr: "  Error: -69888: Couldn't unmount disk\n")])
        await #expect(throws: EraseError.failed("Error: -69888: Couldn't unmount disk")) { try await erase(runner) }
        #expect(runner.calls.count == 3)
    }

    @Test func otherFailureFallsBackToStdout() async {
        let runner = FakeRunner(identity() + [ProcessResult(exitCode: 1, stdout: "Could not find disk: disk4\n", stderr: "")])
        await #expect(throws: EraseError.failed("Could not find disk: disk4")) { try await erase(runner) }
    }

    @Test func emptyOutputFailureNamesExitCode() async {
        let runner = FakeRunner(identity() + [ProcessResult(exitCode: 3, stdout: " \n", stderr: "")])
        await #expect(throws: EraseError.failed("Exited with code 3")) { try await erase(runner) }
    }

    // MARK: Eject

    @Test func ejectRunsDiskutilOnPhysicalDisk() async throws {
        let runner = FakeRunner([ProcessResult(exitCode: 0, stdout: "Disk disk4 ejected", stderr: "")])
        try await DriveEraser(runner: runner).eject(drive())
        #expect(runner.calls == [.init(executable: "/usr/sbin/diskutil", arguments: ["eject", "disk4"], timeout: .seconds(60))])
    }

    @Test func ejectBusyReportsProcess() async {
        let busy = ProcessResult(exitCode: 1, stdout: "",
                                 stderr: "Unmount of disk4 failed: at least one volume could not be unmounted\nUnmount was dissented by PID 812 (/Applications/Visual Studio Code.app/Contents/MacOS/Electron)\n")
        let runner = FakeRunner([busy])
        await #expect(throws: EjectError.busy(process: "Visual Studio Code")) {
            try await DriveEraser(runner: runner).eject(drive())
        }
    }

    @Test func ejectBusyWithoutProcessName() async {
        let busy = ProcessResult(exitCode: 1, stdout: "Unmount of disk4 failed: dissented by Unknown", stderr: "")
        let runner = FakeRunner([busy])
        await #expect(throws: EjectError.busy(process: nil)) {
            try await DriveEraser(runner: runner).eject(drive())
        }
    }

    @Test func ejectFailureThrowsStderr() async {
        let runner = FakeRunner([ProcessResult(exitCode: 1, stdout: "", stderr: "Unable to find disk for disk4\n")])
        await #expect(throws: EjectError.failed("Unable to find disk for disk4")) {
            try await DriveEraser(runner: runner).eject(drive())
        }
    }

    @Test func ejectRunnerErrorBecomesFailed() async {
        let runner = FakeRunner(throwing: .timedOut(seconds: 60))
        await #expect(throws: EjectError.failed("Timed out after 60 seconds")) {
            try await DriveEraser(runner: runner).eject(drive())
        }
    }

    @Test func ejectPermissionErrorFailsAfterOneCall() async {
        let runner = FakeRunner([ProcessResult(exitCode: 1, stdout: "", stderr: "Permission denied\n")])
        await #expect(throws: EjectError.failed("Permission denied")) {
            try await DriveEraser(runner: runner).eject(drive())
        }
        #expect(runner.calls.count == 1)
        #expect(runner.calls.first?.executable == "/usr/sbin/diskutil")
    }

    @Test func ejectRefusesUnresolvedDisk() async {
        let runner = FakeRunner()
        await #expect(throws: EjectError.failed("Could not identify the drive's physical disk")) {
            try await DriveEraser(runner: runner).eject(drive(resolved: false))
        }
        #expect(runner.calls.isEmpty)
    }

    @Test(arguments: ["", "disk4s2", "disk4;rm", "/dev/disk4"])
    func ejectRefusesInvalidDisk(_ disk: String) async {
        let runner = FakeRunner()
        await #expect(throws: EjectError.self) {
            try await DriveEraser(runner: runner).eject(drive(physicalDisk: disk))
        }
        #expect(runner.calls.isEmpty)
    }
}

@Suite struct DriveEraserVolumeListTests {
    @Test func listsWithoutDiskArgumentAndFiltersToTheDrivesDisk() async throws {
        let data = try Data(contentsOf: #require(Bundle.module.url(
            forResource: "diskutil-list-apfs-image", withExtension: "plist", subdirectory: "Fixtures")))
        let runner = FakeRunner([ProcessResult(exitCode: 0, stdout: String(decoding: data, as: UTF8.self), stderr: "")])
        let names = try await DriveEraser(runner: runner).volumeNames(on: drive(physicalDisk: "disk46", format: .apfs))
        #expect(names == ["FixtureVol"])
        #expect(runner.calls == [.init(executable: "/usr/sbin/diskutil", arguments: ["list", "-plist"], timeout: .seconds(30))])
    }

    @Test func failureThrowsAndUnresolvedNeverRuns() async throws {
        let failing = FakeRunner([ProcessResult(exitCode: 1, stdout: "", stderr: "boom")])
        await #expect(throws: EraseError.failed("boom")) { try await DriveEraser(runner: failing).volumeNames(on: drive()) }
        let untouched = FakeRunner()
        await #expect(throws: EraseRefusal.unresolvedDisk) {
            try await DriveEraser(runner: untouched).volumeNames(on: drive(resolved: false))
        }
        #expect(untouched.calls.isEmpty)
    }
    // MARK: Relocations on every volume of the disk (Ruling 23)

    /// disk4 holds the mounted T7 (`volumeUUID`) and an unmounted APFS volume.
    private static let unmountedUUID = "CCCCCCCC-1111-2222-3333-444444444444"
    private func fullList() -> ProcessResult {
        plistResult(["AllDisksAndPartitions": [
            ["DeviceIdentifier": "disk4", "Partitions": [
                ["DeviceIdentifier": "disk4s2", "VolumeName": "T7", "VolumeUUID": volumeUUID, "MountPoint": "/Volumes/T7"],
                ["DeviceIdentifier": "disk4s3", "Content": "Apple_APFS"],
            ]],
            ["DeviceIdentifier": "disk5", "APFSPhysicalStores": [["DeviceIdentifier": "disk4s3"]], "APFSVolumes": [
                ["DeviceIdentifier": "disk5s1", "VolumeName": "Hidden", "VolumeUUID": Self.unmountedUUID],
            ]],
        ]])
    }

    private let listCall = FakeRunner.Call(executable: "/usr/sbin/diskutil", arguments: ["list", "-plist"], timeout: .seconds(30))

    @Test func relocationOnUnmountedVolumeOfTheDiskRefusesErase() async {
        let runner = FakeRunner([fullList()])
        await #expect(throws: EraseRefusal.holdsRelocations(1)) {
            try await DriveEraser(runner: runner).erase(drive(), newName: "T7",
                                                        relocationVolumeUUIDs: [Self.unmountedUUID.lowercased(), "FFFFFFFF-0000-0000-0000-000000000000"],
                                                        isInternal: false, isStartup: false)
        }
        #expect(runner.calls == [listCall])
    }

    @Test func relocationOnTheDriveItselfCountsEvenIfMissingFromTheList() async {
        let runner = FakeRunner([plistResult(["AllDisksAndPartitions": [[String: Any]]()])])
        await #expect(throws: EraseRefusal.holdsRelocations(2)) {
            try await DriveEraser(runner: runner).erase(drive(), newName: "T7", relocationVolumeUUIDs: [volumeUUID, volumeUUID],
                                                        isInternal: false, isStartup: false)
        }
    }

    @Test func unreadableVolumeListRefusesErase() async {
        for failing in [ProcessResult(exitCode: 1, stdout: "", stderr: "boom"), ProcessResult(exitCode: 0, stdout: "nope", stderr: "")] {
            let runner = FakeRunner([failing])
            await #expect(throws: EraseRefusal.cannotListVolumes) {
                try await DriveEraser(runner: runner).erase(drive(), newName: "T7", relocationVolumeUUIDs: [],
                                                            isInternal: false, isStartup: false)
            }
            #expect(runner.calls == [listCall])
        }
        let throwing = FakeRunner(throwing: .timedOut(seconds: 30))
        await #expect(throws: EraseRefusal.cannotListVolumes) {
            try await DriveEraser(runner: throwing).erase(drive(), newName: "T7", relocationVolumeUUIDs: [],
                                                          isInternal: false, isStartup: false)
        }
    }

    @Test func noRelocationsOnTheDiskListsThenVerifiesThenErases() async throws {
        let runner = FakeRunner([fullList()] + identity() + [ok])
        try await DriveEraser(runner: runner).erase(drive(), newName: "T7", relocationVolumeUUIDs: ["FFFFFFFF-0000-0000-0000-000000000000"],
                                                    isInternal: false, isStartup: false)
        #expect(runner.calls == [listCall] + identityCalls() + [.init(executable: "/usr/sbin/diskutil",
                                                                      arguments: ["eraseDisk", "APFS", "T7", "GPT", "disk4"],
                                                                      timeout: .commandTimeout)])
    }

    @Test func startupInternalAndUnresolvedRefuseWithoutListing() async {
        let runner = FakeRunner()
        let eraser = DriveEraser(runner: runner)
        await #expect(throws: EraseRefusal.startupDisk) {
            try await eraser.erase(drive(), newName: "T7", relocationVolumeUUIDs: [], isInternal: false, isStartup: true)
        }
        await #expect(throws: EraseRefusal.internalDisk) {
            try await eraser.erase(drive(), newName: "T7", relocationVolumeUUIDs: [], isInternal: true, isStartup: false)
        }
        await #expect(throws: EraseRefusal.unresolvedDisk) {
            try await eraser.erase(drive(resolved: false), newName: "T7", relocationVolumeUUIDs: [], isInternal: false, isStartup: false)
        }
        #expect(runner.calls.isEmpty)
    }
}
