import Foundation
import Testing
@testable import HeadroomKit

// SAFETY (Ruling 5): every test works on a TempHome "home" and a separate TempHome holding fake drive folders.
// Nothing here touches the real home folder or a real drive.

private enum Kind { case missing, folder, link, file }

private func kind(_ url: URL) -> Kind {
    guard let type = try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))[.type] as? FileAttributeType
    else { return .missing }
    switch type {
    case .typeSymbolicLink: return .link
    case .typeDirectory: return .folder
    default: return .file
    }
}

private func linkTarget(_ url: URL) throws -> String {
    try FileManager.default.destinationOfSymbolicLink(atPath: url.path(percentEncoded: false))
}

private func plainPath(_ url: URL) -> String {
    var p = url.path(percentEncoded: false)
    while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
    return p
}

private struct FakeApps: RunningAppChecking {
    var runningNow: [RunningApp] = []
    func running(among bundleIDs: [String]) -> [RunningApp] { runningNow.filter { bundleIDs.contains($0.bundleID) } }
}

/// pgrep finds nothing and no simulator is booted, unless `results` says otherwise.
private struct FakeRunner: ProcessRunning {
    var results: [String: ProcessResult] = [:]
    func run(_ executable: String, _ arguments: [String], timeout: Duration) async throws -> ProcessResult {
        if let r = results[executable] { return r }
        switch executable {
        case "/usr/bin/pgrep": return ProcessResult(exitCode: 1, stdout: "", stderr: "")
        case "/usr/bin/xcrun": return ProcessResult(exitCode: 0, stdout: #"{"devices":{}}"#, stderr: "")
        default: throw ProcessError.notFound(executable)
        }
    }
}

private let xcode = RunningApp(bundleID: "com.apple.dt.Xcode", name: "Xcode")

private struct Fixture {
    let home = TempHome()
    /// Holds the fake drive folders ("T7", "T7 1"), outside home.
    let volumes = TempHome()
    let support = TempHome()
    let store: RelocationStore
    let journal: RelocationJournal
    let checker: RelocationHealthChecker

    init(apps: FakeApps = FakeApps(), runner: FakeRunner = FakeRunner(),
         afterLink: @escaping @Sendable (URL) throws -> Void = { _ in }) {
        store = RelocationStore(fileURL: support.root.appending(path: "relocations.json"))
        journal = RelocationJournal(fileURL: support.root.appending(path: "journal.json"))
        checker = RelocationHealthChecker(home: home.root, store: store, journal: journal, apps: apps, runner: runner,
                                          afterLink: afterLink)
    }

    var projects: URL { home.root.appending(path: "Projects") }
    var tombstone: URL { home.root.appending(path: ".Projects.headroom-repair-tombstone") }

    func projectsRecord() -> Relocation {
        Relocation(targetId: "projects", sourcePath: plainPath(projects), destinationPath: "Projects", driveVolumeUUID: "U1",
                   driveName: "T7", state: .broken, sizeBytes: 10, createdAt: Date(timeIntervalSince1970: 1_700_000_000))
    }

    /// The drive folder `name` under `volumes`, created.
    func mount(_ name: String = "T7") -> URL { volumes.dir(name) }

    func drive(at mount: URL?, uuid: String = "U1") -> Drive {
        Drive(volumeUUID: uuid, name: "T7", bsdName: "disk4s1", physicalDiskBsdName: "disk4", physicalDiskResolved: true,
              format: .apfs, capacityBytes: 1, freeBytes: 1, mountPath: mount)
    }

    var npm: URL { home.root.appending(path: ".npm") }

    func record(source: URL? = nil, destination: String = "Headroom/npm", state: RelocationState = .active,
                backup: String? = nil) -> Relocation {
        Relocation(targetId: "npm", sourcePath: plainPath(source ?? npm), destinationPath: destination, driveVolumeUUID: "U1",
                   driveName: "T7", state: state, sizeBytes: 10, backupPath: backup,
                   createdAt: Date(timeIntervalSince1970: 1_700_000_000))
    }

