import Foundation
import Testing
@testable import HeadroomKit

// SAFETY (Ruling 5): every test works on a TempHome "home" and a separate TempHome "drive". Nothing here touches
// the real home folder, a real drive or a real process: pgrep, pkill and simctl go through `FakeRunner`.

private struct FakeApps: RunningAppChecking {
    var runningNow: [RunningApp] = []
    func running(among bundleIDs: [String]) -> [RunningApp] { runningNow.filter { bundleIDs.contains($0.bundleID) } }
}

private struct FakeSpace: VolumeSpaceReading {
    var bytes: Int64 = 1_000_000_000_000
    func freeSpace(at url: URL) -> FreeSpaceReading? { FreeSpaceReading(bytes: bytes, volumeID: "V") }
    func freeBytes(at url: URL) -> Int64? { bytes }
    func totalBytes(at url: URL) -> Int64? { nil }
}

private final class FakeRunner: ProcessRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [[String]] = []
    private let results: [String: ProcessResult]

    /// Results by executable plus first argument (`/usr/bin/xcrun simctl`), or by executable alone.
    init(_ results: [String: ProcessResult] = [:]) { self.results = results }

    var calls: [[String]] { lock.withLock { recorded } }

    func run(_ executable: String, _ arguments: [String], timeout: Duration) async throws -> ProcessResult {
        lock.withLock { recorded.append([executable] + arguments) }
        if let r = results[executable] { return r }
        switch executable {
        case "/usr/bin/pgrep", "/usr/bin/pkill": return ProcessResult(exitCode: 1, stdout: "", stderr: "")
        case "/usr/bin/xcrun": return ProcessResult(exitCode: 0, stdout: #"{"devices":{}}"#, stderr: "")
        default: throw ProcessError.notFound(executable)
        }
    }
}

private let realDitto = DittoCopier(runner: ProcessRunner(environment: ShellEnvironment(searchPath: ["/usr/bin", "/bin"])))

/// Copies with the real `ditto`, then runs `after` (to damage the copy, unplug the "drive" or fail).
private final class FakeCopier: FolderCopying, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private let after: @Sendable (URL, URL) async throws -> Void

    init(after: @escaping @Sendable (URL, URL) async throws -> Void = { _, _ in }) { self.after = after }

    var copies: Int { lock.withLock { count } }

    func copy(from source: URL, to destination: URL) async throws {
        lock.withLock { count += 1 }
        try await realDitto.copy(from: source, to: destination)
        try await after(source, destination)
    }
}

private struct Unplugged: Error {}
private struct LinkFailed: Error {}

private let xcode = RunningApp(bundleID: "com.apple.dt.Xcode", name: "Xcode")
private func target(_ id: String) -> RelocationTarget { RelocationTarget.all.first { $0.id == id }! }

private enum Kind { case missing, folder, link, file }

private func kind(_ url: URL) -> Kind {
    let path = url.path(percentEncoded: false)
    guard let type = try? FileManager.default.attributesOfItem(atPath: path)[.type] as? FileAttributeType else { return .missing }
    switch type {
    case .typeSymbolicLink: return .link
    case .typeDirectory: return .folder
    default: return .file
    }
}

private func plainPath(_ url: URL) -> String {
    var p = url.path(percentEncoded: false)
    while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
    return p
}

private func collect(_ stream: AsyncThrowingStream<RelocationProgress, Error>) async throws -> [RelocationProgress] {
    var events: [RelocationProgress] = []
    for try await e in stream { events.append(e) }
    return events
}

private struct Fixture {
    let home = TempHome()
    let driveRoot = TempHome()
    let support = TempHome()
    let store: RelocationStore
    let journal: RelocationJournal
    let runner: FakeRunner
    let copier: FakeCopier
    let relocator: Relocator

    init(copier: FakeCopier = FakeCopier(), apps: FakeApps = FakeApps(), space: FakeSpace = FakeSpace(),
         runner: FakeRunner = FakeRunner(), makeLink: (@Sendable (URL, URL) throws -> Void)? = nil) {
        store = RelocationStore(fileURL: support.root.appending(path: "relocations.json"))
        journal = RelocationJournal(fileURL: support.root.appending(path: "journal.json"))
        self.runner = runner
        self.copier = copier
        let paths = HomePaths(home: home.root)
        if let makeLink {
            relocator = Relocator(paths: paths, store: store, journal: journal, copier: copier, apps: apps, runner: runner,
                                  space: space, sizes: SizeCalculator(), makeLink: makeLink)
        } else {
            relocator = Relocator(paths: paths, store: store, journal: journal, copier: copier, apps: apps, runner: runner,
                                  space: space, sizes: SizeCalculator())
        }
    }

