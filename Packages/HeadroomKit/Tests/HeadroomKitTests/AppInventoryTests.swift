import Foundation
import Testing
@testable import HeadroomKit

// SAFETY: every app and data item in these tests lives in a temp home. Removals go through `FakeTrasher`, which
// moves items only inside the temp home and never touches the real Trash.

private struct OutsideTempHome: Error {}
private struct TrashFailed: Error {}

private final class FakeTrasher: AppTrashing, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [URL] = []
    private let root: URL
    private let failing: Set<String>

    init(root: URL, failing: Set<String> = []) {
        self.root = root
        self.failing = failing
    }

    var calls: [URL] { lock.withLock { recorded } }

    func trash(_ url: URL) async throws {
        lock.withLock { recorded.append(url) }
        let r = root.standardizedFileURL.pathComponents
        let p = url.standardizedFileURL.pathComponents
        guard p.count > r.count, Array(p.prefix(r.count)) == r else { throw OutsideTempHome() }
        if failing.contains(url.lastPathComponent) { throw TrashFailed() }
        let trash = root.appending(path: ".FakeTrash", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: url, to: trash.appending(path: UUID().uuidString))
    }
}

private struct FakeRunning: RunningAppChecking {
    var runningNow: [RunningApp] = []
    func running(among bundleIDs: [String]) -> [RunningApp] { runningNow.filter { bundleIDs.contains($0.bundleID) } }
}

extension TempHome {
    /// A minimal `.app` bundle with an Info.plist and a binary of `bytes` bytes.
    @discardableResult
    fileprivate func app(_ rel: String, id: String?, name: String? = nil, version: String = "1.0", bytes: Int = 100_000) -> URL {
        let url = dir(rel)
        var plist: [String: Any] = ["CFBundleShortVersionString": version]
        if let id { plist["CFBundleIdentifier"] = id }
        if let name { plist["CFBundleName"] = name }
        let data = try! PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        dir(rel + "/Contents")
        try! data.write(to: url.appending(path: "Contents/Info.plist"))
        file(rel + "/Contents/MacOS/binary", bytes: bytes)
        return url
    }
}

@Suite struct AppInventoryTests {
    private func inventory(_ home: TempHome, selfID: String? = "io.github.hrvojebencik.headroom") -> AppInventory {
        AppInventory(
            appFolders: [home.root.appending(path: "Applications"), home.root.appending(path: "UserApps")],
            home: home.root, selfBundleID: selfID, readLastUsed: false)
    }

    @Test func findsAppsAtTopAndOneFolderDown() {
        let home = TempHome(); defer { home.remove() }
        home.app("Applications/One.app", id: "com.example.one")
        home.app("Applications/Utilities/Two.app", id: "com.example.two")
        home.app("Applications/Deep/Er/Three.app", id: "com.example.three")
        home.app("UserApps/Four.app", id: "com.example.four")
        home.file("Applications/readme.txt", bytes: 10)
        let names = Set(inventory(home).findBundles().map(\.lastPathComponent))
        #expect(names == ["One.app", "Two.app", "Four.app"])
    }

    @Test func doesNotListAppsInsideAnAppBundle() {
        let home = TempHome(); defer { home.remove() }
        home.app("Applications/Host.app", id: "com.example.host")
        home.app("Applications/Host.app/Contents/Helper.app", id: "com.example.helper")
        let names = inventory(home).findBundles().map(\.lastPathComponent)
        #expect(names == ["Host.app"])
    }