    func remove() { home.remove(); volumes.remove(); support.remove() }
}

// MARK: Evaluate

@Test func stateMatrix() throws {
    let f = Fixture(); defer { f.remove() }
    let mount = f.mount()
    let dest = mount.appending(path: "Headroom/npm")
    f.volumes.file("T7/Headroom/npm/index", bytes: 10)
    let drive = f.drive(at: mount)

    // Drive missing: no mounted drive with the UUID, whatever the source is.
    f.home.link(".npm", to: dest)
    #expect(f.checker.evaluate(f.record(), drives: []) == .driveMissing)
    #expect(f.checker.evaluate(f.record(), drives: [f.drive(at: nil)]) == .driveMissing)
    #expect(f.checker.evaluate(f.record(), drives: [f.drive(at: mount, uuid: "OTHER")]) == .driveMissing)

    // Active, and awaiting confirmation while the record holds a backup.
    #expect(f.checker.evaluate(f.record(), drives: [drive]) == .active)
    #expect(f.checker.evaluate(f.record(backup: plainPath(f.home.root.appending(path: "..npm.headroom-backup"))),
                               drives: [drive]) == .awaitingConfirmation)

    // Destination missing: the link is there, the drive folder is not.
    let projects = f.home.link("Projects", to: mount.appending(path: "Projects"))
    #expect(f.checker.evaluate(f.record(source: projects, destination: "Projects"), drives: [drive]) == .destinationMissing)

    // Broken: a real folder replaced the link.
    f.home.file("Library/Caches/CocoaPods/a", bytes: 1)
    let pods = f.home.root.appending(path: "Library/Caches/CocoaPods")
    f.volumes.dir("T7/Headroom/cocoapods")
    #expect(f.checker.evaluate(f.record(source: pods, destination: "Headroom/cocoapods"), drives: [drive]) == .broken)

    // evaluate only reads.
    #expect(try linkTarget(f.npm) == plainPath(dest))
    #expect(kind(pods) == .folder)
}

@Test func linkToAnotherFolderOutsideHomeIsBroken() throws {
    let f = Fixture(); defer { f.remove() }
    let mount = f.mount()
    f.volumes.file("T7/Headroom/npm/index", bytes: 10)
    let elsewhere = f.volumes.dir("Elsewhere")
    f.home.link(".npm", to: elsewhere)

    #expect(f.checker.evaluate(f.record(), drives: [f.drive(at: mount)]) == .broken)
}

// MARK: Check and link rewrite

@Test func rewritesLinkAfterMountPathChange() async throws {
    let f = Fixture(); defer { f.remove() }
    // The link was made when the drive was mounted at ".../T7"; macOS now mounts it at ".../T7 1".
    let oldDest = f.volumes.root.appending(path: "T7/Headroom/npm")
    let mount = f.mount("T7 1")
    f.volumes.file("T7 1/Headroom/npm/index", bytes: 10)
    f.home.link(".npm", to: oldDest)
    let record = f.record(state: .driveMissing)
    try await f.store.upsert(record)

    let reports = try await f.checker.check([record], drives: [f.drive(at: mount)]).reports

    #expect(reports == [HealthReport(relocationId: record.id, state: .active, linkRewritten: true)])
    #expect(kind(f.npm) == .link)
    #expect(try linkTarget(f.npm) == plainPath(mount.appending(path: "Headroom/npm")))
    #expect(kind(f.npm.appending(path: "index")) == .file)
    #expect(try await f.store.all().first?.state == .active)
}

