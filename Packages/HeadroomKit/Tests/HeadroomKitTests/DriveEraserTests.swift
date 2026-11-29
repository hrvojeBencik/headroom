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
                   uuid: String = volumeUUID) -> Drive {
    Drive(volumeUUID: uuid, name: name, bsdName: "\(physicalDisk)s2", physicalDiskBsdName: physicalDisk,
          physicalDiskResolved: resolved, format: .exfat, capacityBytes: 1_000_000_000_000,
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

    @Test func adminScriptEscapesQuotes() {
        let s = DriveEraser.adminScript(name: #"My "SSD" \ x"#, physicalDisk: "disk4")
        #expect(s.contains(#"quoted form of "My \"SSD\" \\ x""#))
        #expect(s.hasSuffix("with administrator privileges"))
    }

    @Test func adminScriptExactText() {
        #expect(DriveEraser.adminScript(name: "T7", physicalDisk: "disk4") ==
            #"do shell script "/usr/sbin/diskutil eraseDisk APFS " & quoted form of "T7" & " GPT disk4" with administrator privileges"#)
    }

    @Test func adminScriptEscapesBackslashBeforeQuote() {
        // A name ending in a backslash must not escape the closing quote of the literal.
        #expect(DriveEraser.adminScript(name: #"a\"#, physicalDisk: "disk4") ==
            #"do shell script "/usr/sbin/diskutil eraseDisk APFS " & quoted form of "a\\" & " GPT disk4" with administrator privileges"#)
        #expect(DriveEraser.adminScript(name: #"\""#, physicalDisk: "disk4").contains(#"quoted form of "\\\"" & "#))
    }

    @Test func adminScriptKeepsShellMetacharactersInsideTheNameLiteral() {
        let s = DriveEraser.adminScript(name: "x'; rm -rf ~ #$(id)", physicalDisk: "disk4")
        #expect(s == #"do shell script "/usr/sbin/diskutil eraseDisk APFS " & quoted form of "x'; rm -rf ~ #$(id)" & " GPT disk4" with administrator privileges"#)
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

    @Test func fallsBackToAdminOnPermissionError() async throws {
        let denied = ProcessResult(exitCode: 1, stdout: "", stderr: "Error: -69877: Couldn't open device\nPermission denied")
        let runner = FakeRunner(identity() + [denied] + identity() + [ok])
        try await erase(runner)
        // The identity is checked again right before the administrator rerun.
        #expect(runner.calls == identityCalls()
                + [.init(executable: "/usr/sbin/diskutil", arguments: ["eraseDisk", "APFS", "T7", "GPT", "disk4"], timeout: .commandTimeout)]
                + identityCalls()
                + [.init(executable: "/usr/bin/osascript",
                         arguments: ["-e", DriveEraser.adminScript(name: "T7", physicalDisk: "disk4")],
                         timeout: .commandTimeout)])
    }

    @Test func driveChangedBeforeAdminRerunIsRefused() async {
        let denied = ProcessResult(exitCode: 1, stdout: "", stderr: "Permission denied")
        let runner = FakeRunner(identity() + [denied] + identity(volumeOn: "disk9"))
        await #expect(throws: EraseRefusal.driveChanged) { try await erase(runner) }
        #expect(!runner.calls.map(\.executable).contains("/usr/bin/osascript"))
    }

    @Test func fallbackIgnoresCase() async throws {
        let runner = FakeRunner(identity() + [ProcessResult(exitCode: 1, stdout: "", stderr: "Operation NOT PERMITTED")] + identity() + [ok])
        try await erase(runner)
        #expect(runner.calls.last?.executable == "/usr/bin/osascript")
    }

    @Test func permissionTextInStdoutDoesNotRerun() async {
        let runner = FakeRunner(identity() + [ProcessResult(exitCode: 1, stdout: "Permission denied", stderr: "")])
        await #expect(throws: EraseError.failed("Permission denied")) { try await erase(runner) }
        #expect(runner.calls.count == 3)
    }

    @Test func permissionTextFromTheNameDoesNotRerun() async {
        let name = "Permission denied"
        let generic = ProcessResult(exitCode: 1, stdout: "", stderr: "Error: -69888: Couldn't unmount disk for permission DENIED\n")
        let runner = FakeRunner(identity() + [generic])
        await #expect(throws: EraseError.failed("Error: -69888: Couldn't unmount disk for permission DENIED")) {
            try await erase(runner, name: name)
        }
        #expect(runner.calls.count == 3)
        #expect(!runner.calls.map(\.executable).contains("/usr/bin/osascript"))
    }

    @Test func otherFailureThrowsTrimmedOutputWithoutAdminRetry() async {
        let runner = FakeRunner(identity() + [ProcessResult(exitCode: 1, stdout: "", stderr: "  Error: -69888: Couldn't unmount disk\n")])
        await #expect(throws: EraseError.failed("Error: -69888: Couldn't unmount disk")) { try await erase(runner) }
        #expect(runner.calls.count == 3)
    }

    @Test func otherFailureFallsBackToStdout() async {
        let runner = FakeRunner(identity() + [ProcessResult(exitCode: 1, stdout: "Could not find disk: disk4\n", stderr: "")])
        await #expect(throws: EraseError.failed("Could not find disk: disk4")) { try await erase(runner) }
    }

    @Test func adminCancelThrowsCancelled() async {
        let denied = ProcessResult(exitCode: 1, stdout: "", stderr: "Permission denied")
        let cancelled = ProcessResult(exitCode: 1, stdout: "", stderr: "0:180: execution error: User canceled. (-128)\n")
        let runner = FakeRunner(identity() + [denied] + identity() + [cancelled])
        await #expect(throws: EraseError.failed("Cancelled")) { try await erase(runner) }
        #expect(runner.calls.count == 6)
    }

    @Test func adminFailureThrowsItsOutput() async {
        let denied = ProcessResult(exitCode: 1, stdout: "", stderr: "Permission denied")
        let failed = ProcessResult(exitCode: 1, stdout: "", stderr: "0:180: execution error: Error: -69888: Couldn't unmount disk (1)\n")
        let runner = FakeRunner(identity() + [denied] + identity() + [failed])
        await #expect(throws: EraseError.failed("0:180: execution error: Error: -69888: Couldn't unmount disk (1)")) {
            try await erase(runner)
        }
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
