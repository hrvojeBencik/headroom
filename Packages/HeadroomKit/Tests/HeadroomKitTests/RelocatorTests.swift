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

private func mismatch(_ body: () async throws -> Void) async -> VerificationMismatch? {
    do { try await body() } catch let m as VerificationMismatch { return m } catch {}
    return nil
}

/// A rename that fails for one source path and renames for real otherwise.
private func failingRename(from blocked: @escaping @Sendable () -> URL?) -> @Sendable (URL, URL) throws -> Void {
    { from, to in
        if let b = blocked(), plainPath(from) == plainPath(b) { throw RenameFailed() }
        try Relocator.renameExclusive(from, to)
    }
}

private struct RenameFailed: Error {}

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
         runner: FakeRunner = FakeRunner(), makeLink: (@Sendable (URL, URL) throws -> Void)? = nil,
         rename: (@Sendable (URL, URL) throws -> Void)? = nil) {
        store = RelocationStore(fileURL: support.root.appending(path: "relocations.json"))
        journal = RelocationJournal(fileURL: support.root.appending(path: "journal.json"))
        self.runner = runner
        self.copier = copier
        let paths = HomePaths(home: home.root)
        relocator = Relocator(paths: paths, store: store, journal: journal, copier: copier, apps: apps, runner: runner,
                              space: space, sizes: SizeCalculator(), makeLink: makeLink ?? Relocator.createLink,
                              rename: rename ?? Relocator.renameExclusive)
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

    /// Another relocator on the same home, store and journal, seeing different running apps and processes.
    func relocator(apps: FakeApps = FakeApps(), runner: FakeRunner = FakeRunner()) -> Relocator {
        Relocator(paths: HomePaths(home: home.root), store: store, journal: journal, copier: copier, apps: apps, runner: runner,
                  space: FakeSpace(), sizes: SizeCalculator())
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

    let m = await mismatch { _ = try await collect(await f.relocator.relocate(target: target("projects"), source: f.projects, drive: f.drive())) }
    #expect(m?.differences.first == .init(field: "files", source: 2, copy: 1))
    #expect(m?.fields.contains("bytes") == true)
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

    let m = await mismatch { _ = try await collect(await f.relocator.restore(record.id, drive: f.drive())) }
    #expect(m?.differences.first == .init(field: "files", source: 2, copy: 1))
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

// MARK: Fix round 1 (Rulings 15, 16)

/// Clears `uchg` on everything under `roots`, so TempHome cleanup can remove it.
private func unlock(_ roots: [URL]) {
    for root in roots {
        let all = [root] + ((FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.allObjects as? [URL]) ?? [])
        for url in all { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: url.path(percentEncoded: false)) }
    }
}

private func lock(_ url: URL) throws {
    try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: url.path(percentEncoded: false))
}

private func journalPhase(_ file: URL) -> JournalPhase? {
    (try? JSONFileStore<JournalEntry>(fileURL: file).load())??.phase
}

@Test func partialDeleteBackupThenUndoKeepsDriveCopy() async throws {
    let f = Fixture(); defer { f.remove() }
    defer { unlock([f.home.root]) }
    f.makeProjects()
    let record = try await f.relocateProjects()
    try lock(f.backup.appending(path: "app/main.swift"))

    let tombstone = f.home.root.appending(path: ".Projects.headroom-deleting")
    let outcome = try await f.relocator.deleteBackup(record.id)

    #expect(outcome == .leftover(path: plainPath(tombstone)))
    #expect(kind(f.backup) == .missing)  // never a partial backup the record points to
    #expect(kind(tombstone.appending(path: "app/main.swift")) == .file)
    let stored = try await f.store.all()
    #expect(stored.first?.state == .active && stored.first?.backupPath == nil)
    await #expect(throws: RelocatorError.wrongState(.active)) { try await f.relocator.undo(record.id, drive: f.drive()) }
    #expect(kind(f.projects) == .link)
    #expect(kind(f.driveProjects.appending(path: "app/main.swift")) == .file)
    #expect(kind(f.driveProjects.appending(path: "My App č/README.md")) == .file)
}

