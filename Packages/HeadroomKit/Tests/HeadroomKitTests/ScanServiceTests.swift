import Foundation
import Testing
@testable import HeadroomKit

private struct InternalOnly: VolumeResolving {
    func volume(for url: URL) -> VolumeRef { .internalDisk }
}

private struct FakeRunner: ProcessRunning {
    var results: [String: Result<ProcessResult, ProcessError>]
    func run(_ executable: String, _ arguments: [String], timeout: Duration) async throws -> ProcessResult {
        guard let r = results[executable] else { throw ProcessError.notFound(executable) }
        return try r.get()
    }
}

private let catalogJSON = """
{"rules":[
 {"id":"xcode.derived","group":"xcode","name":"x","summary":"","rebuiltBy":"","method":"files",
  "locations":["~/Library/Developer/Xcode/DerivedData/*"],"defaultAction":"delete","checkedByDefault":true},
 {"id":"packages.npm","group":"packages","name":"n","summary":"","rebuiltBy":"","method":"files",
  "locations":["~/.npm/_cacache"],"defaultAction":"delete","checkedByDefault":true},
 {"id":"docker.prune","group":"docker","name":"d","summary":"","rebuiltBy":"","method":"command",
  "command":["docker","system","prune"],"sizeCommand":["docker","system","df","--format","json"],
  "defaultAction":"run","checkedByDefault":true}
]}
"""

private func service(_ home: TempHome, runner: any ProcessRunning = FakeRunner(results: [:]), tools: [String] = []) -> ScanService {
    let bin = home.dir("bin")
    for t in tools {
        let url = bin.appending(path: t)
        try! Data().write(to: url)
        try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }
    let paths = HomePaths(home: home.root)
    let sizes = SizeCalculator()
    let root = home.root
    return ScanService(
        catalog: try! RuleCatalog(data: Data(catalogJSON.utf8)),
        fileScanner: FileRuleScanner(paths: paths, sizes: sizes, volumes: InternalOnly()),
        commandSizer: CommandRuleSizer(
            runner: runner, environment: ShellEnvironment(searchPath: [bin.path]),
            sizes: sizes, paths: paths),
        artifactFinderFactory: { days in
            ProjectArtifactFinder(sizes: sizes, volumes: InternalOnly(), staleDays: days, now: { Date() }, home: root)
        })
}

private func collect(_ stream: AsyncStream<ScanEvent>) async -> [ScanEvent] {
    var events: [ScanEvent] = []
    for await e in stream { events.append(e) }
    return events
}

@Suite struct ScanServiceTests {
    @Test func emitsStartAndFinishPerGroupThenFinished() async {
        let home = TempHome(); defer { home.remove() }
        home.file("Library/Developer/Xcode/DerivedData/App/a.bin", bytes: 2_000_000)
        home.file(".npm/_cacache/c.bin", bytes: 3_000_000)
        let events = await collect(await service(home).scan(projectRoots: [], staleDays: 30))

        var started: [RuleGroup] = [], finishedGroups: [RuleGroup: Int] = [:]
        for case .groupStarted(let g) in events { started.append(g) }
        for case .groupFinished(let g, let f) in events { finishedGroups[g] = f.count }
        #expect(Set(started) == Set(RuleGroup.allCases) && started.count == RuleGroup.allCases.count)
        #expect(finishedGroups.count == RuleGroup.allCases.count)
        #expect(finishedGroups[.xcode] == 1 && finishedGroups[.packages] == 1)
        #expect(finishedGroups[.projects] == 0 && finishedGroups[.android] == 0)
        guard case .finished(let all) = events.last else { Issue.record("last event is not finished"); return }
        #expect(all.count == 2)
        #expect(all.map(\.group) == [.xcode, .packages])
        #expect(events.filter { if case .finished = $0 { true } else { false } }.count == 1)
    }

    @Test func toolNotRunningIsUncheckedFinding() async {
        let home = TempHome(); defer { home.remove() }
        let docker = Result<ProcessResult, ProcessError>.success(
            ProcessResult(exitCode: 1, stdout: "", stderr: "Cannot connect to the Docker daemon at unix:///x"))
        let events = await collect(await service(home, runner: FakeRunner(results: ["docker": docker]), tools: ["docker"]).scan(projectRoots: [], staleDays: 30))
        guard case .finished(let all) = events.last, let f = all.first else { Issue.record("no finding"); return }
        #expect(all.count == 1)
        #expect(f.status == .toolNotRunning && f.isChecked == false && f.sizeBytes == nil)
        #expect(f.commandLine == ["docker", "system", "prune"] && f.action == .run && f.path == nil)
    }