    @Test func readsInfoAndMeasuresAppAndData() async throws {
        let home = TempHome(); defer { home.remove() }
        home.app("Applications/Editor.app", id: "com.example.editor", name: "Editor", version: "2.3", bytes: 2_000_000)
        home.file("Library/Application Support/com.example.editor/db.sqlite", bytes: 1_000_000)
        home.file("Library/Application Support/Editor/state.json", bytes: 500_000)
        home.file("Library/Caches/com.example.editor/cache.bin", bytes: 300_000)
        home.file("Library/Preferences/com.example.editor.plist", bytes: 1_000)
        home.file("Library/Containers/com.example.editor/Data/x.bin", bytes: 200_000)
        home.file("Library/Saved Application State/com.example.editor.savedState/w.data", bytes: 1_000)
        home.file("Library/Logs/Editor/log.txt", bytes: 1_000)
        // Not this app's data.
        home.file("Library/Application Support/com.example.editor.helper/x.bin", bytes: 1_000)
        home.file("Library/Preferences/com.example.other.plist", bytes: 1_000)

        let app = try #require(await inventory(home).inspect(home.root.appending(path: "Applications/Editor.app")))
        #expect(app.name == "Editor")
        #expect(app.bundleID == "com.example.editor")
        #expect(app.version == "2.3")
        #expect(app.appBytes >= 2_000_000)
        #expect(app.protection == nil)
        let found = Set(app.dataItems.map { "\(AppInventory.libraryFolder(for: $0.kind))/\($0.url.lastPathComponent)" })
        #expect(found == [
            "Application Support/com.example.editor", "Application Support/Editor", "Caches/com.example.editor",
            "Preferences/com.example.editor.plist", "Containers/com.example.editor",
            "Saved Application State/com.example.editor.savedState", "Logs/Editor",
        ])
        #expect(app.dataBytes >= 2_000_000)
        #expect(app.totalBytes == app.appBytes + app.dataBytes)
    }

    @Test func neverMatchesSharedOrShortNames() async throws {
        let home = TempHome(); defer { home.remove() }
        home.app("Applications/Google.app", id: "com.google.thing")
        home.app("Applications/Go.app", id: nil)
        home.file("Library/Application Support/Google/x.bin", bytes: 1_000)
        home.file("Library/Application Support/Go/x.bin", bytes: 1_000)
        let inv = inventory(home)
        let google = try #require(await inv.inspect(home.root.appending(path: "Applications/Google.app")))
        let go = try #require(await inv.inspect(home.root.appending(path: "Applications/Go.app")))
        #expect(google.dataItems.isEmpty)
        #expect(go.dataItems.isEmpty)
        #expect(!AppInventory.isUsableBundleID("com"))
        #expect(!AppInventory.isUsableName("../x"))
    }

    @Test func marksHeadroomAndSystemAppsProtected() async throws {
        let home = TempHome(); defer { home.remove() }
        home.app("Applications/Headroom.app", id: "io.github.hrvojebencik.headroom")
        home.app("Applications/Safari.app", id: "com.apple.Safari")
        let inv = inventory(home)
        let me = try #require(await inv.inspect(home.root.appending(path: "Applications/Headroom.app")))
        let safari = try #require(await inv.inspect(home.root.appending(path: "Applications/Safari.app")))
        #expect(me.protection == .headroom)
        #expect(safari.protection == .system)
    }

    @Test func scanSortsLargestFirstAndReportsProgress() async {
        let home = TempHome(); defer { home.remove() }
        home.app("Applications/Small.app", id: "com.example.small", bytes: 10_000)
        home.app("Applications/Big.app", id: "com.example.big", bytes: 3_000_000)
        home.app("UserApps/Mid.app", id: "com.example.mid", bytes: 1_000_000)
        let seen = Counter()
        let apps = await inventory(home).scan { done, total in
            #expect(total == 3)
            seen.add(done)
        }
        #expect(apps.map(\.name) == ["Big", "Mid", "Small"])
        #expect(seen.values.last == 3)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Int] = []
    func add(_ value: Int) { lock.withLock { stored.append(value) } }
    var values: [Int] { lock.withLock { stored.sorted() } }
}

@Suite struct AppUninstallerTests {
    private func setUp(_ home: TempHome) async throws -> InstalledApp {
        home.app("Applications/Editor.app", id: "com.example.editor", bytes: 500_000)
        home.file("Library/Caches/com.example.editor/cache.bin", bytes: 300_000)
        home.file("Library/Preferences/com.example.editor.plist", bytes: 1_000)
        let inventory = AppInventory(
            appFolders: [home.root.appending(path: "Applications")], home: home.root, selfBundleID: nil, readLastUsed: false)
        return try #require(await inventory.inspect(home.root.appending(path: "Applications/Editor.app")))
    }

    private func uninstaller(_ home: TempHome, trasher: FakeTrasher, running: [RunningApp] = []) -> AppUninstaller {
        AppUninstaller(
            appFolders: [home.root.appending(path: "Applications")], home: home.root,
            apps: FakeRunning(runningNow: running), trasher: trasher)
    }

    private func exists(_ home: TempHome, _ rel: String) -> Bool {
        FileManager.default.fileExists(atPath: home.root.appending(path: rel).path)
    }

