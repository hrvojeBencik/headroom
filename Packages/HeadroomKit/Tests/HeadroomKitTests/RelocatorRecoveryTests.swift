import Foundation
import Testing
@testable import HeadroomKit

// SAFETY (Ruling 5): every test works on a TempHome "home" and a separate TempHome "drive". Each test builds the
// state a kill at some step would leave, writes the journal entry, and runs recovery. No real process runs.

private struct FakeApps: RunningAppChecking {
    func running(among bundleIDs: [String]) -> [RunningApp] { [] }
}

private struct FakeSpace: VolumeSpaceReading {
    func freeSpace(at url: URL) -> FreeSpaceReading? { FreeSpaceReading(bytes: 1_000_000_000_000, volumeID: "V") }
    func freeBytes(at url: URL) -> Int64? { 1_000_000_000_000 }
    func totalBytes(at url: URL) -> Int64? { nil }
}

private struct NoRunner: ProcessRunning {
    func run(_ executable: String, _ arguments: [String], timeout: Duration) async throws -> ProcessResult {
        throw ProcessError.notFound(executable)
    }
}

private struct NoCopier: FolderCopying {
    func copy(from: URL, to: URL) async throws { Issue.record("recovery must not copy") }
}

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

private func plainPath(_ url: URL) -> String {
    var p = url.path(percentEncoded: false)
    while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
    return p
}

private func linkTarget(_ url: URL) -> String? {
    try? FileManager.default.destinationOfSymbolicLink(atPath: url.path(percentEncoded: false))
}

private let created = Date(timeIntervalSince1970: 1_700_000_000)

private struct Fixture {
    let home = TempHome()
    let driveRoot = TempHome()
    let support = TempHome()
    let store: RelocationStore
    let journal: RelocationJournal
    let relocator: Relocator
    let id = UUID()

    init() {
        store = RelocationStore(fileURL: support.root.appending(path: "relocations.json"))
        journal = RelocationJournal(fileURL: support.root.appending(path: "journal.json"))
        relocator = Relocator(paths: HomePaths(home: home.root), store: store, journal: journal, copier: NoCopier(),
                              apps: FakeApps(), runner: NoRunner(), space: FakeSpace(), sizes: SizeCalculator())
    }

    func drive(mounted: Bool = true) -> Drive {
        Drive(volumeUUID: "U1", name: "T7", bsdName: "disk4s1", physicalDiskBsdName: "disk4", physicalDiskResolved: true,
              format: .apfs, capacityBytes: 1, freeBytes: 1, mountPath: mounted ? driveRoot.root : nil)
    }

    /// S, B, D, R and T of the amendment.
    var source: URL { home.root.appending(path: "Projects") }
    var backup: URL { home.root.appending(path: ".Projects.headroom-backup") }
    var dest: URL { driveRoot.root.appending(path: "Projects") }
    var restoreCopy: URL { home.root.appending(path: "Projects.headroom-restore") }
    var tombstone: URL { home.root.appending(path: ".Projects.headroom-repair-tombstone") }

    static let files = ["app/main.swift", "My App č/README.md"]

    /// The test data, in `url` (which must be in home or on the drive).
    func fill(_ url: URL, only: [String] = files) {
        for rel in only {
            let file = url.appending(path: rel)
            try! FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try! Data(count: 100).write(to: file)
        }
    }

    func holdsFiles(_ url: URL) -> Bool { Self.files.allSatisfy { kind(url.appending(path: $0)) == .file } }

    func link(_ url: URL, to target: URL) {
        try! FileManager.default.createSymbolicLink(atPath: plainPath(url), withDestinationPath: plainPath(target))
    }

    func begin(_ operation: JournalOperation, _ phase: JournalPhase) async throws -> JournalEntry {
        let s = plainPath(source), d = plainPath(dest)
        let entry: JournalEntry
        switch operation {
        case .relocate:
            entry = JournalEntry(operation: .relocate, relocationId: id, phase: phase, source: s, destination: d, driveVolumeUUID: "U1",
                                 backup: plainPath(backup), createdPath: d, preservedPath: s)
        case .restore:
            entry = JournalEntry(operation: .restore, relocationId: id, phase: phase, source: s, destination: d, driveVolumeUUID: "U1",
                                 backup: plainPath(restoreCopy), createdPath: plainPath(restoreCopy), preservedPath: d)
        case .repair:
            entry = JournalEntry(operation: .repair, relocationId: id, phase: phase, source: s, destination: d, driveVolumeUUID: "U1",
                                 backup: plainPath(tombstone), createdPath: "", preservedPath: s)
        }
        try await journal.begin(entry)
        return entry
    }