    func drive(format: DriveFormat = .apfs, mounted: Bool = true) -> Drive {
        Drive(volumeUUID: "U1", name: "T7", bsdName: "disk4s1", physicalDiskBsdName: "disk4", physicalDiskResolved: true,
              format: format, capacityBytes: 1, freeBytes: 1, mountPath: mounted ? driveRoot.root : nil)
    }

    var projects: URL { home.root.appending(path: "Projects") }
    var backup: URL { home.root.appending(path: ".Projects.headroom-backup") }
    var driveProjects: URL { driveRoot.root.appending(path: "Projects") }

    /// `~/Projects` with a file, a folder named with a space and Unicode, and a relative link.
    func makeProjects() {
        home.file("Projects/app/main.swift", bytes: 1_000)
        home.file("Projects/My App č/README.md", bytes: 2_000)
        home.link("Projects/app/current", to: URL(filePath: "main.swift"))
    }

    func relocateProjects() async throws -> Relocation {
        let events = try await collect(await relocator.relocate(target: target("projects"), source: projects, drive: drive()))
        guard case .finished(let r) = events.last else { throw Unplugged() }
        return r
    }

    func remove() { home.remove(); driveRoot.remove(); support.remove() }
}

// MARK: Relocate

@Test func relocateCreatesLinkBackupAndRecord() async throws {
    let f = Fixture(); defer { f.remove() }
    f.makeProjects()

    let events = try await collect(await f.relocator.relocate(target: target("projects"), source: f.projects, drive: f.drive()))

    guard case .finished(let record) = events.last else { Issue.record("no finished event"); return }
    #expect(events == [.copying, .verifying, .linking, .finished(record)])
    #expect(kind(f.projects) == .link)
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: f.projects.path) == plainPath(f.driveProjects))
    #expect(kind(f.driveProjects.appending(path: "app/main.swift")) == .file)
    #expect(kind(f.driveProjects.appending(path: "My App č/README.md")) == .file)
    #expect(kind(f.driveProjects.appending(path: "app/current")) == .link)
    #expect(kind(f.projects.appending(path: "My App č/README.md")) == .file)  // reachable through the link
    #expect(kind(f.backup.appending(path: "app/main.swift")) == .file)
    #expect(kind(f.backup.appending(path: "My App č/README.md")) == .file)

    let all = try await f.store.all()
    #expect(all.count == 1)
    #expect(all.first?.id == record.id)
    #expect(record.state == .awaitingConfirmation)
    #expect(record.targetId == "projects")
    #expect(record.sourcePath == plainPath(f.projects))
    #expect(record.destinationPath == "Projects")
    #expect(record.backupPath == plainPath(f.backup))
    #expect(record.driveVolumeUUID == "U1" && record.driveName == "T7")
    #expect(record.sizeBytes > 0)
    #expect(try await f.journal.current() == nil)

    let marker = try Data(contentsOf: f.driveRoot.root.appending(path: "Headroom/.headroom.json"))
    let json = try JSONSerialization.jsonObject(with: marker) as! [String: [[String: String]]]
    #expect(json["relocations"] == [["id": record.id.uuidString, "targetId": "projects"]])
}

@Test func relocatesSourceNamedWithSpacesAndUnicode() async throws {
    let f = Fixture(); defer { f.remove() }
    f.home.file("My Work č/My App č/main.swift", bytes: 500)
    let source = f.home.root.appending(path: "My Work č")

    let events = try await collect(await f.relocator.relocate(target: target("projects"), source: source, drive: f.drive()))

    guard case .finished(let record) = events.last else { Issue.record("no finished event"); return }
    let dest = f.driveRoot.root.appending(path: "My Work č")
    #expect(record.destinationPath == "My Work č")
    #expect(kind(source) == .link)
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: source.path(percentEncoded: false)) == plainPath(dest))
    #expect(kind(dest.appending(path: "My App č/main.swift")) == .file)
    #expect(kind(f.home.root.appending(path: ".My Work č.headroom-backup/My App č/main.swift")) == .file)
    #expect(record.backupPath == plainPath(f.home.root.appending(path: ".My Work č.headroom-backup")))
}