@Test func doesNotRewriteWhenDestinationMissing() async throws {
    let f = Fixture(); defer { f.remove() }
    let oldDest = f.volumes.root.appending(path: "T7/Headroom/npm")
    let mount = f.mount("T7 1")
    f.home.link(".npm", to: oldDest)
    let record = f.record()
    try await f.store.upsert(record)

    let reports = try await f.checker.check([record], drives: [f.drive(at: mount)]).reports

    #expect(reports == [HealthReport(relocationId: record.id, state: .destinationMissing, linkRewritten: false)])
    #expect(try linkTarget(f.npm) == plainPath(oldDest))  // the dangling link is left alone
    #expect(try await f.store.all().first?.state == .destinationMissing)
}

@Test func checkPersistsOnlyChangedStatesAndKeepsOtherFields() async throws {
    let f = Fixture(); defer { f.remove() }
    let mount = f.mount()
    f.volumes.file("T7/Headroom/npm/index", bytes: 10)
    f.home.link(".npm", to: mount.appending(path: "Headroom/npm"))
    let record = f.record(state: .active)
    try await f.store.upsert(record)

    let unchanged = try await f.checker.check([record], drives: [f.drive(at: mount)]).reports
    #expect(unchanged == [HealthReport(relocationId: record.id, state: .active, linkRewritten: false)])

    let unplugged = try await f.checker.check([record], drives: []).reports
    #expect(unplugged == [HealthReport(relocationId: record.id, state: .driveMissing, linkRewritten: false)])
    var expected = record
    expected.state = .driveMissing
    #expect(try await f.store.all() == [expected])
}

@Test func checkLeavesRelocationWithOperationInFlightAlone() async throws {
    let f = Fixture(); defer { f.remove() }
    let oldDest = f.volumes.root.appending(path: "T7/Headroom/npm")
    let mount = f.mount("T7 1")
    f.volumes.file("T7 1/Headroom/npm/index", bytes: 10)
    f.home.link(".npm", to: oldDest)
    let record = f.record(state: .active)
    try await f.store.upsert(record)
    try await f.journal.begin(JournalEntry(operation: .restore, relocationId: record.id, phase: .copying,
                                           source: plainPath(f.npm), destination: plainPath(oldDest), driveVolumeUUID: "U1",
                                           backup: plainPath(f.npm) + ".headroom-restore"))

    let reports = try await f.checker.check([record], drives: [f.drive(at: mount)]).reports

    #expect(reports == [HealthReport(relocationId: record.id, state: .active, linkRewritten: false)])
    #expect(try linkTarget(f.npm) == plainPath(oldDest))
    #expect(try await f.store.all() == [record])
}

// MARK: Repair

@Test func repairMergesWithoutOverwritingNewer() async throws {
    let f = Fixture(); defer { f.remove() }
    let mount = f.mount()
    let dest = mount.appending(path: "Projects")
    let old = Date(timeIntervalSince1970: 1_700_000_000)
    let newer = Date(timeIntervalSince1970: 1_700_100_000)
    // The drive copy holds the newer a.txt (20 bytes); the folder that replaced the link has an older a.txt (5 bytes),
    // a new file, a new folder, an older copy of a file the drive also has, and a link.
    f.volumes.file("T7/Projects/a.txt", bytes: 20, modified: newer)
    f.volumes.file("T7/Projects/kept.txt", bytes: 3, modified: newer)
    f.home.file("Projects/a.txt", bytes: 5, modified: old)
    f.home.file("Projects/new.txt", bytes: 7, modified: old)
    f.home.file("Projects/My App č/main.swift", bytes: 9, modified: old)
    f.home.file("Projects/b.txt", bytes: 4, modified: newer)
    f.volumes.file("T7/Projects/b.txt", bytes: 2, modified: old)
    f.home.link("Projects/current", to: URL(filePath: "a.txt"))
    f.home.file("Shared/big.bin", bytes: 50)
    f.home.link("Projects/shared", to: f.home.root.appending(path: "Shared"))  // a folder link: copied, never followed
    let projects = f.home.root.appending(path: "Projects")
    let record = Relocation(targetId: "projects", sourcePath: plainPath(projects), destinationPath: "Projects",
                            driveVolumeUUID: "U1", driveName: "T7", state: .broken, sizeBytes: 10)
    try await f.store.upsert(record)

    let outcome = try await f.checker.repair(record, drive: f.drive(at: mount))

    #expect(outcome == .done)
    let size = { (url: URL) in (try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))[.size] as? Int) }
    #expect(try size(dest.appending(path: "a.txt")) == 20)  // the newer drive file is kept
    #expect(try size(dest.appending(path: "b.txt")) == 4)  // the older drive file is replaced
    #expect(try size(dest.appending(path: "new.txt")) == 7)
    #expect(try size(dest.appending(path: "My App č/main.swift")) == 9)
    #expect(try size(dest.appending(path: "kept.txt")) == 3)
    #expect(kind(dest.appending(path: "current")) == .link)
    #expect(kind(dest.appending(path: "shared")) == .link)
    #expect(kind(f.home.root.appending(path: "Shared/big.bin")) == .file)
    #expect(kind(projects) == .link)
    #expect(try linkTarget(projects) == plainPath(dest))
    #expect(kind(f.home.root.appending(path: ".Projects.headroom-repair-tombstone")) == .missing)
    #expect(try await f.journal.current() == nil)
    #expect(try await f.store.all().first?.state == .active)
    // No temporary files are left in the drive copy.
    let names = try FileManager.default.contentsOfDirectory(atPath: dest.path(percentEncoded: false)).sorted()
    #expect(names == ["My App č", "a.txt", "b.txt", "current", "kept.txt", "new.txt", "shared"])
}