    func record(state: RelocationState, backup: URL? = nil) -> Relocation {
        Relocation(id: id, targetId: "projects", sourcePath: plainPath(source), destinationPath: "Projects", driveVolumeUUID: "U1",
                   driveName: "T7", state: state, sizeBytes: 10, backupPath: backup.map(plainPath), createdAt: created)
    }

    /// The preserved path's data still exists. Relocate: the source folder, at the source or as the backup. Restore: the
    /// drive copy. Repair: the source's files, at the source (folder or link) or as the tombstone.
    func expectPreserved(_ entry: JournalEntry) {
        switch entry.operation {
        case .relocate: #expect(holdsFiles(source) || holdsFiles(backup))
        case .restore: #expect(holdsFiles(dest))
        case .repair: #expect(holdsFiles(source) || holdsFiles(tombstone))
        }
    }

    func remove() { home.remove(); driveRoot.remove(); support.remove() }
}

@Test func nothingToRecover() async throws {
    let f = Fixture(); defer { f.remove() }
    #expect(try await f.relocator.recoverInterrupted(drives: [f.drive()]) == nil)
}

// MARK: Relocate, by phase

@Test(arguments: [JournalPhase.copying, .verified, .sourceMoved, .linked])
func recoversEachPhase(_ phase: JournalPhase) async throws {
    let f = Fixture(); defer { f.remove() }
    // What a kill during each step leaves: the copy partial or whole, then the source renamed, then the link made.
    switch phase {
    case .copying:
        f.fill(f.source)
        f.fill(f.dest, only: ["app/main.swift"])
    case .verified:
        f.fill(f.source)
        f.fill(f.dest)
    case .sourceMoved:
        f.fill(f.backup)
        f.fill(f.dest)
    case .linked:
        f.fill(f.backup)
        f.fill(f.dest)
        f.link(f.source, to: f.dest)
    }
    let entry = try await f.begin(.relocate, phase)

    let message = try await f.relocator.recoverInterrupted(drives: [f.drive()])

    #expect(message?.contains("~/Projects") == true)
    #expect(try await f.journal.current() == nil)
    f.expectPreserved(entry)
    let states = try await f.store.all().map(\.state)
    let original = kind(f.source) == .folder && f.holdsFiles(f.source) && kind(f.dest) == .missing && kind(f.backup) == .missing
        && states.isEmpty
    let linked = kind(f.source) == .link && f.holdsFiles(f.backup) && f.holdsFiles(f.dest) && states == [.awaitingConfirmation]
    #expect(original != linked)
    #expect(linked == (phase == .linked))
}

// MARK: Relocate rules

@Test func relocateRule1SourceIntactDeletesDriveCopy() async throws {
    let f = Fixture(); defer { f.remove() }
    f.fill(f.source)
    f.fill(f.dest)
    let entry = try await f.begin(.relocate, .linked)  // the phase is only a hint: the source was never renamed

    let message = try await f.relocator.recoverInterrupted(drives: [f.drive()])

    #expect(message == "Headroom cancelled an interrupted move of ~/Projects. The folder is unchanged.")
    #expect(kind(f.source) == .folder && f.holdsFiles(f.source))
    #expect(kind(f.dest) == .missing)
    #expect(try await f.journal.current() == nil)
    f.expectPreserved(entry)
}

