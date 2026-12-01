import Foundation
import Testing
@testable import HeadroomKit

private struct FakeRunner: ProcessRunning {
    var results: [String: Result<ProcessResult, ProcessError>]
    func run(_ executable: String, _ arguments: [String], timeout: Duration) async throws -> ProcessResult {
        guard let r = results[executable] else { throw ProcessError.notFound(executable) }
        return try r.get()
    }
}

private func ok(_ out: String) -> Result<ProcessResult, ProcessError> {
    .success(ProcessResult(exitCode: 0, stdout: out, stderr: ""))
}

private struct Fixture {
    let home = TempHome()
    let bin: URL
    init(tools: [String] = ["docker", "brew", "pnpm", "go", "xcrun"]) {
        bin = home.dir("bin")
        for t in tools {
            let url = bin.appending(path: t)
            try! Data().write(to: url)
            try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
    }
    func sizer(_ results: [String: Result<ProcessResult, ProcessError>]) -> CommandRuleSizer {
        CommandRuleSizer(
            runner: FakeRunner(results: results),
            environment: ShellEnvironment(searchPath: [bin.path]),
            sizes: SizeCalculator(), paths: HomePaths(home: home.root))
    }
    func rule(_ id: String, _ command: String, size: [String]) -> Rule {
        Rule(id: id, group: .packages, name: id, summary: "", rebuiltBy: "", method: .command,
             command: [command, "x"], sizeCommand: size, defaultAction: .run, checkedByDefault: false)
    }
}

@Test func parsesHumanSizes() {
    #expect(CommandRuleSizer.parseHumanSize("1.5GB (40%)") == 1_500_000_000)
    #expect(CommandRuleSizer.parseHumanSize("512kB") == 512_000)
    #expect(CommandRuleSizer.parseHumanSize("0B") == 0)
    #expect(CommandRuleSizer.parseHumanSize(" 2 TB ") == 2_000_000_000_000)
    #expect(CommandRuleSizer.parseHumanSize("3KB") == 3_000)
    #expect(CommandRuleSizer.parseHumanSize("lots") == nil)
    #expect(CommandRuleSizer.parseHumanSize("") == nil)
}

@Test func sumsDockerLines() {
    let lines = #"{"Type":"Images","Reclaimable":"2.1GB (50%)"}"# + "\n\n" + #"{"Type":"Build Cache","Reclaimable":"900MB"}"# + "\nnot json\n"
    #expect(CommandRuleSizer.parseDockerReclaimable(lines) == 3_000_000_000)
}

@Test func dockerNotRunning() async {
    let f = Fixture(); defer { f.home.remove() }
    let r = f.rule("docker.prune", "docker", size: ["docker", "system", "df"])
    let s = f.sizer(["docker": .success(ProcessResult(exitCode: 1, stdout: "", stderr: "Cannot connect to the Docker daemon at unix:///x"))])
    #expect(await s.measure(r) == .toolNotRunning)
}

@Test func dockerSums() async {
    let f = Fixture(); defer { f.home.remove() }
    let r = f.rule("docker.prune", "docker", size: ["docker", "system", "df"])
    let s = f.sizer(["docker": ok(#"{"Reclaimable":"1GB (1%)"}"#)])
    #expect(await s.measure(r) == .bytes(1_000_000_000, upperBound: true))
}

@Test func missingToolIsNotInstalled() async {
    let f = Fixture(tools: ["brew"]); defer { f.home.remove() }
    let r = f.rule("docker.prune", "docker", size: ["docker", "system", "df"])
    #expect(await f.sizer([:]).measure(r) == .notInstalled)
}

@Test func simctlUnavailableSizes() async throws {
    let f = Fixture(); defer { f.home.remove() }
    for id in ["AAA", "BBB"] { f.home.file("Library/Developer/CoreSimulator/Devices/\(id)/data.bin", bytes: 3_000_000) }
    let json = #"{"devices":{"rt1":[{"udid":"AAA"},{"udid":"BBB"}],"rt2":[{"udid":"GONE"}]}}"#
    let r = f.rule("simulator.unavailable", "xcrun", size: ["xcrun", "simctl", "list"])
    guard case .bytes(let n, let upper) = await f.sizer(["xcrun": ok(json)]).measure(r) else { Issue.record("not bytes"); return }
    #expect(n >= 6_000_000 && n < 7_000_000)
    #expect(upper == false)
    #expect(CommandRuleSizer.unavailableDeviceIDs(fromSimctlJSON: Data(json.utf8)).sorted() == ["AAA", "BBB", "GONE"])
}

@Test func brewCacheIsUpperBound() async {
    let f = Fixture(); defer { f.home.remove() }
    let cache = f.home.dir("cache"); f.home.file("cache/a.bin", bytes: 2_000_000)
    let r = f.rule("packages.homebrew", "brew", size: ["brew", "--cache"])
    guard case .bytes(let n, let upper) = await f.sizer(["brew": ok(cache.path + "\n")]).measure(r) else { Issue.record("not bytes"); return }
    #expect(n >= 2_000_000 && upper)
}

@Test func goCacheIsExact() async {
    let f = Fixture(); defer { f.home.remove() }
    let cache = f.home.dir("mod"); f.home.file("mod/a.bin", bytes: 1_000_000)
    let r = f.rule("packages.go", "go", size: ["go", "env", "GOMODCACHE"])
    guard case .bytes(_, let upper) = await f.sizer(["go": ok(cache.path)]).measure(r) else { Issue.record("not bytes"); return }
    #expect(upper == false)
}

@Test func folderEdgeCases() async {
    let f = Fixture(); defer { f.home.remove() }
    let r = f.rule("packages.pnpm", "pnpm", size: ["pnpm", "store", "path"])
    #expect(await f.sizer(["pnpm": ok("  \n")]).measure(r) == .failed("No path reported"))
    #expect(await f.sizer(["pnpm": ok(f.home.root.appending(path: "nope").path)]).measure(r) == .bytes(0, upperBound: true))
    let failing = f.sizer(["pnpm": .success(ProcessResult(exitCode: 2, stdout: "", stderr: " boom \n"))])
    #expect(await failing.measure(r) == .failed("boom"))
    let thrown = f.sizer(["pnpm": .failure(.timedOut(seconds: 60))])
    if case .failed = await thrown.measure(r) {} else { Issue.record("expected failed") }
}

@Test func unknownRuleIsUnsupported() async {
    let f = Fixture(); defer { f.home.remove() }
    let r = f.rule("mystery", "go", size: ["go"])
    #expect(await f.sizer(["go": ok("")]).measure(r) == .failed("Unsupported command rule"))
}

@Test func hugeSizesNeverTrap() {
    #expect(CommandRuleSizer.parseHumanSize("99999999999999999999TB") == nil)
    #expect(CommandRuleSizer.parseHumanSize("1e300GB") == nil)
    #expect(CommandRuleSizer.parseHumanSize("9000000TB") == 9_000_000_000_000_000_000)
    let lines = #"{"Reclaimable":"9000000TB"}"# + "\n" + #"{"Reclaimable":"9000000TB"}"# + "\n" + #"{"Reclaimable":"1B"}"#
    #expect(CommandRuleSizer.parseDockerReclaimable(lines) == Int64.max)
}