@Test func repairRefusesWhenTombstoneExists() async throws {
    let f = Fixture(); defer { f.remove() }
    let mount = f.mount()
    f.volumes.dir("T7/Projects")
    f.home.file("Projects/a.txt", bytes: 5)
    f.home.file(".Projects.headroom-repair-tombstone/x", bytes: 1)
    let projects = f.home.root.appending(path: "Projects")
    let record = Relocation(targetId: "projects", sourcePath: plainPath(projects), destinationPath: "Projects",
                            driveVolumeUUID: "U1", driveName: "T7", state: .broken, sizeBytes: 10)

    await #expect(throws: RelocatorError.tombstoneExists(plainPath(f.home.root.appending(path: ".Projects.headroom-repair-tombstone")))) {
        try await f.checker.repair(record, drive: f.drive(at: mount))
    }
    #expect(kind(projects.appending(path: "a.txt")) == .file)
    #expect(kind(mount.appending(path: "Projects/a.txt")) == .missing)
    #expect(try await f.journal.current() == nil)
}

@Test func repairRefusesConflictAndKeepsSource() async throws {
    let f = Fixture(); defer { f.remove() }
    let mount = f.mount()
    f.volumes.dir("T7/Projects/a.txt")  // a folder where the source has a file
    f.home.file("Projects/a.txt", bytes: 5)
    let projects = f.home.root.appending(path: "Projects")
    let record = Relocation(targetId: "projects", sourcePath: plainPath(projects), destinationPath: "Projects",
                            driveVolumeUUID: "U1", driveName: "T7", state: .broken, sizeBytes: 10)

    await #expect(throws: RepairError.self) { try await f.checker.repair(record, drive: f.drive(at: mount)) }
    #expect(kind(projects) == .folder)
    #expect(kind(projects.appending(path: "a.txt")) == .file)
    #expect(try await f.journal.current() == nil)
}

// MARK: Repair safety (fix round 1)

@Test func repairRefusesWhileTargetToolsRun() async throws {
    let f = Fixture(apps: FakeApps(runningNow: [xcode])); defer { f.remove() }
    let mount = f.mount()
    f.volumes.file("T7/Projects/a.txt", bytes: 2)
    f.home.file("Projects/new.txt", bytes: 5)

    await #expect(throws: RelocationFailure.appsRunning([xcode])) {
        try await f.checker.repair(f.projectsRecord(), drive: f.drive(at: mount))
    }
    #expect(kind(f.projects) == .folder && kind(f.projects.appending(path: "new.txt")) == .file)
    #expect(kind(mount.appending(path: "Projects/new.txt")) == .missing)
    #expect(try await f.journal.current() == nil)
}