@Test func relocateRule1KeepsCopyAnotherRelocationUses() async throws {
    let f = Fixture(); defer { f.remove() }
    f.fill(f.source)
    f.fill(f.dest)
    let other = Relocation(targetId: "projects", sourcePath: plainPath(f.home.root.appending(path: "Other")), destinationPath: "Projects",
                           driveVolumeUUID: "U1", driveName: "T7", state: .active, sizeBytes: 1, createdAt: created)
    try await f.store.upsert(other)
    let entry = try await f.begin(.relocate, .verified)

    let message = try await f.relocator.recoverInterrupted(drives: [f.drive()])

    #expect(message?.contains(plainPath(f.dest)) == true)
    #expect(f.holdsFiles(f.dest))
    #expect(try await f.journal.current() == nil)
    f.expectPreserved(entry)
}

@Test func relocateRule2LinkedKeepsEverythingAndAddsRecord() async throws {
    let f = Fixture(); defer { f.remove() }
    f.fill(f.backup)
    f.fill(f.dest)
    f.link(f.source, to: f.dest)
    let entry = try await f.begin(.relocate, .sourceMoved)

    let message = try await f.relocator.recoverInterrupted(drives: [f.drive()])

    #expect(message == "Headroom finished an interrupted move of ~/Projects. Check it before deleting the backup.")
    #expect(kind(f.source) == .link && linkTarget(f.source) == plainPath(f.dest))
    #expect(f.holdsFiles(f.backup) && f.holdsFiles(f.dest))
    let all = try await f.store.all()
    #expect(all.count == 1)
    let r = try #require(all.first)
    #expect(r.id == f.id && r.targetId == "projects" && r.destinationPath == "Projects" && r.state == .awaitingConfirmation)
    #expect(r.backupPath == plainPath(f.backup) && r.sourcePath == plainPath(f.source) && r.driveName == "T7" && r.sizeBytes > 0)
    #expect(try await f.journal.current() == nil)
    f.expectPreserved(entry)
}

@Test func relocateRule2KeepsExistingRecordAndInfersCacheTarget() async throws {
    let f = Fixture(); defer { f.remove() }
    // A cache target: ~/.npm → <drive>/Headroom/npm.
    let source = f.home.root.appending(path: ".npm"), backup = f.home.root.appending(path: "..npm.headroom-backup")
    let dest = f.driveRoot.root.appending(path: "Headroom/npm")
    f.fill(backup)
    f.fill(dest)
    f.link(source, to: dest)
    try await f.journal.begin(JournalEntry(operation: .relocate, relocationId: f.id, phase: .linked, source: plainPath(source),
                                           destination: plainPath(dest), driveVolumeUUID: "U1", backup: plainPath(backup)))

    _ = try await f.relocator.recoverInterrupted(drives: [f.drive()])

    let r = try #require(try await f.store.all().first)
    #expect(r.targetId == "npm" && r.destinationPath == "Headroom/npm" && r.backupPath == plainPath(backup))
    #expect(f.holdsFiles(backup) && f.holdsFiles(dest))

    // With a record already saved, it is left as it is.
    var existing = r
    existing.driveName = "Renamed"
    try await f.store.upsert(existing)
    try await f.journal.begin(JournalEntry(operation: .relocate, relocationId: f.id, phase: .linked, source: plainPath(source),
                                           destination: plainPath(dest), driveVolumeUUID: "U1", backup: plainPath(backup)))
    _ = try await f.relocator.recoverInterrupted(drives: [f.drive()])
    #expect(try await f.store.all() == [existing])
    #expect(try await f.journal.current() == nil)
}

@Test func relocateRule3RenamesBackupBackAndDeletesCopy() async throws {
    let f = Fixture(); defer { f.remove() }
    f.fill(f.backup)
    f.fill(f.dest)
    f.link(f.source, to: f.driveRoot.root.appending(path: "Gone"))  // a dangling link
    let entry = try await f.begin(.relocate, .linked)

    let message = try await f.relocator.recoverInterrupted(drives: [f.drive()])

    #expect(message == "Headroom undid an interrupted move of ~/Projects. The folder is back in place.")
    #expect(kind(f.source) == .folder && f.holdsFiles(f.source))
    #expect(kind(f.backup) == .missing)
    #expect(kind(f.dest) == .missing)
    #expect(try await f.store.all().isEmpty)
    #expect(try await f.journal.current() == nil)
    f.expectPreserved(entry)
}

