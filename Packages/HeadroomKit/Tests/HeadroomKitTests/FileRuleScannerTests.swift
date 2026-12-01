import Foundation
import Testing
@testable import HeadroomKit

private struct InternalOnly: VolumeResolving {
    func volume(for url: URL) -> VolumeRef { .internalDisk }
}

private func rule(
    _ id: String, group: RuleGroup = .general, locations: [String], excludes: [String]? = nil,
    action: CleanAction = .trash, checked: Bool = true, method: RuleMethod = .files
) -> Rule {
    Rule(id: id, group: group, name: id, summary: "", rebuiltBy: "", method: method,
         locations: locations, excludes: excludes, defaultAction: action, checkedByDefault: checked)
}

private func scanner(_ home: TempHome) -> FileRuleScanner {
    FileRuleScanner(paths: HomePaths(home: home.root), sizes: SizeCalculator(), volumes: InternalOnly())
}

@Suite struct FileRuleScannerTests {
    @Test func starMatchesOneLevel() async {
        let home = TempHome(); defer { home.remove() }
        home.file("Library/Developer/Xcode/DerivedData/A/a.bin", bytes: 2_000_000)
        home.file("Library/Developer/Xcode/DerivedData/B/b.bin", bytes: 3_000_000)
        home.file("Library/Developer/Xcode/DerivedData/B/C/c.bin", bytes: 3_000_000)
        let r = rule("xcode.derived", group: .xcode, locations: ["~/Library/Developer/Xcode/DerivedData/*"])
        let found = await scanner(home).scan(r)
        #expect(found.count == 2)
        let byName = Dictionary(uniqueKeysWithValues: found.map { ($0.path!.lastPathComponent, $0) })
        #expect(byName["A"]!.sizeBytes! >= 2_000_000 && byName["A"]!.sizeBytes! < 3_000_000)
        #expect(byName["B"]!.sizeBytes! >= 6_000_000 && byName["B"]!.sizeBytes! < 7_000_000)
        #expect(byName["A"]!.path!.path.hasSuffix("DerivedData/A"))
        #expect(byName["A"]!.volume == .internalDisk && byName["A"]!.status == .ready)
        #expect(byName["A"]!.sizeIsUpperBound == false && byName["A"]!.commandLine == nil)
    }

    @Test func prefixStarPatternWithSpaces() async {
        let home = TempHome(); defer { home.remove() }
        home.file("Library/Developer/Xcode/iOS DeviceSupport/17.4/x.bin", bytes: 2_000_000)
        home.file("Library/Developer/Xcode/watchOS DeviceSupport/10.0/x.bin", bytes: 2_000_000)
        home.file("Library/Developer/Xcode/Other/1/x.bin", bytes: 2_000_000)
        let r = rule("xcode.ds", group: .xcode, locations: ["~/Library/Developer/Xcode/*DeviceSupport/*"])
        let found = await scanner(home).scan(r)
        let names = Set(found.map { $0.path!.pathComponents.suffix(2).joined(separator: "/") })
        #expect(names == ["iOS DeviceSupport/17.4", "watchOS DeviceSupport/10.0"])
    }

    @Test func unicodeFolderNamesMatch() async {
        let home = TempHome(); defer { home.remove() }
        home.file("Caches/Prüfung ✓/x.bin", bytes: 2_000_000)
        let r = rule("u", locations: ["~/Caches/*"])
        let found = await scanner(home).scan(r)
        #expect(found.count == 1)
        #expect(found.first?.path?.lastPathComponent == "Prüfung ✓")
    }

    @Test func suffixStarPattern() async {
        let home = TempHome(); defer { home.remove() }
        home.file(".android/avd/Pixel.avd/d.img", bytes: 2_000_000)
        home.file(".android/avd/Pixel.ini", bytes: 2_000_000)
        let r = rule("android.avd", group: .android, locations: ["~/.android/avd/*.avd"])
        let found = await scanner(home).scan(r)
        #expect(found.map { $0.path!.lastPathComponent } == ["Pixel.avd"])
    }