    @Test func trashesAppAndChosenData() async throws {
        let home = TempHome(); defer { home.remove() }
        let app = try await setUp(home)
        let trasher = FakeTrasher(root: home.root)
        let caches = try #require(app.dataItems.first { $0.kind == .caches })
        let run = await uninstaller(home, trasher: trasher).uninstall(app, data: [caches])
        #expect(run.items.map(\.result) == [.removed, .removed])
        #expect(run.items.map(\.ruleId) == [AppUninstaller.bundleRuleID, AppUninstaller.dataRuleID])
        #expect(!exists(home, "Applications/Editor.app"))
        #expect(!exists(home, "Library/Caches/com.example.editor"))
        // Not chosen, so kept.
        #expect(exists(home, "Library/Preferences/com.example.editor.plist"))
        #expect(run.trashedBytes == app.appBytes + caches.sizeBytes)
        #expect(run.finishedAt != nil)
    }

    @Test func refusesARunningApp() async throws {
        let home = TempHome(); defer { home.remove() }
        let app = try await setUp(home)
        let trasher = FakeTrasher(root: home.root)
        let run = await uninstaller(home, trasher: trasher, running: [RunningApp(bundleID: "com.example.editor", name: "Editor")])
            .uninstall(app, data: app.dataItems)
        #expect(trasher.calls.isEmpty)
        #expect(run.items.allSatisfy { $0.result == .skipped })
        #expect(exists(home, "Applications/Editor.app"))
    }

    @Test func refusesAProtectedApp() async throws {
        let home = TempHome(); defer { home.remove() }
        let found = try await setUp(home)
        let app = InstalledApp(
            bundleURL: found.bundleURL, name: found.name, bundleID: found.bundleID, version: nil, appBytes: 1,
            dataItems: found.dataItems, lastUsed: nil, protection: .system)
        let trasher = FakeTrasher(root: home.root)
        let run = await uninstaller(home, trasher: trasher).uninstall(app, data: app.dataItems)
        #expect(trasher.calls.isEmpty)
        #expect(run.items.first?.result == .skipped)
    }

    @Test func refusesAnAppOutsideTheApplicationsFolders() async throws {
        let home = TempHome(); defer { home.remove() }
        _ = try await setUp(home)
        let elsewhere = home.app("Downloads/Other.app", id: "com.example.other")
        let app = InstalledApp(
            bundleURL: elsewhere, name: "Other", bundleID: "com.example.other", version: nil, appBytes: 1,
            dataItems: [], lastUsed: nil, protection: nil)
        let trasher = FakeTrasher(root: home.root)
        let run = await uninstaller(home, trasher: trasher).uninstall(app, data: [])
        #expect(trasher.calls.isEmpty)
        #expect(run.items.first?.result == .skipped)
        #expect(exists(home, "Downloads/Other.app"))
    }

    @Test func refusesDataTheInventoryDidNotFind() async throws {
        let home = TempHome(); defer { home.remove() }
        let app = try await setUp(home)
        let precious = home.file("Documents/thesis.pdf", bytes: 1_000)
        let forged = AppDataItem(url: precious, kind: .caches, sizeBytes: 1_000)
        let trasher = FakeTrasher(root: home.root)
        let run = await uninstaller(home, trasher: trasher).uninstall(app, data: [forged])
        #expect(run.items.last?.result == .skipped)
        #expect(exists(home, "Documents/thesis.pdf"))
        #expect(!trasher.calls.contains(precious))
    }

    @Test func refusesDataThatIsNotDirectlyInItsLibraryFolder() async throws {
        let home = TempHome(); defer { home.remove() }
        let found = try await setUp(home)
        let nested = home.file("Library/Caches/com.example.editor/inner/x.bin", bytes: 10)
        let item = AppDataItem(url: nested, kind: .caches, sizeBytes: 10)
        let app = InstalledApp(
            bundleURL: found.bundleURL, name: found.name, bundleID: found.bundleID, version: nil, appBytes: found.appBytes,
            dataItems: [item], lastUsed: nil, protection: nil)
        let trasher = FakeTrasher(root: home.root)
        let run = await uninstaller(home, trasher: trasher).uninstall(app, data: [item])
        #expect(run.items.map(\.result) == [.removed, .skipped])
        #expect(exists(home, "Library/Caches/com.example.editor/inner/x.bin"))
    }

    @Test func keepsDataWhenTheAppCouldNotBeTrashed() async throws {
        let home = TempHome(); defer { home.remove() }
        let app = try await setUp(home)
        let trasher = FakeTrasher(root: home.root, failing: ["Editor.app"])
        let run = await uninstaller(home, trasher: trasher).uninstall(app, data: app.dataItems)
        #expect(run.items.first?.result == .failed)
        #expect(run.items.dropFirst().allSatisfy { $0.result == .skipped })
        #expect(trasher.calls.count == 1)
        #expect(exists(home, "Library/Caches/com.example.editor"))
        #expect(run.trashedBytes == 0)
    }
}