@Test func driveNotMountedDuringRecoveryLeavesDriveUntouched() async throws {
    let f = Fixture(); defer { f.remove() }
    // Killed after linking; the drive (mounted at ".../T7") is unplugged before the next launch, so the link dangles.
    let mounted = f.driveRoot.root.appending(path: "T7")
    let dest = mounted.appending(path: "Projects")
    f.fill(f.backup)
    f.fill(dest)
    f.link(f.source, to: dest)
    let entry = JournalEntry(operation: .relocate, relocationId: f.id, phase: .linked, source: plainPath(f.source),
                             destination: plainPath(dest), driveVolumeUUID: "U1", backup: plainPath(f.backup))
    try await f.journal.begin(entry)
    // Unplug: the drive's files move out of reach, and no drive with the UUID is mounted.
    let offline = f.driveRoot.root.appending(path: "T7-offline")
    try FileManager.default.moveItem(at: mounted, to: offline)
    let driveBefore = try FileManager.default.subpathsOfDirectory(atPath: plainPath(offline)).sorted()

    let message = try #require(try await f.relocator.recoverInterrupted(drives: [f.drive(mounted: false)]))

    #expect(kind(f.source) == .folder && f.holdsFiles(f.source))
    #expect(kind(f.backup) == .missing)
    #expect(try FileManager.default.subpathsOfDirectory(atPath: plainPath(offline)).sorted() == driveBefore)
    #expect(message.contains(plainPath(dest)))
    #expect(try await f.journal.current() == nil)
    f.expectPreserved(entry)

    // Same when no drive is known at all, for a kill during the copy.
    let g = Fixture(); defer { g.remove() }
    g.fill(g.source)
    g.fill(g.dest)
    _ = try await g.begin(.relocate, .copying)
    let gMessage = try #require(try await g.relocator.recoverInterrupted(drives: []))
    #expect(g.holdsFiles(g.source) && g.holdsFiles(g.dest))
    #expect(gMessage.contains(plainPath(g.dest)))
    #expect(try await g.journal.current() == nil)
}

@Test func relocateRule4SourceAndBackupMissingKeepsJournal() async throws {
    let f = Fixture(); defer { f.remove() }
    f.fill(f.dest)
    let entry = try await f.begin(.relocate, .sourceMoved)

    let message = try #require(try await f.relocator.recoverInterrupted(drives: [f.drive()]))

    #expect(message.contains("~/Projects") && message.contains("~/.Projects.headroom-backup") && message.contains(plainPath(f.dest)))
    #expect(f.holdsFiles(f.dest))
    #expect(try await f.journal.current() == entry)
}

// MARK: Restore rules

@Test func restoreRule1LinkStillThereDeletesRestoreCopy() async throws {
    let f = Fixture(); defer { f.remove() }
    f.fill(f.dest)
    f.link(f.source, to: f.dest)
    f.fill(f.restoreCopy, only: ["app/main.swift"])
    let record = f.record(state: .active)
    try await f.store.upsert(record)
    let entry = try await f.begin(.restore, .sourceMoved)  // write-ahead: the link was not removed yet

    let message = try await f.relocator.recoverInterrupted(drives: [f.drive()])

    #expect(message == "Headroom cancelled an interrupted move back of ~/Projects. It is still on T7.")
    #expect(kind(f.restoreCopy) == .missing)
    #expect(kind(f.source) == .link && linkTarget(f.source) == plainPath(f.dest))
    #expect(try await f.store.all() == [record])
    #expect(try await f.journal.current() == nil)
    f.expectPreserved(entry)
}