@Test func sourceGivenInOtherLetterCaseKeepsFinderName() async throws {
    let f = Fixture(); defer { f.remove() }
    f.makeProjects()
    let lower = f.home.root.appending(path: "projects/")

    let events = try await collect(await f.relocator.relocate(target: target("projects"), source: lower, drive: f.drive()))

    guard case .finished(let record) = events.last else { Issue.record("no finished event"); return }
    #expect(record.sourcePath == plainPath(f.projects))
    #expect(record.destinationPath == "Projects")
    #expect(record.backupPath == plainPath(f.backup))
    let names = try FileManager.default.contentsOfDirectory(atPath: f.home.root.path(percentEncoded: false))
    #expect(names.contains("Projects") && names.contains(".Projects.headroom-backup"))
    #expect(!names.contains("projects"))
    #expect(try FileManager.default.contentsOfDirectory(atPath: f.driveRoot.root.path(percentEncoded: false)).contains("Projects"))
    #expect(kind(f.projects) == .link)
}

@Test func relocatesCacheTargetIntoHeadroomFolder() async throws {
    let f = Fixture(); defer { f.remove() }
    f.home.file(".npm/_cacache/index", bytes: 300)
    let source = f.home.root.appending(path: ".npm")

    let events = try await collect(await f.relocator.relocate(target: target("npm"), source: source, drive: f.drive()))

    guard case .finished(let record) = events.last else { Issue.record("no finished event"); return }
    #expect(record.destinationPath == "Headroom/npm")
    #expect(kind(f.driveRoot.root.appending(path: "Headroom/npm/_cacache/index")) == .file)
    #expect(kind(source) == .link)
    #expect(kind(f.home.root.appending(path: "..npm.headroom-backup/_cacache/index")) == .file)
}

// MARK: Preconditions

@Test func preconditionsReported() async throws {
    let f = Fixture(apps: FakeApps(runningNow: [xcode]), space: FakeSpace(bytes: 1)); defer { f.remove() }
    f.makeProjects()
    f.driveRoot.dir("Projects")
    let measured = try await SizeCalculator().measure(f.projects)

    let failures = await f.relocator.preconditionFailures(target: target("projects"), source: f.projects, drive: f.drive())

    #expect(failures == [.destinationExists,
                         .insufficientSpace(needed: measured.allocatedBytes + ByteUnits.spaceMargin, available: 1),
                         .appsRunning([xcode])])
}

@Test func refusesLinkAsSource() async throws {
    let f = Fixture(); defer { f.remove() }
    f.home.file("Real/a.txt", bytes: 10)
    f.home.link("Projects", to: f.home.root.appending(path: "Real"))

    #expect(await f.relocator.preconditionFailures(target: target("projects"), source: f.projects, drive: f.drive()) == [.sourceNotRealFolder])
    await #expect(throws: RelocationFailure.sourceNotRealFolder) {
        try await collect(await f.relocator.relocate(target: target("projects"), source: f.projects, drive: f.drive()))
    }
    #expect(f.copier.copies == 0)
    #expect(kind(f.driveProjects) == .missing)
}

@Test func refusesProtectedSourceAndHome() async throws {
    let f = Fixture(); defer { f.remove() }
    f.home.file("Documents/a.txt", bytes: 10)
    let documents = f.home.root.appending(path: "Documents")
    #expect(await f.relocator.preconditionFailures(target: target("projects"), source: documents, drive: f.drive()) == [.protectedSource])
    #expect(await f.relocator.preconditionFailures(target: target("projects"), source: f.home.root, drive: f.drive()) == [.protectedSource])
}

@Test func backupExistsRefusedBeforeCopying() async throws {
    let f = Fixture(); defer { f.remove() }
    f.makeProjects()
    f.home.file(".Projects.headroom-backup/old.txt", bytes: 10)

    #expect(await f.relocator.preconditionFailures(target: target("projects"), source: f.projects, drive: f.drive()) == [.backupExists])
    await #expect(throws: RelocationFailure.backupExists) {
        try await collect(await f.relocator.relocate(target: target("projects"), source: f.projects, drive: f.drive()))
    }
    #expect(f.copier.copies == 0)
    #expect(kind(f.driveProjects) == .missing)
    #expect(kind(f.projects) == .folder)
    #expect(kind(f.backup.appending(path: "old.txt")) == .file)
    #expect(try await f.journal.current() == nil)
}

