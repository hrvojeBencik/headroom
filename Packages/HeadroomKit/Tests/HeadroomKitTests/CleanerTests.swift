import Foundation
import Testing
@testable import HeadroomKit

// SAFETY: every removal in these tests goes through `FakeRemover`, which removes for real only inside the temp home
// and never touches the real Trash. `TrashEmptier` is exercised only with a fake runner.

private enum RemoveCall: Equatable { case trash(URL), delete(URL) }

private struct OutsideTempHome: Error {}

private final class FakeRemover: FileRemoving, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [RemoveCall] = []
    private let root: URL
    private let trashFolder: URL

    init(root: URL) {
        self.root = root
        trashFolder = root.appending(path: ".FakeTrash", directoryHint: .isDirectory)
    }

    var calls: [RemoveCall] { lock.withLock { recorded } }

    func trash(_ url: URL) throws {
        lock.withLock { recorded.append(.trash(url)) }
        try requireInside(url)
        // Never the real Trash: "trashed" items move into a folder inside the temp home.
        try FileManager.default.createDirectory(at: trashFolder, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: url, to: trashFolder.appending(path: UUID().uuidString))
    }

    func delete(_ url: URL) throws {
        lock.withLock { recorded.append(.delete(url)) }
        try requireInside(url)
        try FileManagerRemover().delete(url)
    }

    private func requireInside(_ url: URL) throws {
        let r = root.standardizedFileURL.pathComponents
        let p = url.standardizedFileURL.pathComponents
        guard p.count > r.count, Array(p.prefix(r.count)) == r else { throw OutsideTempHome() }
    }
}

private struct FakeApps: RunningAppChecking {
    var runningNow: [RunningApp] = []
    func running(among bundleIDs: [String]) -> [RunningApp] { runningNow.filter { bundleIDs.contains($0.bundleID) } }
}

/// Returns `values[n]` on the n-th call to `freeBytes` for a URL (the last value once they run out).
private final class FakeSpace: VolumeSpaceReading, @unchecked Sendable {
    private let lock = NSLock()
    private let values: [Int64]
    private var counts: [URL: Int] = [:]
    private var log: [URL] = []

    init(_ values: [Int64] = [0]) { self.values = values }

    var probes: [URL] { lock.withLock { log } }

    func freeBytes(at url: URL) -> Int64? {
        lock.withLock {
            log.append(url)
            let n = counts[url, default: 0]
            counts[url] = n + 1
            return values[min(n, values.count - 1)]
        }
    }

    func totalBytes(at url: URL) -> Int64? { nil }
}

private actor Gate {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false
    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters = []
    }
}

private final class FakeRunner: ProcessRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [[String]] = []
    let results: [String: ProcessResult]
    let gate: Gate?

    init(_ results: [String: ProcessResult] = [:], gate: Gate? = nil) {
        self.results = results
        self.gate = gate
    }

    var calls: [[String]] { lock.withLock { recorded } }

    func run(_ executable: String, _ arguments: [String], timeout: Duration) async throws -> ProcessResult {
        lock.withLock { recorded.append([executable] + arguments) }
        #expect(timeout == .commandTimeout)
        if executable == "slow", let gate { await gate.wait() }
        guard let r = results[executable] else { throw ProcessError.notFound(executable) }
        return r
    }
}

private let catalogJSON = """
{"rules":[
 {"id":"xcode.derived","group":"xcode","name":"x","summary":"","rebuiltBy":"","method":"files",
  "locations":["~/Library/Developer/Xcode/DerivedData/*"],"defaultAction":"delete","checkedByDefault":true,
  "quitFirst":["com.apple.dt.Xcode"]},
 {"id":"general.cache","group":"general","name":"c","summary":"","rebuiltBy":"","method":"files",
  "locations":["~/.cache/*"],"defaultAction":"trash","checkedByDefault":true},
 {"id":"docker.prune","group":"docker","name":"d","summary":"","rebuiltBy":"","method":"command",
  "command":["docker","system","prune"],"sizeCommand":["docker","system","df"],"defaultAction":"run","checkedByDefault":true}
]}
"""