@Test func restoreRule1AfterMountPathChangeUsesRecordDestination() async throws {
    let f = Fixture(); defer { f.remove() }
    // The restore started with the drive at ".../T7"; it is now mounted at ".../T7 1".
    let oldDest = f.driveRoot.root.appending(path: "T7/Projects")
    let mount = f.driveRoot.dir("T7 1")
    let dest = mount.appending(path: "Projects")
    f.fill(dest)
    f.link(f.source, to: oldDest)
    f.fill(f.restoreCopy)
    let record = f.record(state: .active)
    try await f.store.upsert(record)
    let entry = JournalEntry(operation: .restore, relocationId: f.id, phase: .verified, source: plainPath(f.source),
                             destination: plainPath(oldDest), driveVolumeUUID: "U1", backup: plainPath(f.restoreCopy))
    try await f.journal.begin(entry)
    let moved = Drive(volumeUUID: "U1", name: "T7", bsdName: "disk4s1", physicalDiskBsdName: "disk4", physicalDiskResolved: true,
                      format: .apfs, capacityBytes: 1, freeBytes: 1, mountPath: mount)

    let message = try await f.relocator.recoverInterrupted(drives: [moved])

    #expect(message == "Headroom cancelled an interrupted move back of ~/Projects. It is still on T7.")
    #expect(kind(f.restoreCopy) == .missing)
    #expect(linkTarget(f.source) == plainPath(oldDest))  // the health check rewrites it
    #expect(f.holdsFiles(dest))
    #expect(try await f.store.all() == [record])
    #expect(try await f.journal.current() == nil)
}

@Test(arguments: [JournalPhase.sourceMoved, .linked])
func restoreRule2VerifiedCopyIsRenamedIntoPlace(_ phase: JournalPhase) async throws {
    let f = Fixture(); defer { f.remove() }
    f.fill(f.dest)
    f.fill(f.restoreCopy)
    try await f.store.upsert(f.record(state: .active))
    let entry = try await f.begin(.restore, phase)

    let message = try await f.relocator.recoverInterrupted(drives: [f.drive()])

    #expect(message?.hasPrefix("Headroom finished moving ~/Projects back.") == true)
    #expect(kind(f.source) == .folder && f.holdsFiles(f.source))
    #expect(kind(f.restoreCopy) == .missing)
    #expect(f.holdsFiles(f.dest))  // the drive copy stays until deleteDriveCopy
    #expect(try await f.store.all().isEmpty)
    #expect(try await f.journal.current() == nil)
    f.expectPreserved(entry)
}

@Test func restoreRule2EarlyPhaseRelinksAndDeletesCopy() async throws {
    let f = Fixture(); defer { f.remove() }
    f.fill(f.dest)
    f.fill(f.restoreCopy)
    f.link(f.source, to: f.driveRoot.root.appending(path: "Gone"))  // a dangling link
    let record = f.record(state: .active)
    try await f.store.upsert(record)
    let entry = try await f.begin(.restore, .verified)

    let message = try await f.relocator.recoverInterrupted(drives: [f.drive()])

    #expect(message == "Headroom cancelled an interrupted move back of ~/Projects. It is still on T7.")
    #expect(kind(f.source) == .link && linkTarget(f.source) == plainPath(f.dest))
    #expect(kind(f.restoreCopy) == .missing)
    #expect(try await f.store.all() == [record])
    #expect(try await f.journal.current() == nil)
    f.expectPreserved(entry)
}

@Test func restoreRule2EarlyPhaseWithDriveNotMountedKeepsJournal() async throws {
    let f = Fixture(); defer { f.remove() }
    f.fill(f.dest)
    f.fill(f.restoreCopy, only: ["app/main.swift"])
    f.link(f.source, to: f.dest)
    try await f.store.upsert(f.record(state: .active))
    let entry = try await f.begin(.restore, .copying)

    let message = try #require(try await f.relocator.recoverInterrupted(drives: [f.drive(mounted: false)]))

    #expect(message == "Connect T7 to finish recovering the interrupted move back of ~/Projects.")
    #expect(kind(f.restoreCopy) == .folder)
    #expect(kind(f.source) == .link)
    #expect(try await f.journal.current() == entry)
    f.expectPreserved(entry)
}

@Test func restoreRule2EarlyPhaseKeepsCopyWhenDriveCopyIsGone() async throws {
    let f = Fixture(); defer { f.remove() }
    f.fill(f.restoreCopy)
    try await f.store.upsert(f.record(state: .active))
    let entry = try await f.begin(.restore, .verified)

    let message = try #require(try await f.relocator.recoverInterrupted(drives: [f.drive()]))

    #expect(message.contains("~/Projects.headroom-restore"))
    #expect(f.holdsFiles(f.restoreCopy))  // possibly the only copy left
    #expect(try await f.journal.current() == entry)
}