@Test func reportsGradleSimulatorsAndDrive() async throws {
    let runner = FakeRunner([
        "/usr/bin/pgrep": ProcessResult(exitCode: 0, stdout: "123\n", stderr: ""),
        "/usr/bin/xcrun": ProcessResult(exitCode: 0, stdout: #"{"devices":{"iOS 18":[{"name":"iPhone","state":"Booted"}]}}"#, stderr: ""),
    ])
    let f = Fixture(runner: runner); defer { f.remove() }
    f.home.file(".gradle/caches/a", bytes: 10)
    f.home.file("Library/Developer/CoreSimulator/Devices/x", bytes: 10)

    let gradle = await f.relocator.preconditionFailures(target: target("gradle"), source: f.home.root.appending(path: ".gradle"), drive: f.drive(format: .exfat))
    #expect(gradle == [.gradleDaemonsRunning, .driveNotSuitable])
    #expect(runner.calls.contains(["/usr/bin/pgrep", "-f", "GradleDaemon"]))

    let sims = await f.relocator.preconditionFailures(target: target("simulator.devices"),
                                                      source: f.home.root.appending(path: "Library/Developer/CoreSimulator/Devices"),
                                                      drive: f.drive(mounted: false))
    #expect(sims == [.simulatorsBooted, .driveNotConnected])
    #expect(runner.calls.contains(["/usr/bin/xcrun", "simctl", "list", "devices", "booted", "-j"]))

    // Neither check runs for a target that does not need it.
    let before = runner.calls.count
    f.home.file(".npm/a", bytes: 10)
    #expect(await f.relocator.preconditionFailures(target: target("npm"), source: f.home.root.appending(path: ".npm"), drive: f.drive()) == [])
    #expect(runner.calls.count == before)
}

// MARK: Failures keep the source

@Test func verificationFailureLeavesSourceUntouched() async throws {
    let copier = FakeCopier { _, dest in try FileManager.default.removeItem(at: dest.appending(path: "app/main.swift")) }
    let f = Fixture(copier: copier); defer { f.remove() }
    f.makeProjects()

    await #expect(throws: VerificationMismatch(field: "files", source: 2, copy: 1)) {
        try await collect(await f.relocator.relocate(target: target("projects"), source: f.projects, drive: f.drive()))
    }
    #expect(kind(f.projects) == .folder)
    #expect(kind(f.projects.appending(path: "app/main.swift")) == .file)
    #expect(kind(f.projects.appending(path: "My App č/README.md")) == .file)
    #expect(kind(f.driveProjects) == .missing)
    #expect(kind(f.backup) == .missing)
    #expect(try await f.store.all().isEmpty)
    #expect(try await f.journal.current() == nil)
}

@Test func driveGoneDuringCopy() async throws {
    let driveFolder = LockedURL()
    let copier = FakeCopier { _, _ in
        try FileManager.default.removeItem(at: driveFolder.value!)
        throw Unplugged()
    }
    let f = Fixture(copier: copier); defer { f.remove() }
    driveFolder.value = f.driveRoot.root
    f.makeProjects()

    await #expect(throws: Unplugged.self) {
        try await collect(await f.relocator.relocate(target: target("projects"), source: f.projects, drive: f.drive()))
    }
    #expect(kind(f.driveRoot.root) == .missing)
    #expect(kind(f.projects) == .folder)
    #expect(kind(f.projects.appending(path: "app/main.swift")) == .file)
    #expect(kind(f.projects.appending(path: "My App č/README.md")) == .file)
    #expect(kind(f.backup) == .missing)
    #expect(try await f.store.all().isEmpty)
    #expect(try await f.journal.current() == nil)
}