    @Test func headroomBackupIsNotAnAppCachesFinding() async {
        let home = TempHome(); defer { home.remove() }
        home.file("Library/Caches/.CocoaPods.headroom-backup/x.bin", bytes: 2_000_000)
        home.file("Library/Caches/Other/o.bin", bytes: 2_000_000)
        let r = rule("general.app-caches", locations: ["~/Library/Caches/*"])
        #expect(await scanner(home).scan(r).map { $0.path!.lastPathComponent } == ["Other"])
    }

    @Test func headroomArtifactsAreSkippedAtEveryStarLevel() async {
        let home = TempHome(); defer { home.remove() }
        for name in [".A.headroom-backup", ".B.headroom-deleting", ".C.headroom-repair-tombstone", "D.headroom-restore",
                     ".E.headroom-repair-0C6E0D1E-2B6A-4C1B-9E55-6C1F0E8A2B3C", "Keep"] {
            home.file("Caches/\(name)/x.bin", bytes: 2_000_000)
            home.file("Deep/\(name)/inner/x.bin", bytes: 2_000_000)
        }
        let r = rule("r", locations: ["~/Caches/*", "~/Deep/*/inner"])
        let found = await scanner(home).scan(r)
        #expect(found.map { $0.path!.pathComponents.suffix(2).joined(separator: "/") } == ["Caches/Keep", "Keep/inner"])
    }

    @Test func excludesAreDropped() async {
        let home = TempHome(); defer { home.remove() }
        home.file("Library/Caches/Yarn/y.bin", bytes: 2_000_000)
        home.file("Library/Caches/Other/o.bin", bytes: 2_000_000)
        let r = rule("general.app-caches", locations: ["~/Library/Caches/*"], excludes: ["~/Library/Caches/Yarn"])
        let found = await scanner(home).scan(r)
        #expect(found.map { $0.path!.lastPathComponent } == ["Other"])
    }

    @Test func excludeInsideAMatchIsDroppedToo() async {
        let home = TempHome(); defer { home.remove() }
        home.file("Library/Caches/Yarn/y.bin", bytes: 2_000_000)
        let r = rule("r", locations: ["~/Library/Caches/Yarn/*", "~/Library/Caches/Yarn"], excludes: ["~/Library/Caches/Yarn"])
        #expect(await scanner(home).scan(r).isEmpty)
    }

    @Test func smallFindingsAreHidden() async {
        let home = TempHome(); defer { home.remove() }
        home.file("d/a.bin", bytes: 500_000)
        #expect(await scanner(home).scan(rule("r", locations: ["~/d"])).isEmpty)
    }

    @Test func unreadableBecomesNeedsAccess() async {
        let home = TempHome(); defer { chmod(home.root.appending(path: "DerivedData/A").path, 0o755); home.remove() }
        home.file("DerivedData/A/a.bin", bytes: 2_000_000)
        chmod(home.root.appending(path: "DerivedData/A").path, 0o000)
        let found = await scanner(home).scan(rule("r", locations: ["~/DerivedData/*"]))
        #expect(found.count == 1)
        #expect(found.first?.status == .needsAccess)
        #expect(found.first?.sizeBytes == nil)
        #expect(found.first?.isChecked == false)
    }

    @Test func missingLocationYieldsNothing() async {
        let home = TempHome(); defer { home.remove() }
        let s = scanner(home)
        #expect(await s.scan(rule("r", locations: ["~/.gradle/caches"])).isEmpty)
        #expect(await s.scan(rule("r", locations: ["~/.gradle/caches/*"])).isEmpty)
        #expect(await s.scan(rule("r", locations: ["~/nope/*/deeper"])).isEmpty)
    }

    @Test func defaultsComeFromRule() async {
        let home = TempHome(); defer { home.remove() }
        home.file("Library/Developer/Xcode/Archives/a.bin", bytes: 2_000_000)
        let r = rule("xcode.archives", group: .xcode, locations: ["~/Library/Developer/Xcode/Archives"], action: .trash, checked: false)
        let found = await scanner(home).scan(r)
        #expect(found.count == 1)
        #expect(found[0].action == .trash && found[0].isChecked == false && found[0].group == .xcode)
        #expect(found[0].ruleId == "xcode.archives")
        #expect(!found[0].path!.path.hasSuffix("/"))
    }