private let xcode = RunningApp(bundleID: "com.apple.dt.Xcode", name: "Xcode")

private struct Fixture {
    let home = TempHome()
    let remover: FakeRemover
    let space: FakeSpace
    let runner: FakeRunner
    let cleaner: Cleaner
    let pathGuard: PathGuard

    init(apps: FakeApps = FakeApps(), space: FakeSpace = FakeSpace(), runner: FakeRunner = FakeRunner()) {
        remover = FakeRemover(root: home.root)
        self.space = space
        self.runner = runner
        cleaner = Cleaner(
            catalog: try! RuleCatalog(data: Data(catalogJSON.utf8)), paths: HomePaths(home: home.root),
            remover: remover, runner: runner, apps: apps, space: space)
        pathGuard = PathGuard(home: home.root, driveZones: [])
    }

    var derivedData: URL { home.root.appending(path: "Library/Developer/Xcode/DerivedData", directoryHint: .isDirectory) }

    /// A ready, checked file finding for a folder inside DerivedData, created on disk with `bytes`.
    func derived(_ name: String, bytes: Int = 1_000, action: CleanAction = .delete, checked: Bool = true,
                 status: FindingStatus = .ready, volume: VolumeRef = .internalDisk) -> Finding {
        home.file("Library/Developer/Xcode/DerivedData/\(name)/data.bin", bytes: bytes)
        return Finding(
            ruleId: "xcode.derived", group: .xcode, path: derivedData.appending(path: name), location: derivedData,
            commandLine: nil, sizeBytes: Int64(bytes), sizeIsUpperBound: false, lastModified: nil, volume: volume,
            action: action, isChecked: checked, status: status)
    }

    func cache(_ name: String, bytes: Int = 1_000, action: CleanAction = .trash) -> Finding {
        let location = home.root.appending(path: ".cache", directoryHint: .isDirectory)
        home.file(".cache/\(name)/data.bin", bytes: bytes)
        return Finding(
            ruleId: "general.cache", group: .general, path: location.appending(path: name), location: location,
            commandLine: nil, sizeBytes: Int64(bytes), sizeIsUpperBound: false, lastModified: nil, volume: .internalDisk,
            action: action, isChecked: true, status: .ready)
    }

    func command(_ line: [String], size: Int64 = 5_000) -> Finding {
        Finding(
            ruleId: "docker.prune", group: .docker, path: nil, location: nil, commandLine: line,
            sizeBytes: size, sizeIsUpperBound: true, lastModified: nil, volume: .internalDisk,
            action: .run, isChecked: true, status: .ready)
    }

    func clean(_ findings: [Finding], onEvent: @escaping @Sendable (CleanEvent) async -> Void = { _ in }) async -> [CleanEvent] {
        var events: [CleanEvent] = []
        for await e in await cleaner.run(findings, guard: pathGuard) {
            events.append(e)
            await onEvent(e)
        }
        return events
    }
}

private func finishedRun(_ events: [CleanEvent]) -> CleanRun? {
    guard case .finished(let run)? = events.last else { return nil }
    return run
}

private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) }

@Suite struct CleanerTests {
    @Test func onlyCheckedReadyFindingsAreProcessed() async throws {
        let f = Fixture(); defer { f.home.remove() }
        let ready = f.derived("A")
        let unchecked = f.derived("B", checked: false)
        let noAccess = f.derived("C", status: .needsAccess)
        let events = await f.clean([ready, unchecked, noAccess])
        #expect(f.remover.calls == [.delete(ready.path!)])
        let run = try #require(finishedRun(events))
        #expect(run.items.count == 1)
        #expect(run.items.first?.result == .removed)
        #expect(run.finishedAt != nil)
        #expect(exists(unchecked.path!) && exists(noAccess.path!))
        #expect(!exists(ready.path!))
    }