@Test func cancellingDuringCopyRemovesPartialCopy() async throws {
    let started = AsyncStream<Void>.makeStream()
    let copier = FakeCopier { _, _ in
        started.continuation.yield()
        try await Task.sleep(for: .seconds(30))
    }
    let f = Fixture(copier: copier); defer { f.remove() }
    f.makeProjects()

    let stream = await f.relocator.relocate(target: target("projects"), source: f.projects, drive: f.drive())
    let consumer = Task { try await collect(stream) }
    var signals = started.stream.makeAsyncIterator()
    _ = await signals.next()
    #expect(kind(f.driveProjects) == .folder)  // the partial copy exists
    consumer.cancel()
    _ = await consumer.result

    // Cleanup runs in the relocator's own task; wait for it.
    for _ in 0..<500 {
        let pending = (try? await f.journal.current()) != nil
        if kind(f.driveProjects) == .missing && !pending { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(kind(f.driveProjects) == .missing)
    #expect(try await f.journal.current() == nil)
    #expect(kind(f.projects) == .folder)
    #expect(kind(f.projects.appending(path: "app/main.swift")) == .file)
    #expect(kind(f.backup) == .missing)
    #expect(try await f.store.all().isEmpty)
}

@Test func failedLinkCreationRollsBackToOriginalFolder() async throws {
    let f = Fixture(makeLink: { _, _ in throw LinkFailed() }); defer { f.remove() }
    f.makeProjects()

    await #expect(throws: LinkFailed.self) {
        try await collect(await f.relocator.relocate(target: target("projects"), source: f.projects, drive: f.drive()))
    }
    #expect(kind(f.projects) == .folder)
    #expect(kind(f.projects.appending(path: "app/main.swift")) == .file)
    #expect(kind(f.projects.appending(path: "app/current")) == .link)
    #expect(kind(f.projects.appending(path: "My App č/README.md")) == .file)
    #expect(kind(f.backup) == .missing)
    #expect(kind(f.driveProjects) == .missing)
    #expect(try await f.store.all().isEmpty)
    #expect(try await f.journal.current() == nil)
}

@Test func refusesWhileAnotherOperationIsJournaled() async throws {
    let f = Fixture(); defer { f.remove() }
    f.makeProjects()
    let pending = JournalEntry(operation: .relocate, relocationId: UUID(), phase: .sourceMoved, source: "/s", destination: "/d",
                               driveVolumeUUID: "U9", backup: "/b")
    try await f.journal.begin(pending)

    await #expect(throws: JournalError.entryExists) {
        try await collect(await f.relocator.relocate(target: target("projects"), source: f.projects, drive: f.drive()))
    }
    #expect(f.copier.copies == 0)
    #expect(kind(f.projects) == .folder)
    #expect(try await f.journal.current() == pending)  // the other operation's entry is kept for recovery
}

// MARK: Confirm, undo, restore

@Test func deleteBackupActivates() async throws {
    let f = Fixture(); defer { f.remove() }
    f.makeProjects()
    let record = try await f.relocateProjects()

    try await f.relocator.deleteBackup(record.id)

    #expect(kind(f.backup) == .missing)
    let stored = try await f.store.all()
    #expect(stored.count == 1)
    #expect(stored.first?.state == .active)
    #expect(stored.first?.backupPath == nil)
    #expect(kind(f.projects) == .link)
    #expect(kind(f.driveProjects.appending(path: "app/main.swift")) == .file)
}

@Test func deleteBackupRefusedWhenDriveCopyUnreachable() async throws {
    let f = Fixture(); defer { f.remove() }
    f.makeProjects()
    let record = try await f.relocateProjects()
    try FileManager.default.removeItem(at: f.driveProjects)

    await #expect(throws: RelocatorError.destinationMissing) { try await f.relocator.deleteBackup(record.id) }
    #expect(kind(f.backup.appending(path: "app/main.swift")) == .file)
    #expect(try await f.store.all().first?.state == .awaitingConfirmation)
}

@Test func undoRestoresOriginal() async throws {
    let f = Fixture(); defer { f.remove() }
    f.makeProjects()
    let record = try await f.relocateProjects()

    try await f.relocator.undo(record.id, drive: f.drive())

    #expect(kind(f.projects) == .folder)
    #expect(kind(f.projects.appending(path: "app/main.swift")) == .file)
    #expect(kind(f.projects.appending(path: "app/current")) == .link)
    #expect(kind(f.projects.appending(path: "My App č/README.md")) == .file)
    #expect(kind(f.backup) == .missing)
    #expect(kind(f.driveProjects) == .missing)
    #expect(try await f.store.all().isEmpty)
    let marker = try Data(contentsOf: f.driveRoot.root.appending(path: "Headroom/.headroom.json"))
    let json = try JSONSerialization.jsonObject(with: marker) as! [String: [[String: String]]]
    #expect(json["relocations"] == [])
}

@Test func undoRefusedWithoutBackup() async throws {
    let f = Fixture(); defer { f.remove() }
    f.makeProjects()
    let record = try await f.relocateProjects()
    try FileManager.default.removeItem(at: f.backup)

    await #expect(throws: RelocatorError.backupMissing) { try await f.relocator.undo(record.id, drive: f.drive()) }
    #expect(kind(f.projects) == .link)
    #expect(kind(f.driveProjects.appending(path: "app/main.swift")) == .file)
    #expect(try await f.store.all().count == 1)
}