    @Test func commandRulesYieldNothingAndLocationsKeepOrder() async {
        let home = TempHome(); defer { home.remove() }
        home.file("b/x.bin", bytes: 2_000_000)
        home.file("a/x.bin", bytes: 2_000_000)
        let s = scanner(home)
        #expect(await s.scan(rule("c", locations: ["~/a"], method: .command)).isEmpty)
        let found = await s.scan(rule("r", locations: ["~/b", "~/a"]))
        #expect(found.map { $0.path!.lastPathComponent } == ["b", "a"])
    }

    @Test func systemResolverReportsInternalForTempFolder() {
        let home = TempHome(); defer { home.remove() }
        #expect(SystemVolumeResolver().volume(for: home.root) == .internalDisk)
    }

    @Test func starEntryThatIsALinkIsDropped() async {
        let home = TempHome(); defer { home.remove() }
        home.file("Documents/big.bin", bytes: 3_000_000)
        home.link("Caches/docs", to: home.root.appending(path: "Documents"))
        home.file("Caches/real/x.bin", bytes: 2_000_000)
        let found = await scanner(home).scan(rule("r", locations: ["~/Caches/*"]))
        #expect(found.map { $0.path!.lastPathComponent } == ["real"])
        #expect(found[0].location?.path == home.root.appending(path: "Caches").path)
    }

    @Test func intermediateLinkOutsideHomeIsFollowed() async {
        let home = TempHome(); defer { home.remove() }
        let drive = TempHome(); defer { drive.remove() }
        drive.file("npm/_cacache/x.bin", bytes: 2_000_000)
        home.link(".npm", to: drive.root.appending(path: "npm"))
        let found = await scanner(home).scan(rule("r", locations: ["~/.npm/_cacache"]))
        #expect(found.count == 1)
        #expect(found[0].path?.path == home.root.appending(path: ".npm/_cacache").path)
        #expect(found[0].location == found[0].path)
        #expect(await scanner(home).scan(rule("r", locations: ["~/.npm/*"])).map { $0.path!.lastPathComponent } == ["_cacache"])
    }

    @Test func intermediateLinkInsideHomeIsNotFollowed() async {
        let home = TempHome(); defer { home.remove() }
        home.file("other/_cacache/x.bin", bytes: 2_000_000)
        home.link(".npm", to: home.root.appending(path: "other"))
        #expect(await scanner(home).scan(rule("r", locations: ["~/.npm/_cacache"])).isEmpty)
        #expect(await scanner(home).scan(rule("r", locations: ["~/.npm/*"])).isEmpty)
    }

    @Test func deniedListingYieldsOneNeedsAccessFinding() async {
        let home = TempHome()
        let caches = home.root.appending(path: "Library/Caches")
        home.file("Library/Caches/a/x.bin", bytes: 2_000_000)
        chmod(caches.path, 0o000)
        defer { chmod(caches.path, 0o755); home.remove() }
        let found = await scanner(home).scan(rule("r", locations: ["~/Library/Caches/*"]))
        #expect(found.count == 1)
        #expect(found[0].path == caches)
        #expect(found[0].status == .needsAccess && found[0].sizeBytes == nil && found[0].isChecked == false)
    }

    @Test func excludesIgnoreCase() async {
        let home = TempHome(); defer { home.remove() }
        home.file("Library/Caches/Yarn/y.bin", bytes: 2_000_000)
        home.file("Library/Caches/Other/o.bin", bytes: 2_000_000)
        let r = rule("r", locations: ["~/Library/Caches/*"], excludes: ["~/Library/Caches/yarn"])
        #expect(await scanner(home).scan(r).map { $0.path!.lastPathComponent } == ["Other"])
    }
}
