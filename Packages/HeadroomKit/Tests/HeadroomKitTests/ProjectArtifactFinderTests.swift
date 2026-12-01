import Foundation
import Testing
@testable import HeadroomKit

private struct InternalOnly: VolumeResolving {
    func volume(for url: URL) -> VolumeRef { .internalDisk }
}

private let now = Date(timeIntervalSince1970: 1_795_737_600)  // 2026-11-26
private func daysAgo(_ n: Double) -> Date { now.addingTimeInterval(-n * 86_400) }
private let old = daysAgo(86)  // about 2026-09-01

private func finder(staleDays: Int = 30, home: URL? = nil, cap: Int? = nil) -> ProjectArtifactFinder {
    let home = home ?? URL(filePath: "/nonexistent-home")
    return ProjectArtifactFinder(
        sizes: SizeCalculator(), volumes: InternalOnly(), staleDays: staleDays, now: { now },
        home: home, entryCap: cap ?? ProjectArtifactFinder.activityEntryCap)
}

/// Fixture folders are created "now" in real time; set every folder under `url` to `old` so only files and
/// explicitly touched folders carry activity.
private func ageFolders(_ url: URL) {
    let fm = FileManager.default
    var dirs = [url]
    if let e = fm.enumerator(at: url, includingPropertiesForKeys: [.isDirectoryKey]) {
        for case let u as URL in e where (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { dirs.append(u) }
    }
    for d in dirs { try? fm.setAttributes([.modificationDate: old], ofItemAtPath: d.path) }
}

extension ArtifactKind: CustomTestStringConvertible {
    public var testDescription: String { folderName }
}

private func run(_ f: ProjectArtifactFinder, _ home: TempHome, _ roots: [URL]? = nil, age: Bool = true) async -> [Finding] {
    if age { ageFolders(home.root) }
    return await f.find(in: roots ?? [home.root.appending(path: "Projects")])
}

@Suite struct ProjectArtifactFinderTests {
    @Test func staleNodeModulesIsFound() async {
        let home = TempHome(); defer { home.remove() }
        home.file("Projects/app/package.json", bytes: 10, modified: old)
        home.file("Projects/app/node_modules/x/index.js", bytes: 2_000_000, modified: now)
        let root = home.root.appending(path: "Projects")
        let found = await run(finder(), home, [root])
        #expect(found.count == 1)
        let f = found[0]
        #expect(f.ruleId == "projects.node_modules" && f.group == .projects)
        #expect(f.action == .delete && f.isChecked && f.status == .ready && f.volume == .internalDisk)
        #expect(f.path?.path == root.appending(path: "app/node_modules").path)
        #expect(f.location?.path == root.appending(path: "app").path)
        #expect(f.sizeBytes! >= 2_000_000)
        #expect(f.lastModified == old)
        #expect(f.commandLine == nil && !f.sizeIsUpperBound)
    }

    @Test func projectsInsideHeadroomArtifactsAreSkipped() async {
        let home = TempHome(); defer { home.remove() }
        for folder in ["app.headroom-restore", "web.headroom-restore/sub"] {
            home.file("Projects/\(folder)/package.json", bytes: 10, modified: old)
            home.file("Projects/\(folder)/node_modules/x/index.js", bytes: 2_000_000, modified: old)
        }
        home.file("Projects/kept/package.json", bytes: 10, modified: old)
        home.file("Projects/kept/node_modules/x/index.js", bytes: 2_000_000, modified: old)
        let found = await run(finder(), home)
        #expect(found.map { $0.location!.lastPathComponent } == ["kept"])
    }

    @Test func headroomArtifactNames() {
        for name in [".A.headroom-backup", ".A b.headroom-deleting", ".x.headroom-repair-tombstone", "Projects.headroom-restore",
                     ".headroom-restore", ".n.headroom-repair-0C6E0D1E-2B6A-4C1B-9E55-6C1F0E8A2B3C"] {
            #expect(HeadroomArtifacts.isHeadroomArtifact(name: name), "\(name)")
        }
        for name in ["A.headroom-backup", "Projects", ".headroom-backup-notes", "node_modules", "x.headroom-restore.txt",
                     "A.headroom-repair-tombstone"] {
            #expect(!HeadroomArtifacts.isHeadroomArtifact(name: name), "\(name)")
        }
    }

    @Test func freshProjectIsSkipped() async {
        let home = TempHome(); defer { home.remove() }
        home.file("Projects/app/package.json", bytes: 10, modified: old)
        home.file("Projects/app/src/index.ts", bytes: 10, modified: daysAgo(6))
        home.file("Projects/app/node_modules/x.js", bytes: 2_000_000)
        #expect(await run(finder(), home, [home.root.appending(path: "Projects")]).isEmpty)
    }

    @Test func gitIndexCountsAsActivity() async {
        let home = TempHome(); defer { home.remove() }
        home.file("Projects/app/package.json", bytes: 10, modified: old)
        home.file("Projects/app/.git/index", bytes: 10, modified: daysAgo(1))
        home.file("Projects/app/node_modules/x.js", bytes: 2_000_000)
        #expect(await run(finder(), home, [home.root.appending(path: "Projects")]).isEmpty)
    }

    @Test func artifactWithoutManifestIsIgnored() async {
        let home = TempHome(); defer { home.remove() }
        home.file("Projects/app/readme.md", bytes: 10, modified: old)
        home.file("Projects/app/build/x.bin", bytes: 2_000_000)
        #expect(await run(finder(), home, [home.root.appending(path: "Projects")]).isEmpty)
    }

    @Test(arguments: ArtifactKind.all) func eachKindNeedsItsManifest(_ kind: ArtifactKind) async {
        for manifest in kind.manifests {
            let home = TempHome(); defer { home.remove() }
            home.file("Projects/app/\(manifest)", bytes: 10, modified: old)
            home.file("Projects/app/\(kind.folderName)/x.bin", bytes: 2_000_000)
            let found = await run(finder(), home, [home.root.appending(path: "Projects")])
            #expect(found.count == 1, "\(kind.folderName) with \(manifest)")
            #expect(found.first?.ruleId == "projects.\(kind.folderName)")
        }
    }

    @Test func smallArtifactsAreBelowTheCutoff() async {
        let home = TempHome(); defer { home.remove() }
        home.file("Projects/app/package.json", bytes: 10, modified: old)
        home.file("Projects/app/node_modules/x.js", bytes: 1_000)
        #expect(await run(finder(), home, [home.root.appending(path: "Projects")]).isEmpty)
    }

    @Test func depthLimit() async {
        let home = TempHome(); defer { home.remove() }
        home.file("R/a/b/c/d/e/app/package.json", bytes: 10, modified: old)
        home.file("R/a/b/c/d/e/app/node_modules/x.js", bytes: 2_000_000)
        #expect(await run(finder(), home, [home.root.appending(path: "R")]).isEmpty)
        home.file("R/a/b/c/d/app/package.json", bytes: 10, modified: old)
        home.file("R/a/b/c/d/app/node_modules/x.js", bytes: 2_000_000)
        let found = await run(finder(), home, [home.root.appending(path: "R")])
        #expect(found.count == 1)
        #expect(found.first?.path?.path.hasSuffix("R/a/b/c/d/app/node_modules") == true)
    }

    @Test func rootItselfMayBeAProject() async {
        let home = TempHome(); defer { home.remove() }
        home.file("proj/package.json", bytes: 10, modified: old)
        home.file("proj/node_modules/x.js", bytes: 2_000_000)
        let found = await run(finder(), home, [URL(filePath: home.root.path + "/proj/")])
        #expect(found.count == 1)
        #expect(found.first?.location?.path == home.root.appending(path: "proj").path)
        #expect(found.first?.location?.absoluteString.hasSuffix("/") == false)
    }

    @Test func doesNotFollowLinksOrEnterArtifacts() async {
        let home = TempHome(); defer { home.remove() }
        home.file("elsewhere/other/package.json", bytes: 10, modified: old)
        home.file("elsewhere/other/node_modules/x.js", bytes: 2_000_000)
        home.file("Projects/app/package.json", bytes: 10, modified: old)
        home.file("Projects/app/node_modules/x/package.json", bytes: 10, modified: old)
        home.file("Projects/app/node_modules/x/node_modules/y.js", bytes: 2_000_000)
        home.link("Projects/linked", to: home.root.appending(path: "elsewhere"))
        let found = await run(finder(), home, [home.root.appending(path: "Projects")])
        #expect(found.count == 1)
        #expect(found.first?.path?.path.hasSuffix("Projects/app/node_modules") == true)
    }

    @Test func hiddenFoldersAreNotEntered() async {
        let home = TempHome(); defer { home.remove() }
        home.file("Projects/.hidden/app/package.json", bytes: 10, modified: old)
        home.file("Projects/.hidden/app/node_modules/x.js", bytes: 2_000_000)
        home.file("Projects/app/pubspec.yaml", bytes: 10, modified: old)
        home.file("Projects/app/.dart_tool/x.bin", bytes: 2_000_000)
        let found = await run(finder(), home, [home.root.appending(path: "Projects")])
        #expect(found.map(\.ruleId) == ["projects..dart_tool"])
    }

    @Test func rootLinkIsFollowed() async {
        let home = TempHome(); defer { home.remove() }
        home.file("drive/Projects/app/package.json", bytes: 10, modified: old)
        home.file("drive/Projects/app/node_modules/x.js", bytes: 2_000_000)
        let link = home.link("Projects", to: home.root.appending(path: "drive/Projects"))
        let found = await run(finder(), home, [link])
        #expect(found.count == 1)
        #expect(found.first?.path?.path == link.appending(path: "app/node_modules").path)
        #expect(found.first?.location?.path == link.appending(path: "app").path)
    }

    @Test func nestedProjectsJudgedSeparately() async {
        let home = TempHome(); defer { home.remove() }
        home.file("Projects/mono/package.json", bytes: 10, modified: daysAgo(2))
        home.file("Projects/mono/packages/old/package.json", bytes: 10, modified: old)
        home.file("Projects/mono/packages/old/node_modules/x.js", bytes: 2_000_000)
        let found = await run(finder(), home, [home.root.appending(path: "Projects")])
        #expect(found.count == 1)
        #expect(found.first?.path?.path.hasSuffix("mono/packages/old/node_modules") == true)
    }

    @Test func severalArtifactsInOneProject() async {
        let home = TempHome(); defer { home.remove() }
        home.file("Projects/app/package.json", bytes: 10, modified: old)
        home.file("Projects/app/next.config.js", bytes: 10, modified: old)
        home.file("Projects/app/node_modules/x.js", bytes: 2_000_000)
        home.file("Projects/app/.next/x.js", bytes: 2_000_000)
        let found = await run(finder(), home, [home.root.appending(path: "Projects")])
        #expect(Set(found.map(\.ruleId)) == ["projects.node_modules", "projects..next"])
    }

    @Test func staleThresholdIsExclusive() async {
        let home = TempHome(); defer { home.remove() }
        home.file("Projects/app/package.json", bytes: 10, modified: daysAgo(29))
        home.file("Projects/app/node_modules/x.js", bytes: 2_000_000)
        #expect(await run(finder(), home, [home.root.appending(path: "Projects")]).isEmpty)
        #expect(await run(finder(staleDays: 28), home, [home.root.appending(path: "Projects")]).count == 1)
    }

    @Test func recentFileAtDepthFiveMakesProjectFresh() async {
        let home = TempHome(); defer { home.remove() }
        home.file("Projects/app/pubspec.yaml", bytes: 10, modified: old)
        home.file("Projects/app/lib/presentation/screens/home/x.dart", bytes: 10, modified: daysAgo(1))
        home.file("Projects/app/build/x.bin", bytes: 2_000_000)
        #expect(await run(finder(), home).isEmpty)
    }

    @Test func recentlyTouchedFolderMakesProjectFresh() async {
        let home = TempHome(); defer { home.remove() }
        home.file("Projects/app/package.json", bytes: 10, modified: old)
        home.file("Projects/app/a/b/c/d/old.ts", bytes: 10, modified: old)
        home.file("Projects/app/node_modules/x.js", bytes: 2_000_000)
        ageFolders(home.root)
        try! FileManager.default.setAttributes(
            [.modificationDate: daysAgo(1)], ofItemAtPath: home.root.appending(path: "Projects/app/a/b/c").path)
        #expect(await run(finder(), home, age: false).isEmpty)
    }

    @Test func fileBelowActivityDepthDoesNotCount() async {
        let home = TempHome(); defer { home.remove() }
        home.file("Projects/app/package.json", bytes: 10, modified: old)
        home.file("Projects/app/a/b/c/d/e/f/g/h/i.ts", bytes: 10, modified: daysAgo(1))  // depth 9
        home.file("Projects/app/node_modules/x.js", bytes: 2_000_000)
        #expect(await run(finder(), home).count == 1)
        home.file("Projects/app/a/b/c/d/e/f/g/j.ts", bytes: 10, modified: daysAgo(1))  // depth 8
        #expect(await run(finder(), home).isEmpty)
    }

    @Test func gitLogsHeadCountsAsActivity() async {
        let home = TempHome(); defer { home.remove() }
        home.file("Projects/app/package.json", bytes: 10, modified: old)
        home.file("Projects/app/.git/logs/HEAD", bytes: 10, modified: daysAgo(1))
        home.file("Projects/app/node_modules/x.js", bytes: 2_000_000)
        #expect(await run(finder(), home).isEmpty)
    }

    @Test func entryCapMeansFresh() async {
        let home = TempHome(); defer { home.remove() }
        home.file("Projects/app/package.json", bytes: 10, modified: old)
        for i in 0..<10 { home.file("Projects/app/src/f\(i).ts", bytes: 1, modified: old) }
        home.file("Projects/app/node_modules/x.js", bytes: 2_000_000)
        #expect(await run(finder(cap: 5), home).isEmpty)
        #expect(await run(finder(cap: 100), home).count == 1)
    }

    @Test func projectInHomeIsSkipped() async {
        let home = TempHome(); defer { home.remove() }
        home.file("package.json", bytes: 10, modified: old)
        home.file("node_modules/x.js", bytes: 2_000_000)
        home.file("Projects/app/package.json", bytes: 10, modified: old)
        home.file("Projects/app/node_modules/x.js", bytes: 2_000_000)
        let found = await run(finder(home: home.root), home, [home.root])
        #expect(found.count == 1)
        #expect(found.first?.path?.path.hasSuffix("Projects/app/node_modules") == true)
    }

    @Test func overlappingRootsAreDeduplicated() async {
        let home = TempHome(); defer { home.remove() }
        home.file("Projects/app/package.json", bytes: 10, modified: old)
        home.file("Projects/app/node_modules/x.js", bytes: 2_000_000)
        let p = home.root.appending(path: "Projects")
        #expect(await run(finder(), home, [p, p, p.appending(path: "app")]).count == 1)
    }
}