@Test func undoRefusedWhenFileAddedThroughLink() async throws {
    let f = Fixture(); defer { f.remove() }
    f.makeProjects()
    let record = try await f.relocateProjects()
    f.home.file("Projects/app/new.swift", bytes: 10)  // written onto the drive through the link

    await #expect(throws: RelocatorError.driveCopyChanged) { try await f.relocator.undo(record.id, drive: f.drive()) }
    #expect(kind(f.projects) == .link)
    #expect(kind(f.driveProjects.appending(path: "app/new.swift")) == .file)
    #expect(kind(f.backup.appending(path: "app/main.swift")) == .file)
    #expect(try await f.store.all().count == 1)
}

@Test func undoRefusedWhenFileEditedThroughLink() async throws {
    let f = Fixture(); defer { f.remove() }
    f.makeProjects()
    let record = try await f.relocateProjects()
    // Same name and size, newer content: only the modification time tells.
    f.home.file("Projects/app/main.swift", bytes: 1_000, modified: Date().addingTimeInterval(120))

    await #expect(throws: RelocatorError.driveCopyChanged) { try await f.relocator.undo(record.id, drive: f.drive()) }
    #expect(kind(f.projects) == .link)
    #expect(kind(f.driveProjects.appending(path: "app/main.swift")) == .file)
    #expect(try await f.store.all().count == 1)
}

@Test func undoCompletesAfterCrashBetweenUnlinkAndRename() async throws {
    let f = Fixture(); defer { f.remove() }
    f.makeProjects()
    let record = try await f.relocateProjects()
    #expect(unlink(f.projects.path(percentEncoded: false)) == 0)  // the first Undo stopped here

    try await f.relocator.undo(record.id, drive: f.drive())

    #expect(kind(f.projects) == .folder)
    #expect(kind(f.projects.appending(path: "app/main.swift")) == .file)
    #expect(kind(f.backup) == .missing)
    #expect(kind(f.driveProjects) == .missing)
    #expect(try await f.store.all().isEmpty)
}

@Test func journalPhaseIsWrittenBeforeEachStep() async throws {
    let journalFile = LockedURL()
    let seen = LockedPhases()
    let copier = FakeCopier { _, _ in seen.append(journalPhase(journalFile.value!)) }
    let f = Fixture(copier: copier, makeLink: { link, target in
        seen.append(journalPhase(journalFile.value!))
        try Relocator.createLink(link, target)
    }, rename: { from, to in
        seen.append(journalPhase(journalFile.value!))
        try Relocator.renameExclusive(from, to)
    })
    defer { f.remove() }
    journalFile.value = f.support.root.appending(path: "journal.json")
    f.makeProjects()

    _ = try await f.relocateProjects()

    #expect(seen.value == [.copying, .sourceMoved, .linked])
}

@Test func rollbackKeepsJournalWhenCopyCannotBeRemoved() async throws {
    let copier = FakeCopier { _, dest in try lock(dest.appending(path: "app/main.swift")) }
    let f = Fixture(copier: copier, makeLink: { _, _ in throw LinkFailed() }); defer { f.remove() }
    defer { unlock([f.driveRoot.root]) }
    f.makeProjects()

    await #expect(throws: LinkFailed.self) {
        try await collect(await f.relocator.relocate(target: target("projects"), source: f.projects, drive: f.drive()))
    }
    #expect(kind(f.projects) == .folder)
    #expect(kind(f.projects.appending(path: "app/main.swift")) == .file)
    #expect(kind(f.backup) == .missing)
    #expect(try await f.store.all().isEmpty)
    #expect(try await f.journal.current() != nil)  // recovery still knows about the leftover copy
}