@Test func restoreRule3FinishedRemovesRecord() async throws {
    let f = Fixture(); defer { f.remove() }
    f.fill(f.dest)
    f.fill(f.source)
    try await f.store.upsert(f.record(state: .active))
    let entry = try await f.begin(.restore, .linked)

    let message = try await f.relocator.recoverInterrupted(drives: [f.drive()])

    #expect(message?.hasPrefix("Headroom finished moving ~/Projects back.") == true)
    #expect(kind(f.source) == .folder && f.holdsFiles(f.source))
    #expect(try await f.store.all().isEmpty)
    #expect(try await f.journal.current() == nil)
    f.expectPreserved(entry)
}

@Test func restoreRule4AnythingElseKeepsJournal() async throws {
    let f = Fixture(); defer { f.remove() }
    f.fill(f.dest)
    f.fill(f.source)
    f.fill(f.restoreCopy)
    let record = f.record(state: .active)
    try await f.store.upsert(record)
    let entry = try await f.begin(.restore, .verified)

    let message = try #require(try await f.relocator.recoverInterrupted(drives: [f.drive()]))

    #expect(message.contains("~/Projects") && message.contains("~/Projects.headroom-restore"))
    #expect(f.holdsFiles(f.source) && f.holdsFiles(f.restoreCopy))
    #expect(try await f.store.all() == [record])
    #expect(try await f.journal.current() == entry)
    f.expectPreserved(entry)
}

// MARK: Repair rules

@Test func repairRecoverySourceStillFolder() async throws {
    let f = Fixture(); defer { f.remove() }
    f.fill(f.source)
    f.fill(f.dest, only: ["app/main.swift"])
    let entry = try await f.begin(.repair, .verified)

    let message = try await f.relocator.recoverInterrupted(drives: [f.drive()])

    #expect(message == "Headroom stopped an interrupted repair of ~/Projects. The folder is unchanged.")
    #expect(kind(f.source) == .folder && f.holdsFiles(f.source))
    #expect(kind(f.dest.appending(path: "app/main.swift")) == .file)
    #expect(try await f.journal.current() == nil)
    f.expectPreserved(entry)
}

@Test func repairRecoveryRenamesTombstoneBack() async throws {
    let f = Fixture(); defer { f.remove() }
    f.fill(f.tombstone)
    f.fill(f.dest)
    let entry = try await f.begin(.repair, .sourceMoved)

    let message = try await f.relocator.recoverInterrupted(drives: [f.drive(mounted: false)])

    #expect(message == "Headroom stopped an interrupted repair of ~/Projects. The folder is unchanged.")
    #expect(kind(f.source) == .folder && f.holdsFiles(f.source))
    #expect(kind(f.tombstone) == .missing)
    #expect(f.holdsFiles(f.dest))
    #expect(try await f.journal.current() == nil)
    f.expectPreserved(entry)
}

@Test func repairRecoveryRemovesMergedTombstone() async throws {
    let f = Fixture(); defer { f.remove() }
    f.fill(f.tombstone)
    f.fill(f.dest)
    f.link(f.source, to: f.dest)
    let entry = try await f.begin(.repair, .linked)

    let message = try await f.relocator.recoverInterrupted(drives: [f.drive()])

    #expect(message == "Headroom finished an interrupted repair of ~/Projects.")
    #expect(kind(f.tombstone) == .missing)
    #expect(kind(f.source) == .link && f.holdsFiles(f.source))
    #expect(try await f.journal.current() == nil)
    f.expectPreserved(entry)
}

@Test func repairRecoveryKeepsTombstoneNotInDriveCopy() async throws {
    let f = Fixture(); defer { f.remove() }
    f.fill(f.tombstone)
    f.fill(f.dest, only: ["app/main.swift"])
    f.link(f.source, to: f.dest)
    let entry = try await f.begin(.repair, .linked)

    let message = try #require(try await f.relocator.recoverInterrupted(drives: [f.drive()]))

    #expect(message.contains("~/.Projects.headroom-repair-tombstone"))
    #expect(f.holdsFiles(f.tombstone))
    #expect(try await f.journal.current() == entry)
    f.expectPreserved(entry)
}