    @Test func readyCommandFindingMapsAndSmallOnesDropped() async {
        let home = TempHome(); defer { home.remove() }
        let big = Result<ProcessResult, ProcessError>.success(
            ProcessResult(exitCode: 0, stdout: #"{"Reclaimable":"2GB (50%)"}"#, stderr: ""))
        let small = Result<ProcessResult, ProcessError>.success(
            ProcessResult(exitCode: 0, stdout: #"{"Reclaimable":"10kB"}"#, stderr: ""))
        let a = await collect(await service(home, runner: FakeRunner(results: ["docker": big]), tools: ["docker"]).scan(projectRoots: [], staleDays: 30))
        guard case .finished(let all) = a.last, let f = all.first else { Issue.record("no finding"); return }
        #expect(f.status == .ready && f.isChecked && f.sizeBytes == 2_000_000_000 && f.sizeIsUpperBound)
        let home2 = TempHome(); defer { home2.remove() }
        let b = await collect(await service(home2, runner: FakeRunner(results: ["docker": small]), tools: ["docker"]).scan(projectRoots: [], staleDays: 30))
        guard case .finished(let none) = b.last else { Issue.record("no finished"); return }
        #expect(none.isEmpty)
    }

    @Test func startPrecedesFinishForEveryGroup() async {
        let home = TempHome(); defer { home.remove() }
        let events = await collect(await service(home).scan(projectRoots: [], staleDays: 30))
        for group in RuleGroup.allCases {
            let s = events.firstIndex { if case .groupStarted(let g) = $0 { g == group } else { false } }
            let f = events.firstIndex { if case .groupFinished(let g, _) = $0 { g == group } else { false } }
            #expect(s != nil && f != nil && s! < f!)
        }
    }

    @Test func groupFindingsSortedBySizeDescending() async {
        let home = TempHome(); defer { home.remove() }
        home.file("Library/Developer/Xcode/DerivedData/A/a.bin", bytes: 2_000_000)
        home.file("Library/Developer/Xcode/DerivedData/B/b.bin", bytes: 5_000_000)
        home.file("Library/Developer/Xcode/DerivedData/C/c.bin", bytes: 3_000_000)
        let events = await collect(await service(home).scan(projectRoots: [], staleDays: 30))
        var names: [String] = []
        for case .groupFinished(.xcode, let f) in events { names = f.map { $0.path!.lastPathComponent } }
        #expect(names == ["B", "C", "A"])
    }

    @Test func sortPutsNilSizesLast() {
        func f(_ id: String, _ size: Int64?) -> Finding {
            Finding(ruleId: id, group: .xcode, path: nil, commandLine: nil, sizeBytes: size, sizeIsUpperBound: false,
                    lastModified: nil, volume: .internalDisk, action: .delete, isChecked: false, status: .ready)
        }
        let sorted = ScanService.sortedBySize([f("n1", nil), f("small", 1), f("big", 9), f("n2", nil)])
        #expect(sorted.map(\.ruleId) == ["big", "small", "n1", "n2"])
    }

    @Test func projectsGroupFindsStaleArtifact() async {
        let home = TempHome(); defer { home.remove() }
        let old = Date().addingTimeInterval(-100 * 86_400)
        home.file("Projects/app/package.json", bytes: 10, modified: old)
        home.file("Projects/app/node_modules/x/index.js", bytes: 2_000_000, modified: old)
        for d in ["Projects", "Projects/app", "Projects/app/node_modules", "Projects/app/node_modules/x"] {
            try! FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: home.root.appending(path: d).path)
        }
        let roots = [home.root.appending(path: "Projects")]
        let events = await collect(await service(home).scan(projectRoots: roots, staleDays: 30))
        var count = -1
        for case .groupFinished(.projects, let f) in events { count = f.count }
        #expect(count == 1)
    }

    @Test func cancellationReachesRunningCommand() async {
        let home = TempHome(); defer { home.remove() }
        let probe = Probe()
        let svc = service(home, runner: BlockingRunner(probe: probe), tools: ["docker"])
        let task = Task { () -> Bool in
            var sawFinished = false
            var first = true
            for await event in await svc.scan(projectRoots: [], staleDays: 30) {
                if case .finished = event { sawFinished = true }
                if first { first = false; await probe.waitStarted() }
                try? await Task.sleep(for: .seconds(30))
            }
            return sawFinished
        }
        await probe.waitStarted()
        task.cancel()
        let clock = ContinuousClock()
        let start = clock.now
        var cancelled = false
        while clock.now - start < .milliseconds(500) {
            if await probe.cancelled { cancelled = true; break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(cancelled)
        #expect(await task.value == false)
    }
}

private actor Probe {
    private(set) var started = false
    private(set) var cancelled = false
    func markStarted() { started = true }
    func markCancelled() { cancelled = true }
    func waitStarted() async {
        for _ in 0..<300 where !started { try? await Task.sleep(for: .milliseconds(10)) }
    }
}

private struct BlockingRunner: ProcessRunning {
    let probe: Probe
    func run(_ executable: String, _ arguments: [String], timeout: Duration) async throws -> ProcessResult {
        await probe.markStarted()
        do { try await Task.sleep(for: .seconds(30)) } catch {
            await probe.markCancelled()
            throw error
        }
        return ProcessResult(exitCode: 0, stdout: "", stderr: "")
    }
}