@Test func failedDiscardBeforeRenameKeepsJournal() async throws {
    let copier = FakeCopier { _, dest in
        try lock(dest.appending(path: "app/main.swift"))
        try FileManager.default.removeItem(at: dest.appending(path: "My App č/README.md"))
    }
    let f = Fixture(copier: copier); defer { f.remove() }
    defer { unlock([f.driveRoot.root]) }
    f.makeProjects()

    let m = await mismatch { _ = try await collect(await f.relocator.relocate(target: target("projects"), source: f.projects, drive: f.drive())) }
    #expect(m?.differences.first == .init(field: "files", source: 2, copy: 1))
    #expect(kind(f.projects) == .folder)
    #expect(kind(f.projects.appending(path: "My App č/README.md")) == .file)
    #expect(kind(f.backup) == .missing)
    #expect(kind(f.driveProjects.appending(path: "app/main.swift")) == .file)  // the locked leftover
    #expect(try await f.journal.current()?.createdPath == plainPath(f.driveProjects))
}

@Test func simctlFailureCountsAsBooted() async throws {
    let runner = FakeRunner(["/usr/bin/xcrun": ProcessResult(exitCode: 72, stdout: "", stderr: "unable to find utility")])
    let f = Fixture(runner: runner); defer { f.remove() }
    f.home.file("Library/Developer/CoreSimulator/Devices/x", bytes: 10)
    let failures = await f.relocator.preconditionFailures(target: target("simulator.devices"),
                                                          source: f.home.root.appending(path: "Library/Developer/CoreSimulator/Devices"),
                                                          drive: f.drive())
    #expect(failures == [.simulatorsBooted])
}

@Test func driveGoneDuringRestoreCopy() async throws {
    let unplug = LockedURL()
    let copier = FakeCopier { _, _ in
        if let root = unplug.value { try FileManager.default.removeItem(at: root); throw Unplugged() }
    }
    let f = Fixture(copier: copier); defer { f.remove() }
    f.makeProjects()
    let record = try await f.relocateProjects()
    try await f.relocator.deleteBackup(record.id)
    unplug.value = f.driveRoot.root

    await #expect(throws: Unplugged.self) { try await collect(await f.relocator.restore(record.id, drive: f.drive())) }
    #expect(kind(f.projects) == .link)
    #expect(kind(f.home.root.appending(path: "Projects.headroom-restore")) == .missing)
    #expect(try await f.store.all().first?.state == .active)
    #expect(try await f.journal.current() == nil)
}

private final class LockedPhases: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [JournalPhase?] = []
    var value: [JournalPhase?] { lock.withLock { stored } }
    func append(_ p: JournalPhase?) { lock.withLock { stored.append(p) } }
}

@Test func undoRefusedWhenBackupIncomplete() async throws {
    let f = Fixture(); defer { f.remove() }
    f.makeProjects()
    let record = try await f.relocateProjects()
    try FileManager.default.removeItem(at: f.backup.appending(path: "app/main.swift"))  // a gutted backup

    await #expect(throws: RelocatorError.driveCopyChanged) { try await f.relocator.undo(record.id, drive: f.drive()) }
    #expect(kind(f.projects) == .link)
    #expect(kind(f.driveProjects.appending(path: "app/main.swift")) == .file)
    #expect(try await f.store.all().count == 1)
}

@Test func journalRecordsCreatedAndPreservedPaths() async throws {
    let journalFile = LockedURL()
    let entries = LockedEntries()
    let copier = FakeCopier { _, _ in entries.append(try JSONFileStore<JournalEntry>(fileURL: journalFile.value!).load()) }
    let f = Fixture(copier: copier); defer { f.remove() }
    journalFile.value = f.support.root.appending(path: "journal.json")
    f.makeProjects()
    let record = try await f.relocateProjects()
    try await f.relocator.deleteBackup(record.id)
    _ = try await collect(await f.relocator.restore(record.id, drive: f.drive()))

    let relocate = try #require(entries.value.first ?? nil), restore = try #require(entries.value.last ?? nil)
    #expect(relocate.operation == .relocate)
    #expect(relocate.createdPath == plainPath(f.driveProjects) && relocate.preservedPath == plainPath(f.projects))
    #expect(restore.operation == .restore)
    #expect(restore.createdPath == plainPath(f.projects) + ".headroom-restore" && restore.preservedPath == plainPath(f.driveProjects))
}