@Test func restoreBringsFolderBack() async throws {
    let f = Fixture(); defer { f.remove() }
    f.makeProjects()
    let record = try await f.relocateProjects()
    try await f.relocator.deleteBackup(record.id)
    let active = try #require(try await f.store.all().first)

    let events = try await collect(await f.relocator.restore(record.id, drive: f.drive()))

    #expect(events == [.copying, .verifying, .linking, .finished(active)])
    #expect(kind(f.projects) == .folder)
    #expect(kind(f.projects.appending(path: "app/main.swift")) == .file)
    #expect(kind(f.projects.appending(path: "app/current")) == .link)
    #expect(kind(f.projects.appending(path: "My App č/README.md")) == .file)
    #expect(kind(f.home.root.appending(path: "Projects.headroom-restore")) == .missing)
    #expect(try await f.store.all().isEmpty)
    #expect(try await f.journal.current() == nil)
    #expect(kind(f.driveProjects.appending(path: "app/main.swift")) == .file)  // kept until deleteDriveCopy

    try await f.relocator.deleteDriveCopy(of: active, drive: f.drive())
    #expect(kind(f.driveProjects) == .missing)
    #expect(kind(f.projects.appending(path: "app/main.swift")) == .file)
}

@Test func restoreVerificationFailureKeepsLinkAndDriveCopy() async throws {
    let damage = LockedFlag()
    let copier = FakeCopier { _, dest in
        if damage.value { try FileManager.default.removeItem(at: dest.appending(path: "app/main.swift")) }
    }
    let f = Fixture(copier: copier); defer { f.remove() }
    f.makeProjects()
    let record = try await f.relocateProjects()
    try await f.relocator.deleteBackup(record.id)
    damage.value = true

    await #expect(throws: VerificationMismatch(field: "files", source: 2, copy: 1)) {
        try await collect(await f.relocator.restore(record.id, drive: f.drive()))
    }
    #expect(kind(f.projects) == .link)
    #expect(kind(f.driveProjects.appending(path: "app/main.swift")) == .file)
    #expect(kind(f.home.root.appending(path: "Projects.headroom-restore")) == .missing)
    #expect(try await f.store.all().first?.state == .active)
    #expect(try await f.journal.current() == nil)
}

@Test func restoreChecksSpaceAndApps() async throws {
    let f = Fixture(); defer { f.remove() }
    f.makeProjects()
    let record = try await f.relocateProjects()
    try await f.relocator.deleteBackup(record.id)
    let paths = HomePaths(home: f.home.root)

    let busy = Relocator(paths: paths, store: f.store, journal: f.journal, copier: f.copier, apps: FakeApps(runningNow: [xcode]),
                         runner: f.runner, space: FakeSpace(), sizes: SizeCalculator())
    await #expect(throws: RelocationFailure.appsRunning([xcode])) { try await collect(await busy.restore(record.id, drive: f.drive())) }

    let full = Relocator(paths: paths, store: f.store, journal: f.journal, copier: f.copier, apps: FakeApps(),
                         runner: f.runner, space: FakeSpace(bytes: 5), sizes: SizeCalculator())
    let measured = try await SizeCalculator().measure(f.driveProjects)
    await #expect(throws: RelocationFailure.insufficientSpace(needed: measured.allocatedBytes + ByteUnits.spaceMargin, available: 5)) {
        try await collect(await full.restore(record.id, drive: f.drive()))
    }
    #expect(kind(f.projects) == .link)
    #expect(try await f.store.all().count == 1)
}

@Test func deleteDriveCopyRefusedWhileRelocated() async throws {
    let f = Fixture(); defer { f.remove() }
    f.makeProjects()
    let record = try await f.relocateProjects()
    try await f.relocator.deleteBackup(record.id)

    await #expect(throws: RelocatorError.stillRelocated) { try await f.relocator.deleteDriveCopy(of: record, drive: f.drive()) }
    #expect(kind(f.driveProjects.appending(path: "app/main.swift")) == .file)
}

@Test func stopsDaemonsAndSimulators() async throws {
    let runner = FakeRunner(["/usr/bin/pkill": ProcessResult(exitCode: 0, stdout: "", stderr: "")])
    let f = Fixture(runner: runner); defer { f.remove() }
    try await f.relocator.stopGradleDaemons()
    try await f.relocator.shutDownSimulators()
    #expect(runner.calls == [["/usr/bin/pkill", "-f", "GradleDaemon"], ["/usr/bin/xcrun", "simctl", "shutdown", "all"]])
}

private final class LockedURL: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: URL?
    var value: URL? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = false
    var value: Bool {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
