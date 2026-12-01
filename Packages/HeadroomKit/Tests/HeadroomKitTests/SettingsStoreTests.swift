import Foundation
import Testing
@testable import HeadroomKit

private func makeDefaults() -> (UserDefaults, String) {
    let name = UUID().uuidString
    return (UserDefaults(suiteName: name)!, name)
}

@Test func defaultRootsKeepOnlyExisting() {
    let home = TempHome(); defer { home.remove() }
    home.dir("Projects"); home.dir("Documents/Projects")
    home.file("code", bytes: 1) // a file, not a directory
    let s = AppSettings.defaults(home: home.root)
    #expect(s.projectRoots == ["~/Projects", "~/Documents/Projects"])
    #expect(s.staleDays == 30 && s.lowSpaceThresholdGB == 20)
    #expect(!s.launchAtLogin && !s.onboardingDone && s.lastScanAt == nil && s.lastScanReclaimableBytes == nil)
}

@Test func settingsMissingOrCorruptReturnsDefaults() {
    let home = TempHome(); defer { home.remove() }
    home.dir("src")
    let (d, name) = makeDefaults(); defer { d.removePersistentDomain(forName: name) }
    let store = SettingsStore(defaults: d)
    #expect(store.load(home: home.root) == AppSettings.defaults(home: home.root))
    d.set(Data("nope".utf8), forKey: "settings")
    #expect(store.load(home: home.root).projectRoots == ["~/src"])
}

@Test func settingsRoundTripAndClamp() {
    let home = TempHome(); defer { home.remove() }
    let (d, name) = makeDefaults(); defer { d.removePersistentDomain(forName: name) }
    let store = SettingsStore(defaults: d)
    var s = AppSettings.defaults(home: home.root)
    s.projectRoots = ["~/a"]; s.onboardingDone = true
    s.lastScanAt = Date(timeIntervalSince1970: 1_700_000_000); s.lastScanReclaimableBytes = 42
    s.staleDays = 1000; s.lowSpaceThresholdGB = 1
    store.save(s)
    let loaded = store.load(home: home.root)
    #expect(loaded.staleDays == 365 && loaded.lowSpaceThresholdGB == 5)
    #expect(loaded.projectRoots == ["~/a"] && loaded.onboardingDone)
    #expect(loaded.lastScanAt == s.lastScanAt && loaded.lastScanReclaimableBytes == 42)
    s.staleDays = 0; s.lowSpaceThresholdGB = 999
    store.save(s)
    let low = store.load(home: home.root)
    #expect(low.staleDays == 7 && low.lowSpaceThresholdGB == 200)
}

@Test func jsonFileStoreRoundTripMissingAndCorrupt() throws {
    let home = TempHome(); defer { home.remove() }
    let url = home.root.appending(path: "a/b/s.json")
    let store = JSONFileStore<AppSettings>(fileURL: url)
    #expect(try store.load() == nil)
    let s = AppSettings(projectRoots: ["~/x"], lastScanAt: Date(timeIntervalSince1970: 1_700_000_000))
    try store.save(s)
    #expect(try store.load() == s)
    try Data("{bad".utf8).write(to: url)
    #expect(throws: (any Error).self) { try store.load() }
}