@Test func rollbackRenameBackFailureKeepsJournalAndRelinks() async throws {
    let blocked = LockedURL()
    let links = LockedCount()
    let f = Fixture(makeLink: { link, target in
        links.increment()
        if links.value == 1 { throw LinkFailed() }  // the relocation's link fails; the rollback's relink works
        try Relocator.createLink(link, target)
    }, rename: failingRename { blocked.value })
    defer { f.remove() }
    blocked.value = f.backup  // renaming the backup back fails
    f.makeProjects()

    await #expect(throws: LinkFailed.self) {
        try await collect(await f.relocator.relocate(target: target("projects"), source: f.projects, drive: f.drive()))
    }
    #expect(kind(f.projects) == .link)
    #expect(kind(f.projects.appending(path: "app/main.swift")) == .file)  // reachable on the verified drive copy
    #expect(kind(f.backup.appending(path: "app/main.swift")) == .file)
    #expect(kind(f.driveProjects.appending(path: "app/main.swift")) == .file)
    let entry = try await f.journal.current()
    #expect(entry?.phase == .linked)
    #expect(entry?.backup == plainPath(f.backup))
}

@Test func undoRenameFailureRelinks() async throws {
    let blocked = LockedURL()
    let f = Fixture(rename: failingRename { blocked.value }); defer { f.remove() }
    f.makeProjects()
    let record = try await f.relocateProjects()
    blocked.value = f.backup

    await #expect(throws: RenameFailed.self) { try await f.relocator.undo(record.id, drive: f.drive()) }
    #expect(kind(f.projects) == .link)
    #expect(kind(f.projects.appending(path: "app/main.swift")) == .file)
    #expect(kind(f.backup.appending(path: "app/main.swift")) == .file)
    #expect(kind(f.driveProjects.appending(path: "app/main.swift")) == .file)
    #expect(try await f.store.all().first?.state == .awaitingConfirmation)

    blocked.value = nil  // and a retry now completes
    try await f.relocator.undo(record.id, drive: f.drive())
    #expect(kind(f.projects) == .folder)
    #expect(try await f.store.all().isEmpty)
}

@Test func restoreRenameFailureRelinks() async throws {
    let blocked = LockedURL()
    let f = Fixture(rename: failingRename { blocked.value }); defer { f.remove() }
    f.makeProjects()
    let record = try await f.relocateProjects()
    try await f.relocator.deleteBackup(record.id)
    blocked.value = f.home.root.appending(path: "Projects.headroom-restore")

    await #expect(throws: RenameFailed.self) { try await collect(await f.relocator.restore(record.id, drive: f.drive())) }
    #expect(kind(f.projects) == .link)
    #expect(kind(f.projects.appending(path: "app/main.swift")) == .file)
    #expect(kind(f.home.root.appending(path: "Projects.headroom-restore")) == .missing)
    #expect(kind(f.driveProjects.appending(path: "app/main.swift")) == .file)
    #expect(try await f.store.all().first?.state == .active)
    #expect(try await f.journal.current() == nil)
}

private final class LockedEntries: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [JournalEntry?] = []
    var value: [JournalEntry?] { lock.withLock { stored } }
    func append(_ e: JournalEntry?) { lock.withLock { stored.append(e) } }
}

private final class LockedCount: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = 0
    var value: Int { lock.withLock { stored } }
    func increment() { lock.withLock { stored += 1 } }
}

@Test func undoAllowsFinderDSStoreOnDriveCopy() async throws {
    let f = Fixture(); defer { f.remove() }
    f.makeProjects()
    let record = try await f.relocateProjects()
    f.home.file("Projects/.DS_Store", bytes: 6_148)  // Finder opened ~/Projects, writing onto the drive

    try await f.relocator.undo(record.id, drive: f.drive())
    #expect(kind(f.projects) == .folder)
    #expect(kind(f.projects.appending(path: "app/main.swift")) == .file)
    #expect(kind(f.driveProjects) == .missing)
    #expect(try await f.store.all().isEmpty)
}

