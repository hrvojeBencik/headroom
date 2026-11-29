import Foundation
import Testing
@testable import HeadroomKit

private func target(_ id: String) -> RelocationTarget { RelocationTarget.all.first { $0.id == id }! }

private func reloc(_ target: String = "npm", dest: String = "Headroom/npm", drive: String = "U1", state: RelocationState = .active) -> Relocation {
    Relocation(targetId: target, sourcePath: "/h/.npm", destinationPath: dest, driveVolumeUUID: drive,
               driveName: "T7", state: state, sizeBytes: 10)
}

private func drive(_ uuid: String, mount: URL?) -> Drive {
    Drive(volumeUUID: uuid, name: "T7", bsdName: "disk4s1", physicalDiskBsdName: "disk4", physicalDiskResolved: true,
          format: .apfs, capacityBytes: 1, freeBytes: 1, mountPath: mount)
}

@Test func targetsMatchSpec() {
    #expect(RelocationTarget.all.map(\.id) == ["projects", "xcode.derived-data", "xcode.archives", "xcode.device-support", "simulator.devices", "android.sdk", "android.avd", "gradle", "pub-cache", "npm", "cocoapods"])
    #expect(target("gradle").extraPrecondition == .gradleDaemonsStopped)
    #expect(target("simulator.devices").extraPrecondition == .simulatorsShutDown)
    #expect(target("projects").sourcePattern == nil)
    #expect(target("simulator.devices").quitFirst == ["com.apple.iphonesimulator", "com.apple.dt.Xcode"])
    #expect(target("npm").quitFirst.isEmpty)
    for t in RelocationTarget.all { for id in t.quitFirst { #expect(KnownApps.names[id] != nil) } }
}

@Test func destinationPaths() {
    #expect(target("projects").destinationRelativePath(source: URL(filePath: "/h/Projects")) == "Projects")
    #expect(target("npm").destinationRelativePath(source: URL(filePath: "/h/.npm")) == "Headroom/npm")
}

@Test func storeRoundTrip() async throws {
    let t = TempHome(); defer { t.remove() }
    let store = RelocationStore(fileURL: t.root.appending(path: "relocations.json"))
    var a = reloc(); let b = reloc("gradle", dest: "Headroom/gradle")
    try await store.upsert(a); try await store.upsert(b)
    a.state = .driveMissing
    try await store.upsert(a)
    #expect(try await store.all().count == 2)
    try await store.remove(id: b.id)
    let all = try await store.all()
    #expect(all.count == 1 && all[0].state == .driveMissing && all[0].id == a.id)
}

@Test func journalPhases() async throws {
    let t = TempHome(); defer { t.remove() }
    let journal = RelocationJournal(fileURL: t.root.appending(path: "journal.json"))
    let e = JournalEntry(operation: .relocate, relocationId: UUID(), phase: .copying, source: "/s", destination: "/d", driveVolumeUUID: "U1", backup: nil)
    await #expect(throws: JournalError.noEntry) { try await journal.advance(to: .verified) }
    try await journal.begin(e)
    await #expect(throws: JournalError.entryExists) { try await journal.begin(e) }
    try await journal.advance(to: .verified)
    #expect(try await journal.current()?.phase == .verified)
    try await journal.clear()
    #expect(try await journal.current() == nil)
    try await journal.clear()
}

@Test func journalEntryDefaultsForOlderFiles() throws {
    let old = #"{"operation":"restore","relocationId":"7A8B7C6D-1111-2222-3333-444455556666","phase":"copying","source":"/h/Projects","destination":"/V/T7/Projects","driveVolumeUUID":"U1","backup":"/h/Projects.headroom-restore"}"#
    let e = try JSONDecoder().decode(JournalEntry.self, from: Data(old.utf8))
    #expect(e.createdPath == "/h/Projects.headroom-restore" && e.preservedPath == "/V/T7/Projects")
    let relocate = JournalEntry(operation: .relocate, relocationId: UUID(), phase: .copying, source: "/h/P", destination: "/V/P",
                                driveVolumeUUID: "U1", backup: "/h/.P.headroom-backup")
    #expect(relocate.createdPath == "/V/P" && relocate.preservedPath == "/h/P")
    let decoded = try JSONDecoder().decode(JournalEntry.self, from: JSONEncoder().encode(relocate))
    #expect(decoded == relocate)
}

@Test func markerWritten() throws {
    let t = TempHome(); defer { t.remove() }
    let mine = reloc(), other = reloc(drive: "U2")
    try RelocationStore.writeMarker([mine, other], driveVolumeUUID: "U1", driveMount: t.root)
    let data = try Data(contentsOf: t.root.appending(path: "Headroom/.headroom.json"))
    let json = try JSONSerialization.jsonObject(with: data) as! [String: [[String: String]]]
    #expect(json["relocations"] == [["id": mine.id.uuidString, "targetId": "npm"]])
}

@Test func zonesForMountedDrive() {
    let t = TempHome(); defer { t.remove() }
    let mount = t.dir("T7"), code = t.dir("T7/Code"), elsewhere = t.dir("Other/Code")
    let r = reloc(), orphan = reloc(drive: "U9")
    let zones = DriveZone.zones(drives: [drive("U1", mount: mount), drive("U2", mount: nil)],
                                relocations: [r, orphan], projectRoots: [code, elsewhere])
    let path = { (u: URL) in u.path(percentEncoded: false).split(separator: "/").joined(separator: "/") }
    #expect(zones.map { "/" + path($0.root) } == ["/" + path(mount) + "/Headroom", "/" + path(mount) + "/Headroom/npm", "/" + path(code)])
    #expect(zones.map(\.kind) == [.headroomFolder, .relocationDestination, .projectRoot])
    #expect(DriveZone.zones(drives: [drive("U2", mount: nil)], relocations: [r], projectRoots: [code]).isEmpty)
}

@Test func destinationPathValidation() {
    for bad in ["../../Applications", "", ".", "/Applications", "Headroom/../..", "Headroom//x", "Headroom/./x", "Headroom/"] {
        #expect(!Relocation.isValidDestinationPath(bad), "\(bad)")
    }
    for good in ["Projects", "Headroom/npm"] { #expect(Relocation.isValidDestinationPath(good)) }
}

@Test func zonesSkipInvalidDestinations() throws {
    let t = TempHome(); defer { t.remove() }
    let mount = t.dir("T7"), outside = t.dir("Outside")
    try FileManager.default.createSymbolicLink(at: mount.appending(path: "Escape"), withDestinationURL: outside)
    let bad = ["../../Applications", "", ".", "/Applications", "Headroom/../..", "Escape"].map { reloc(dest: $0) }
    let good = reloc(dest: "Headroom/npm")
    let zones = DriveZone.zones(drives: [drive("U1", mount: mount)], relocations: bad + [good], projectRoots: [])
    #expect(zones.map(\.kind) == [.headroomFolder, .relocationDestination])
    #expect(zones[1].root.path(percentEncoded: false).hasSuffix("/T7/Headroom/npm"))
}

@Test func storeRejectsInvalidDestination() async throws {
    let t = TempHome(); defer { t.remove() }
    let store = RelocationStore(fileURL: t.root.appending(path: "relocations.json"))
    await #expect(throws: RelocationStoreError.invalidDestination) { try await store.upsert(reloc(dest: "../x")) }
    #expect(try await store.all().isEmpty)
}

@Test func corruptFileThrowsAndRemoveMissingIsNoOp() async throws {
    let t = TempHome(); defer { t.remove() }
    let url = t.root.appending(path: "relocations.json")
    let store = RelocationStore(fileURL: url)
    try await store.upsert(reloc())
    try await store.remove(id: UUID())
    #expect(try await store.all().count == 1)
    try Data("not json".utf8).write(to: url)
    await #expect(throws: (any Error).self) { try await store.all() }
}