@Test func repairRefusesWhileGradleDaemonsRun() async throws {
    let f = Fixture(runner: FakeRunner(results: ["/usr/bin/pgrep": ProcessResult(exitCode: 0, stdout: "1\n", stderr: "")]))
    defer { f.remove() }
    let mount = f.mount()
    f.volumes.dir("T7/Headroom/gradle")
    f.home.file(".gradle/caches/x", bytes: 5)
    let gradle = f.home.root.appending(path: ".gradle")
    let record = Relocation(targetId: "gradle", sourcePath: plainPath(gradle), destinationPath: "Headroom/gradle",
                            driveVolumeUUID: "U1", driveName: "T7", state: .broken, sizeBytes: 10)

    await #expect(throws: RelocationFailure.gradleDaemonsRunning) { try await f.checker.repair(record, drive: f.drive(at: mount)) }
    #expect(kind(gradle) == .folder)
    #expect(kind(mount.appending(path: "Headroom/gradle/caches")) == .missing)
}

@Test func repairKeepsTombstoneWrittenAfterVerification() async throws {
    // A late write lands in the folder after the merge was verified; it is now in the tombstone only.
    let f = Fixture(afterLink: { tombstone in
        try Data(count: 11).write(to: tombstone.appending(path: "late.txt"))
    })
    defer { f.remove() }
    let mount = f.mount()
    f.volumes.dir("T7/Projects")
    f.home.file("Projects/a.txt", bytes: 5)

    let outcome = try await f.checker.repair(f.projectsRecord(), drive: f.drive(at: mount))

    #expect(outcome == .leftover(path: plainPath(f.tombstone)))
    #expect(kind(f.tombstone.appending(path: "late.txt")) == .file)
    #expect(kind(f.tombstone.appending(path: "a.txt")) == .file)
    #expect(kind(f.projects) == .link)
    #expect(kind(mount.appending(path: "Projects/a.txt")) == .file)
    #expect(try await f.journal.current() == nil)
}

@Test func repairKeepsTombstoneWhenSameSecondFileDiffersInSize() async throws {
    // Same modification second, different size: the merge keeps the drive's file, so the folder's file is not merged.
    let f = Fixture(); defer { f.remove() }
    let mount = f.mount()
    let when = Date(timeIntervalSince1970: 1_700_000_000)
    f.volumes.file("T7/Projects/a.txt", bytes: 20, modified: when)
    f.home.file("Projects/a.txt", bytes: 5, modified: when)

    let outcome = try await f.checker.repair(f.projectsRecord(), drive: f.drive(at: mount))

    #expect(outcome == .leftover(path: plainPath(f.tombstone)))
    let size = { (url: URL) in (try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))[.size] as? Int) }
    #expect(try size(f.tombstone.appending(path: "a.txt")) == 5)
    #expect(try size(mount.appending(path: "Projects/a.txt")) == 20)
    #expect(kind(f.projects) == .link)
    #expect(try await f.journal.current() == nil)
}

// MARK: Rewrite conditions and check results (fix round 1)

@Test func linkToAnotherFolderInHomeIsBrokenNotRewritten() async throws {
    let f = Fixture(); defer { f.remove() }
    let mount = f.mount()
    f.volumes.file("T7/Headroom/npm/index", bytes: 10)
    let other = f.home.dir("Other")
    f.home.link(".npm", to: other)
    let record = f.record()
    try await f.store.upsert(record)

    let result = try await f.checker.check([record], drives: [f.drive(at: mount)])

    #expect(result.reports == [HealthReport(relocationId: record.id, state: .broken, linkRewritten: false)])
    #expect(try linkTarget(f.npm) == plainPath(other))
}