@Test func undoCompletesAfterCrashAfterRenameBack() async throws {
    let f = Fixture(); defer { f.remove() }
    f.makeProjects()
    let record = try await f.relocateProjects()
    // The first Undo removed the link and renamed the backup back, then stopped.
    #expect(unlink(f.projects.path(percentEncoded: false)) == 0)
    try FileManager.default.moveItem(at: f.backup, to: f.projects)

    try await f.relocator.undo(record.id, drive: f.drive())

    #expect(kind(f.projects) == .folder)
    #expect(kind(f.projects.appending(path: "app/main.swift")) == .file)
    #expect(kind(f.driveProjects) == .missing)
    #expect(try await f.store.all().isEmpty)
}

@Test func undoTailRefusedWhenDriveCopyDiffers() async throws {
    let f = Fixture(); defer { f.remove() }
    f.makeProjects()
    let record = try await f.relocateProjects()
    #expect(unlink(f.projects.path(percentEncoded: false)) == 0)
    try FileManager.default.moveItem(at: f.backup, to: f.projects)
    f.driveRoot.file("Projects/app/only-on-drive.swift", bytes: 10)

    await #expect(throws: RelocatorError.driveCopyChanged) { try await f.relocator.undo(record.id, drive: f.drive()) }
    #expect(kind(f.projects.appending(path: "app/main.swift")) == .file)
    #expect(kind(f.driveProjects.appending(path: "app/only-on-drive.swift")) == .file)
    #expect(try await f.store.all().count == 1)
}

// MARK: Fix round 2 (Ruling 18, tombstone safety)

@Test func undoRefusedWhileQuitFirstAppRuns() async throws {
    let f = Fixture(); defer { f.remove() }
    f.makeProjects()
    let record = try await f.relocateProjects()
    let busy = f.relocator(apps: FakeApps(runningNow: [xcode]))

    await #expect(throws: RelocationFailure.appsRunning([xcode])) { try await busy.undo(record.id, drive: f.drive()) }
    #expect(kind(f.projects) == .link)
    #expect(kind(f.backup.appending(path: "app/main.swift")) == .file)
    #expect(kind(f.driveProjects.appending(path: "app/main.swift")) == .file)
    #expect(try await f.store.all().count == 1)
}

