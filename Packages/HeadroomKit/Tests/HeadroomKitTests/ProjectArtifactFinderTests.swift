import Foundation
import Testing
@testable import HeadroomKit

private struct InternalOnly: VolumeResolving {
    func volume(for url: URL) -> VolumeRef { .internalDisk }
}

private let now = Date(timeIntervalSince1970: 1_795_737_600)  // 2026-11-26
private func daysAgo(_ n: Double) -> Date { now.addingTimeInterval(-n * 86_400) }
private let old = daysAgo(86)  // about 2026-09-01

private func finder(staleDays: Int = 30) -> ProjectArtifactFinder {
    ProjectArtifactFinder(sizes: SizeCalculator(), volumes: InternalOnly(), staleDays: staleDays, now: { now })
}

extension ArtifactKind: CustomTestStringConvertible {
    public var testDescription: String { folderName }
}

@Suite struct ProjectArtifactFinderTests {
    @Test func staleNodeModulesIsFound() async {
        let home = TempHome(); defer { home.remove() }
        home.file("Projects/app/package.json", bytes: 10, modified: old)
        home.file("Projects/app/node_modules/x/index.js", bytes: 2_000_000, modified: now)
        let root = home.root.appending(path: "Projects")
        let found = await finder().find(in: [root])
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

    @Test func freshProjectIsSkipped() async {
        let home = TempHome(); defer { home.remove() }
        home.file("Projects/app/package.json", bytes: 10, modified: old)
        home.file("Projects/app/src/index.ts", bytes: 10, modified: daysAgo(6))
        home.file("Projects/app/node_modules/x.js", bytes: 2_000_000)
        #expect(await finder().find(in: [home.root.appending(path: "Projects")]).isEmpty)
    }

    @Test func gitIndexCountsAsActivity() async {
        let home = TempHome(); defer { home.remove() }
        home.file("Projects/app/package.json", bytes: 10, modified: old)
        home.file("Projects/app/.git/index", bytes: 10, modified: daysAgo(1))
        home.file("Projects/app/node_modules/x.js", bytes: 2_000_000)
        #expect(await finder().find(in: [home.root.appending(path: "Projects")]).isEmpty)
    }

    @Test func artifactWithoutManifestIsIgnored() async {
        let home = TempHome(); defer { home.remove() }
        home.file("Projects/app/readme.md", bytes: 10, modified: old)
        home.file("Projects/app/build/x.bin", bytes: 2_000_000)
        #expect(await finder().find(in: [home.root.appending(path: "Projects")]).isEmpty)
    }

    @Test(arguments: ArtifactKind.all) func eachKindNeedsItsManifest(_ kind: ArtifactKind) async {
        for manifest in kind.manifests {
            let home = TempHome(); defer { home.remove() }
            home.file("Projects/app/\(manifest)", bytes: 10, modified: old)
            home.file("Projects/app/\(kind.folderName)/x.bin", bytes: 2_000_000)
            let found = await finder().find(in: [home.root.appending(path: "Projects")])
            #expect(found.count == 1, "\(kind.folderName) with \(manifest)")
            #expect(found.first?.ruleId == "projects.\(kind.folderName)")
        }
    }

    @Test func smallArtifactsAreBelowTheCutoff() async {
        let home = TempHome(); defer { home.remove() }
        home.file("Projects/app/package.json", bytes: 10, modified: old)
        home.file("Projects/app/node_modules/x.js", bytes: 1_000)
        #expect(await finder().find(in: [home.root.appending(path: "Projects")]).isEmpty)
    }

    @Test func depthLimit() async {
        let home = TempHome(); defer { home.remove() }
        home.file("R/a/b/c/d/e/app/package.json", bytes: 10, modified: old)
        home.file("R/a/b/c/d/e/app/node_modules/x.js", bytes: 2_000_000)
        #expect(await finder().find(in: [home.root.appending(path: "R")]).isEmpty)
        home.file("R/a/b/c/d/app/package.json", bytes: 10, modified: old)
        home.file("R/a/b/c/d/app/node_modules/x.js", bytes: 2_000_000)
        let found = await finder().find(in: [home.root.appending(path: "R")])
        #expect(found.count == 1)
        #expect(found.first?.path?.path.hasSuffix("R/a/b/c/d/app/node_modules") == true)
    }

    @Test func rootItselfMayBeAProject() async {
        let home = TempHome(); defer { home.remove() }
        home.file("proj/package.json", bytes: 10, modified: old)
        home.file("proj/node_modules/x.js", bytes: 2_000_000)
        #expect(await finder().find(in: [home.root.appending(path: "proj")]).count == 1)
    }

    @Test func doesNotFollowLinksOrEnterArtifacts() async {
        let home = TempHome(); defer { home.remove() }
        home.file("elsewhere/other/package.json", bytes: 10, modified: old)
        home.file("elsewhere/other/node_modules/x.js", bytes: 2_000_000)
        home.file("Projects/app/package.json", bytes: 10, modified: old)
        home.file("Projects/app/node_modules/x/package.json", bytes: 10, modified: old)
        home.file("Projects/app/node_modules/x/node_modules/y.js", bytes: 2_000_000)
        home.link("Projects/linked", to: home.root.appending(path: "elsewhere"))
        let found = await finder().find(in: [home.root.appending(path: "Projects")])
        #expect(found.count == 1)
        #expect(found.first?.path?.path.hasSuffix("Projects/app/node_modules") == true)
    }

    @Test func hiddenFoldersAreNotEntered() async {
        let home = TempHome(); defer { home.remove() }
        home.file("Projects/.hidden/app/package.json", bytes: 10, modified: old)
        home.file("Projects/.hidden/app/node_modules/x.js", bytes: 2_000_000)
        home.file("Projects/app/pubspec.yaml", bytes: 10, modified: old)
        home.file("Projects/app/.dart_tool/x.bin", bytes: 2_000_000)
        let found = await finder().find(in: [home.root.appending(path: "Projects")])
        #expect(found.map(\.ruleId) == ["projects..dart_tool"])
    }

    @Test func rootLinkIsFollowed() async {
        let home = TempHome(); defer { home.remove() }
        home.file("drive/Projects/app/package.json", bytes: 10, modified: old)
        home.file("drive/Projects/app/node_modules/x.js", bytes: 2_000_000)
        let link = home.link("Projects", to: home.root.appending(path: "drive/Projects"))
        let found = await finder().find(in: [link])
        #expect(found.count == 1)
        #expect(found.first?.path?.path == link.appending(path: "app/node_modules").path)
        #expect(found.first?.location?.path == link.appending(path: "app").path)
    }

    @Test func nestedProjectsJudgedSeparately() async {
        let home = TempHome(); defer { home.remove() }
        home.file("Projects/mono/package.json", bytes: 10, modified: daysAgo(2))
        home.file("Projects/mono/packages/old/package.json", bytes: 10, modified: old)
        home.file("Projects/mono/packages/old/node_modules/x.js", bytes: 2_000_000)
        let found = await finder().find(in: [home.root.appending(path: "Projects")])
        #expect(found.count == 1)
        #expect(found.first?.path?.path.hasSuffix("mono/packages/old/node_modules") == true)
    }

    @Test func severalArtifactsInOneProject() async {
        let home = TempHome(); defer { home.remove() }
        home.file("Projects/app/package.json", bytes: 10, modified: old)
        home.file("Projects/app/next.config.js", bytes: 10, modified: old)
        home.file("Projects/app/node_modules/x.js", bytes: 2_000_000)
        home.file("Projects/app/.next/x.js", bytes: 2_000_000)
        let found = await finder().find(in: [home.root.appending(path: "Projects")])
        #expect(Set(found.map(\.ruleId)) == ["projects.node_modules", "projects..next"])
    }

    @Test func staleThresholdIsExclusive() async {
        let home = TempHome(); defer { home.remove() }
        home.file("Projects/app/package.json", bytes: 10, modified: daysAgo(29))
        home.file("Projects/app/node_modules/x.js", bytes: 2_000_000)
        #expect(await finder().find(in: [home.root.appending(path: "Projects")]).isEmpty)
        #expect(await finder(staleDays: 28).find(in: [home.root.appending(path: "Projects")]).count == 1)
    }
}