@Test func rewritesExistingTargetEndingInDestinationPath() async throws {
    let f = Fixture(); defer { f.remove() }
    // The link leads to an existing ".../Headroom/npm" the guard lets Headroom unlink from (here inside home).
    let oldDest = f.home.dir("OldMount/Headroom/npm")
    let mount = f.mount("T7 1")
    f.volumes.file("T7 1/Headroom/npm/index", bytes: 10)
    f.home.link(".npm", to: oldDest)
    let record = f.record()

    let result = try await f.checker.check([record], drives: [f.drive(at: mount)])

    #expect(result.reports == [HealthReport(relocationId: record.id, state: .active, linkRewritten: true)])
    #expect(try linkTarget(f.npm) == plainPath(mount.appending(path: "Headroom/npm")))
    #expect(kind(oldDest) == .folder)
}

@Test func existingTargetOutsideHomeAndZonesIsBroken() async throws {
    let f = Fixture(); defer { f.remove() }
    // Another volume now sits at the old mount path with its own Headroom/npm: the guard refuses, nothing changes.
    let oldDest = f.volumes.dir("T7/Headroom/npm")
    let mount = f.mount("T7 1")
    f.volumes.file("T7 1/Headroom/npm/index", bytes: 10)
    f.home.link(".npm", to: oldDest)
    let record = f.record()

    let result = try await f.checker.check([record], drives: [f.drive(at: mount)])

    #expect(result.reports == [HealthReport(relocationId: record.id, state: .broken, linkRewritten: false)])
    #expect(try linkTarget(f.npm) == plainPath(oldDest))
}

@Test func unreadableJournalSkipsRewritesButSavesStates() async throws {
    let f = Fixture(); defer { f.remove() }
    let mount = f.mount("T7 1")
    f.volumes.file("T7 1/Headroom/npm/index", bytes: 10)
    let oldDest = f.volumes.root.appending(path: "T7/Headroom/npm")
    f.home.link(".npm", to: oldDest)
    let record = f.record(state: .active)
    try await f.store.upsert(record)
    try Data("not json".utf8).write(to: f.support.root.appending(path: "journal.json"))

    let result = try await f.checker.check([record], drives: [f.drive(at: mount)])

    #expect(result.journalUnreadable)
    #expect(result.reports == [HealthReport(relocationId: record.id, state: .broken, linkRewritten: false)])
    #expect(try linkTarget(f.npm) == plainPath(oldDest))
    #expect(try await f.store.all().first?.state == .broken)
}

@Test func checkContinuesPastFailedRewrite() async throws {
    let f = Fixture(); defer { f.remove() }
    let mount = f.mount("T7 1")
    f.volumes.file("T7 1/Headroom/npm/index", bytes: 10)
    // The link sits in a folder that cannot be written, so it cannot be removed.
    let locked = f.home.dir("locked")
    let source = f.home.link("locked/.npm", to: f.volumes.root.appending(path: "T7/Headroom/npm"))
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path(percentEncoded: false))
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path(percentEncoded: false)) }
    let failing = f.record(source: source, state: .active)
    let unplugged = Relocation(targetId: "npm", sourcePath: plainPath(f.npm), destinationPath: "Headroom/npm", driveVolumeUUID: "U2",
                               driveName: "Other", state: .active, sizeBytes: 1, createdAt: Date(timeIntervalSince1970: 1_700_000_000))
    try await f.store.upsert(failing)
    try await f.store.upsert(unplugged)

    let result = try await f.checker.check([failing, unplugged], drives: [f.drive(at: mount)])

    #expect(result.rewriteFailures == [failing.id])
    #expect(result.reports == [HealthReport(relocationId: failing.id, state: .broken, linkRewritten: false),
                               HealthReport(relocationId: unplugged.id, state: .driveMissing, linkRewritten: false)])
    #expect(try linkTarget(source) == plainPath(f.volumes.root.appending(path: "T7/Headroom/npm")))
    #expect(try await f.store.all().map(\.state) == [.broken, .driveMissing])
}