    @Test func trashAndDeleteRouteCorrectly() async throws {
        let f = Fixture(); defer { f.home.remove() }
        let toTrash = f.cache("T", bytes: 1_111)
        let toDelete = f.derived("D", bytes: 2_222)
        let run = try #require(finishedRun(await f.clean([toTrash, toDelete])))
        // The checked path itself is removed, never the guard's resolved form.
        #expect(f.remover.calls == [.trash(toTrash.path!), .delete(toDelete.path!)])
        #expect(run.items.map(\.result) == [.removed, .removed])
        #expect(run.items.map(\.action) == [.trash, .delete])
        #expect(run.items[0].path == toTrash.path!.path(percentEncoded: false))
        #expect(run.items[0].ruleId == "general.cache")
        #expect(run.items[0].sizeBytes == 1_111)
        #expect(run.trashedBytes == 1_111)
        #expect(run.freedBytes == 2_222)
    }

    @Test func eventsComeInOrder() async throws {
        let f = Fixture(); defer { f.home.remove() }
        let a = f.derived("A"), b = f.cache("B")
        let events = await f.clean([a, b])
        var shape: [String] = []
        for e in events {
            switch e {
            case .itemStarted(let id): shape.append("start \(id == a.id ? "a" : "b")")
            case .itemFinished(let id, let item): shape.append("finish \(id == a.id ? "a" : "b") \(item.result.rawValue)")
            case .held: shape.append("held")
            case .finished: shape.append("finished")
            }
        }
        #expect(shape == ["start a", "finish a removed", "start b", "finish b removed", "finished"])
    }

    @Test func heldWhenQuitFirstAppRuns() async throws {
        let f = Fixture(apps: FakeApps(runningNow: [xcode, RunningApp(bundleID: "other", name: "Other")]))
        defer { f.home.remove() }
        let held = f.derived("A")
        let free = f.cache("B")
        let events = await f.clean([held, free])
        guard case .held(let ids, let apps)? = events.first else { Issue.record("no held event first"); return }
        #expect(ids == [held.id])
        #expect(apps == [xcode])
        let run = try #require(finishedRun(events))
        #expect(run.items.map(\.result) == [.skipped, .removed])
        #expect(run.items[0].error == "Quit Xcode first")
        #expect(f.remover.calls == [.trash(free.path!)])
        #expect(exists(held.path!))
        // The held finding gets an itemFinished event so the UI can mark it, but no itemStarted.
        let heldFinished = events.contains { if case .itemFinished(let id, let item) = $0 { id == held.id && item.result == .skipped } else { false } }
        let heldStarted = events.contains { if case .itemStarted(let id) = $0 { id == held.id } else { false } }
        #expect(heldFinished && !heldStarted)
    }

    @Test func heldNamesEveryRunningApp() async throws {
        let sim = RunningApp(bundleID: "com.apple.iphonesimulator", name: "Simulator")
        let catalog = """
        {"rules":[{"id":"sim","group":"xcode","name":"s","summary":"","rebuiltBy":"","method":"files",
          "locations":["~/sim/*"],"defaultAction":"delete","checkedByDefault":true,
          "quitFirst":["com.apple.dt.Xcode","com.apple.iphonesimulator"]}]}
        """
        let home = TempHome(); defer { home.remove() }
        let remover = FakeRemover(root: home.root)
        let cleaner = Cleaner(
            catalog: try RuleCatalog(data: Data(catalog.utf8)), paths: HomePaths(home: home.root), remover: remover,
            runner: FakeRunner(), apps: FakeApps(runningNow: [xcode, sim]), space: FakeSpace())
        home.file("sim/X/a.bin", bytes: 10)
        let loc = home.root.appending(path: "sim", directoryHint: .isDirectory)
        let finding = Finding(
            ruleId: "sim", group: .xcode, path: loc.appending(path: "X"), location: loc, commandLine: nil, sizeBytes: 10,
            sizeIsUpperBound: false, lastModified: nil, volume: .internalDisk, action: .delete, isChecked: true, status: .ready)
        var last: CleanRun?
        for await e in await cleaner.run([finding], guard: PathGuard(home: home.root, driveZones: [])) {
            if case .finished(let r) = e { last = r }
        }
        #expect(last?.items.first?.error == "Quit Xcode, Simulator first")
        #expect(remover.calls.isEmpty)
    }