@Test func undoRefusedWhileGradleDaemonsRunOrSimulatorsBoot() async throws {
    let f = Fixture(); defer { f.remove() }
    f.home.file(".gradle/caches/a", bytes: 10)
    f.home.file("Library/Developer/CoreSimulator/Devices/d/x", bytes: 10)
    let gradleSource = f.home.root.appending(path: ".gradle")
    let simSource = f.home.root.appending(path: "Library/Developer/CoreSimulator/Devices")
    let gradle = try await collect(await f.relocator.relocate(target: target("gradle"), source: gradleSource, drive: f.drive()))
    let sims = try await collect(await f.relocator.relocate(target: target("simulator.devices"), source: simSource, drive: f.drive()))
    guard case .finished(let g) = gradle.last, case .finished(let s) = sims.last else { Issue.record("no finished event"); return }

    let daemons = f.relocator(runner: FakeRunner(["/usr/bin/pgrep": ProcessResult(exitCode: 0, stdout: "1\n", stderr: "")]))
    await #expect(throws: RelocationFailure.gradleDaemonsRunning) { try await daemons.undo(g.id, drive: f.drive()) }
    let booted = f.relocator(runner: FakeRunner(["/usr/bin/xcrun": ProcessResult(exitCode: 0, stdout: #"{"devices":{"r":[{}]}}"#, stderr: "")]))
    await #expect(throws: RelocationFailure.simulatorsBooted) { try await booted.undo(s.id, drive: f.drive()) }

    #expect(kind(gradleSource) == .link && kind(simSource) == .link)
    #expect(try await f.store.all().count == 2)
}

@Test func deleteBackupRefusesForeignTombstone() async throws {
    let f = Fixture(); defer { f.remove() }
    f.makeProjects()
    let record = try await f.relocateProjects()
    let tombstone = f.home.root.appending(path: ".Projects.headroom-deleting")
    f.home.file(".Projects.headroom-deleting/foreign.txt", bytes: 10)

    await #expect(throws: RelocatorError.tombstoneExists(plainPath(tombstone))) { try await f.relocator.deleteBackup(record.id) }
    #expect(kind(tombstone.appending(path: "foreign.txt")) == .file)
    #expect(kind(f.backup.appending(path: "app/main.swift")) == .file)
    #expect(try await f.store.all().first?.state == .awaitingConfirmation)
}

@Test func deleteBackupRetryAfterCrashBeforeUpsert() async throws {
    let f = Fixture(); defer { f.remove() }
    f.makeProjects()
    let record = try await f.relocateProjects()
    let tombstone = f.home.root.appending(path: ".Projects.headroom-deleting")
    try FileManager.default.moveItem(at: f.backup, to: tombstone)  // the first Delete backup stopped here

    #expect(try await f.relocator.deleteBackup(record.id) == .done)
    #expect(kind(tombstone) == .missing)
    let stored = try await f.store.all()
    #expect(stored.first?.state == .active && stored.first?.backupPath == nil)
}

@Test func deleteBackupRetryRemovesLeftoverTombstone() async throws {
    let f = Fixture(); defer { f.remove() }
    defer { unlock([f.home.root]) }
    f.makeProjects()
    let record = try await f.relocateProjects()
    let tombstone = f.home.root.appending(path: ".Projects.headroom-deleting")
    try lock(f.backup.appending(path: "app/main.swift"))
    #expect(try await f.relocator.deleteBackup(record.id) == .leftover(path: plainPath(tombstone)))

    unlock([tombstone])
    #expect(try await f.relocator.deleteBackup(record.id) == .done)
    #expect(kind(tombstone) == .missing)
    #expect(try await f.store.all().first?.state == .active)
}

// MARK: Final review: exclusive destination folders

/// Plenty of free space; the first reading runs `onRead`, which lands after the precondition checks and before the
/// copy, so it stands in for another process creating a folder in that gap.
private final class RacingSpace: VolumeSpaceReading, @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false
    private let onRead: @Sendable () -> Void
    init(onRead: @escaping @Sendable () -> Void) { self.onRead = onRead }
    func freeSpace(at url: URL) -> FreeSpaceReading? {
        let first = lock.withLock { () -> Bool in defer { fired = true }; return !fired }
        if first { onRead() }
        return FreeSpaceReading(bytes: 1_000_000_000_000, volumeID: "V")
    }
    func freeBytes(at url: URL) -> Int64? { 1_000_000_000_000 }
    func totalBytes(at url: URL) -> Int64? { nil }
}

@Test func folderAppearingAtDestinationBeforeCopyIsRefusedAndSurvives() async throws {
    let f = Fixture(); defer { f.remove() }
    f.makeProjects()
    let foreign = f.driveProjects.appending(path: "foreign.txt")
    let space = RacingSpace { [foreign] in
        try? FileManager.default.createDirectory(at: foreign.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(count: 10).write(to: foreign)
    }
    let relocator = Relocator(paths: HomePaths(home: f.home.root), store: f.store, journal: f.journal, copier: f.copier,
                              apps: FakeApps(), runner: f.runner, space: space, sizes: SizeCalculator())

    await #expect(throws: RelocationFailure.destinationExists) {
        try await collect(await relocator.relocate(target: target("projects"), source: f.projects, drive: f.drive()))
    }
    #expect(kind(foreign) == .file)
    #expect(f.copier.copies == 0)
    #expect(kind(f.projects.appending(path: "app/main.swift")) == .file)
    #expect(kind(f.backup) == .missing)
    #expect(try await f.store.all().isEmpty)
    #expect(try await f.journal.current() == nil)
}

@Test func folderAppearingAtRestoreCopyBeforeCopyIsRefusedAndSurvives() async throws {
    let f = Fixture(); defer { f.remove() }
    f.makeProjects()
    let record = try await f.relocateProjects()
    try await f.relocator.deleteBackup(record.id)
    let foreign = f.home.root.appending(path: "Projects.headroom-restore/foreign.txt")
    let space = RacingSpace { [foreign] in
        try? FileManager.default.createDirectory(at: foreign.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(count: 10).write(to: foreign)
    }
    let relocator = Relocator(paths: HomePaths(home: f.home.root), store: f.store, journal: f.journal, copier: f.copier,
                              apps: FakeApps(), runner: f.runner, space: space, sizes: SizeCalculator())
    let copiesBefore = f.copier.copies

    await #expect(throws: RelocationFailure.destinationExists) {
        try await collect(await relocator.restore(record.id, drive: f.drive()))
    }
    #expect(kind(foreign) == .file)
    #expect(f.copier.copies == copiesBefore)
    #expect(kind(f.projects) == .link)
    #expect(kind(f.driveProjects.appending(path: "app/main.swift")) == .file)
    #expect(try await f.store.all().first?.state == .active)
    #expect(try await f.journal.current() == nil)
}

@Test func copiesKeepTheRootFolderPermissions() async throws {
    let f = Fixture(); defer { f.remove() }
    f.makeProjects()
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: f.projects.path)
    let record = try await f.relocateProjects()
    let mode = { (url: URL) in (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int) ?? 0 }
    #expect(try mode(f.driveProjects) == 0o700)

    try await f.relocator.deleteBackup(record.id)
    try FileManager.default.setAttributes([.posixPermissions: 0o750], ofItemAtPath: f.driveProjects.path)
    _ = try await collect(await f.relocator.restore(record.id, drive: f.drive()))
    #expect(try mode(f.projects) == 0o750)
}

@Test func restoreRefusedWhileGradleDaemonsRunOrSimulatorsBoot() async throws {
    let f = Fixture(); defer { f.remove() }
    f.home.file(".gradle/caches/a", bytes: 10)
    f.home.file("Library/Developer/CoreSimulator/Devices/d/x", bytes: 10)
    let gradleSource = f.home.root.appending(path: ".gradle")
    let simSource = f.home.root.appending(path: "Library/Developer/CoreSimulator/Devices")
    let gradle = try await collect(await f.relocator.relocate(target: target("gradle"), source: gradleSource, drive: f.drive()))
    let sims = try await collect(await f.relocator.relocate(target: target("simulator.devices"), source: simSource, drive: f.drive()))
    guard case .finished(let g) = gradle.last, case .finished(let s) = sims.last else { Issue.record("no finished event"); return }
    try await f.relocator.deleteBackup(g.id)
    try await f.relocator.deleteBackup(s.id)

    let daemons = f.relocator(runner: FakeRunner(["/usr/bin/pgrep": ProcessResult(exitCode: 0, stdout: "1\n", stderr: "")]))
    await #expect(throws: RelocationFailure.gradleDaemonsRunning) { try await collect(await daemons.restore(g.id, drive: f.drive())) }
    let booted = f.relocator(runner: FakeRunner(["/usr/bin/xcrun": ProcessResult(exitCode: 0, stdout: #"{"devices":{"r":[{}]}}"#, stderr: "")]))
    await #expect(throws: RelocationFailure.simulatorsBooted) { try await collect(await booted.restore(s.id, drive: f.drive())) }

    #expect(kind(gradleSource) == .link && kind(simSource) == .link)
    #expect(try await f.store.all().map(\.state) == [.active, .active])
    #expect(try await f.journal.current() == nil)
}