    @Test func projectFindingsAreNeverHeld() async throws {
        let f = Fixture(apps: FakeApps(runningNow: [xcode])); defer { f.home.remove() }
        let project = f.home.dir("code/app")
        let artifact = f.home.file("code/app/node_modules/x.js", bytes: 10).deletingLastPathComponent()
        let finding = Finding(
            ruleId: "projects.node_modules", group: .projects, path: artifact, location: project, commandLine: nil,
            sizeBytes: 10, sizeIsUpperBound: false, lastModified: nil, volume: .internalDisk, action: .delete,
            isChecked: true, status: .ready)
        let events = await f.clean([finding])
        #expect(!events.contains { if case .held = $0 { true } else { false } })
        #expect(finishedRun(events)?.items.first?.result == .removed)
        #expect(!exists(artifact) && exists(project))
    }

    @Test func vanishedPathIsSkippedNotFailed() async throws {
        let f = Fixture(); defer { f.home.remove() }
        let gone = f.derived("A")
        try FileManager.default.removeItem(at: gone.path!) // The user deleted it after the scan.
        let run = try #require(finishedRun(await f.clean([gone])))
        #expect(run.items.first?.result == .skipped)
        #expect(run.items.first?.error == "Already gone")
        #expect(f.remover.calls.isEmpty)
    }

    @Test func guardRefusalFails() async throws {
        let f = Fixture(); defer { f.home.remove() }
        let documents = f.home.dir("Documents")
        let precious = f.home.file("Documents/thesis.txt", bytes: 10)
        let protectedFinding = Finding(
            ruleId: "general.cache", group: .general, path: documents, location: documents, commandLine: nil,
            sizeBytes: 10, sizeIsUpperBound: false, lastModified: nil, volume: .internalDisk, action: .delete,
            isChecked: true, status: .ready)
        let outside = Finding(
            ruleId: "xcode.derived", group: .xcode, path: precious, location: f.derivedData, commandLine: nil,
            sizeBytes: 10, sizeIsUpperBound: false, lastModified: nil, volume: .internalDisk, action: .trash,
            isChecked: true, status: .ready)
        f.home.dir("Library/Developer/Xcode/DerivedData")
        let run = try #require(finishedRun(await f.clean([protectedFinding, outside])))
        #expect(run.items.map(\.result) == [.failed, .failed])
        #expect(run.items.map(\.error) == [
            "Refused: \(f.home.root.path(percentEncoded: false))Documents is a protected folder",
            "Refused: \(precious.path(percentEncoded: false)) is outside the rule's location",
        ])
        #expect(f.remover.calls.isEmpty)
        #expect(exists(documents) && exists(precious))
        #expect(run.freedBytes == 0 && run.trashedBytes == 0)
    }

    @Test func locationThroughMidPathLinkIntoDocumentsIsRefused() async throws {
        let f = Fixture(); defer { f.home.remove() }
        let target = f.home.file("Documents/keep/data.txt", bytes: 10)
        // DerivedData itself is a link into ~/Documents.
        f.home.link("Library/Developer/Xcode/DerivedData", to: f.home.root.appending(path: "Documents"))
        let finding = Finding(
            ruleId: "xcode.derived", group: .xcode, path: f.derivedData.appending(path: "keep"), location: f.derivedData,
            commandLine: nil, sizeBytes: 10, sizeIsUpperBound: false, lastModified: nil, volume: .internalDisk,
            action: .delete, isChecked: true, status: .ready)
        let run = try #require(finishedRun(await f.clean([finding])))
        #expect(run.items.first?.result == .failed)
        #expect(f.remover.calls.isEmpty)
        #expect(exists(target))
    }

    @Test func nilLocationFailsWithoutRemoving() async throws {
        let f = Fixture(); defer { f.home.remove() }
        let base = f.derived("A")
        let finding = Finding(
            ruleId: base.ruleId, group: base.group, path: base.path, location: nil, commandLine: nil,
            sizeBytes: base.sizeBytes, sizeIsUpperBound: false, lastModified: nil, volume: .internalDisk,
            action: .delete, isChecked: true, status: .ready)
        let run = try #require(finishedRun(await f.clean([finding])))
        #expect(run.items.first?.result == .failed)
        #expect(run.items.first?.error == "No location")
        #expect(f.remover.calls.isEmpty)
        #expect(exists(base.path!))
    }

    @Test func linkInsideRemovedFolderLeavesTargetIntact() async throws {
        let f = Fixture(); defer { f.home.remove() }
        let important = f.home.file("important.txt", bytes: 10)
        let folder = f.derived("A")
        f.home.link("Library/Developer/Xcode/DerivedData/A/link", to: important)
        let run = try #require(finishedRun(await f.clean([folder])))
        #expect(run.items.first?.result == .removed)
        #expect(!exists(folder.path!))
        #expect(exists(important))
    }

    @Test func commandRunsWithItsArguments() async throws {
        let runner = FakeRunner(["docker": ProcessResult(exitCode: 0, stdout: "ok", stderr: "")])
        let f = Fixture(runner: runner); defer { f.home.remove() }
        let run = try #require(finishedRun(await f.clean([f.command(["docker", "system", "prune", "-f"], size: 7_000)])))
        #expect(runner.calls == [["docker", "system", "prune", "-f"]])
        #expect(run.items.first?.result == .removed)
        #expect(run.items.first?.path == "docker system prune -f")
        #expect(run.items.first?.action == .run)
        #expect(run.freedBytes == 7_000)
        #expect(f.remover.calls.isEmpty)
    }

    @Test func commandFailureRecordsStderr() async throws {
        let runner = FakeRunner(["docker": ProcessResult(exitCode: 2, stdout: "", stderr: "  boom\n")])
        let f = Fixture(runner: runner); defer { f.home.remove() }
        let run = try #require(finishedRun(await f.clean([f.command(["docker", "system", "prune"])])))
        #expect(run.items.first?.result == .failed)
        #expect(run.items.first?.error == "boom")
        #expect(run.freedBytes == 0)
    }

    @Test func commandStderrIsTrimmedTo500Characters() async throws {
        let runner = FakeRunner(["docker": ProcessResult(exitCode: 1, stdout: "", stderr: String(repeating: "é", count: 900))])
        let f = Fixture(runner: runner); defer { f.home.remove() }
        let run = try #require(finishedRun(await f.clean([f.command(["docker"])])))
        #expect(run.items.first?.error == String(repeating: "é", count: 500))
    }

    @Test func commandThatCannotLaunchFails() async throws {
        let f = Fixture(); defer { f.home.remove() } // FakeRunner with no results throws notFound.
        let run = try #require(finishedRun(await f.clean([f.command(["docker"])])))
        #expect(run.items.first?.result == .failed)
        #expect(run.items.first?.error == "docker not found")
    }

    @Test func stopSkipsRemaining() async throws {
        let gate = Gate()
        let runner = FakeRunner(["slow": ProcessResult(exitCode: 0, stdout: "", stderr: "")], gate: gate)
        let f = Fixture(runner: runner); defer { f.home.remove() }
        let first = f.command(["slow"], size: 100)
        let second = f.derived("A"), third = f.cache("B")
        let cleaner = f.cleaner
        let events = await f.clean([first, second, third]) { event in
            // Stop while the first item is running; it must still finish.
            if case .itemStarted(let id) = event, id == first.id {
                await cleaner.stop()
                await gate.open()
            }
        }
        let run = try #require(finishedRun(events))
        #expect(run.items.map(\.result) == [.removed, .skipped, .skipped])
        #expect(run.items.dropFirst().allSatisfy { $0.error == "Stopped" })
        #expect(run.finishedAt != nil)
        #expect(f.remover.calls.isEmpty)
        #expect(exists(second.path!) && exists(third.path!))
    }

    @Test func stopDoesNotCarryIntoTheNextRun() async throws {
        let f = Fixture(); defer { f.home.remove() }
        await f.cleaner.stop()
        let run = try #require(finishedRun(await f.clean([f.derived("A")])))
        #expect(run.items.first?.result == .removed)
    }

    @Test func measuredFreedUsesVolumeDelta() async throws {
        let space = FakeSpace([10_000_000_000, 13_000_000_000])
        let f = Fixture(space: space); defer { f.home.remove() }
        let run = try #require(finishedRun(await f.clean([f.derived("A"), f.cache("B")])))
        #expect(run.measuredFreedBytes == 3_000_000_000)
        #expect(space.probes == [f.home.root, f.home.root])
    }

    @Test func measuredReadsEachVolumeOnceAndMayBeNegative() async throws {
        let space = FakeSpace([5_000, 4_000])
        let f = Fixture(space: space); defer { f.home.remove() }
        let onInternal = f.derived("A")
        let onDrive = f.derived("B", volume: .drive(uuid: "U1"))
        let onDriveToo = f.derived("C", volume: .drive(uuid: "U1"))
        let run = try #require(finishedRun(await f.clean([onInternal, onDrive, onDriveToo, f.command(["docker"])])))
        #expect(space.probes == [f.home.root, f.derivedData, f.home.root, f.derivedData])
        #expect(run.measuredFreedBytes == -2_000)
    }

    @Test func heldOnlyRunReadsNoVolume() async throws {
        let space = FakeSpace([1, 2])
        let f = Fixture(apps: FakeApps(runningNow: [xcode]), space: space); defer { f.home.remove() }
        let run = try #require(finishedRun(await f.clean([f.derived("A")])))
        #expect(space.probes.isEmpty)
        #expect(run.measuredFreedBytes == 0)
    }

    @Test func fileManagerRemoverDeletesLinksNotTargets() throws {
        let home = TempHome(); defer { home.remove() }
        let target = home.file("keep/data.txt", bytes: 10)
        let folder = home.dir("victim")
        home.link("victim/link", to: target)
        let bare = home.link("bare-link", to: target)
        try FileManagerRemover().delete(folder)
        try FileManagerRemover().delete(bare)
        #expect(!exists(folder))
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: bare.path(percentEncoded: false))) == nil)
        #expect(exists(target))
    }

    @Test func systemVolumeSpaceReadsTempVolume() {
        let home = TempHome(); defer { home.remove() }
        let space = SystemVolumeSpace()
        let free = space.freeBytes(at: home.root)
        let total = space.totalBytes(at: home.root)
        #expect((free ?? 0) > 0)
        #expect((total ?? 0) >= (free ?? 0))
        // A path that no longer exists reads the volume of its nearest existing ancestor.
        #expect(space.freeBytes(at: home.root.appending(path: "gone/deeper")) != nil)
    }

    @Test func workspaceCheckIgnoresAppsThatAreNotRunning() {
        #expect(WorkspaceRunningAppCheck().running(among: ["io.github.hrvojebencik.headroom.tests.none"]).isEmpty)
    }

    @Test func cleanRunRoundTripsThroughJSON() throws {
        let item = CleanRunItem(ruleId: "r", path: "/x", sizeBytes: 3, action: .trash, result: .failed, error: "e")
        let run = CleanRun(id: UUID(), startedAt: Date(timeIntervalSince1970: 1), finishedAt: Date(timeIntervalSince1970: 2),
                           items: [item], freedBytes: 1, trashedBytes: 2, measuredFreedBytes: -3)
        let decoded = try JSONDecoder().decode(CleanRun.self, from: JSONEncoder().encode(run))
        #expect(decoded == run)
    }

    @Test func trashEmptierRunsFinderViaOsascript() async throws {
        let runner = FakeRunner(["/usr/bin/osascript": ProcessResult(exitCode: 0, stdout: "", stderr: "")])
        try await TrashEmptier(runner: runner).emptyTrash()
        #expect(runner.calls == [["/usr/bin/osascript", "-e", "tell application \"Finder\" to empty the trash"]])
    }

    @Test func trashEmptierThrowsOnFailure() async {
        let runner = FakeRunner(["/usr/bin/osascript": ProcessResult(exitCode: 1, stdout: "", stderr: "not allowed")])
        await #expect(throws: (any Error).self) { try await TrashEmptier(runner: runner).emptyTrash() }
    }
}
