import Foundation
import Testing
@testable import HeadroomKit

// Each test passes its own system root, so the real /Library database never decides the result.

@Test func notGrantedWhenNoDatabaseExists() {
    let home = TempHome(); defer { home.remove() }
    let system = TempHome(); defer { system.remove() }
    #expect(!FullDiskAccess.isGranted(home: home.root, systemRoot: system.root))
}

@Test func grantedWhenSystemDatabaseReadable() {
    let home = TempHome(); defer { home.remove() }
    let system = TempHome(); defer { system.remove() }
    system.file("Library/Application Support/com.apple.TCC/TCC.db", bytes: 16)
    #expect(FullDiskAccess.isGranted(home: home.root, systemRoot: system.root))
}

@Test func grantedWhenOnlyUserDatabaseReadable() {
    let home = TempHome(); defer { home.remove() }
    let system = TempHome(); defer { system.remove() }
    home.file("Library/Application Support/com.apple.TCC/TCC.db", bytes: 16)
    #expect(FullDiskAccess.isGranted(home: home.root, systemRoot: system.root))
}

@Test func notGrantedWhenDatabaseUnreadable() throws {
    let home = TempHome(); defer { home.remove() }
    let system = TempHome(); defer { system.remove() }
    let db = system.file("Library/Application Support/com.apple.TCC/TCC.db", bytes: 16)
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: db.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: db.path) }
    #expect(!FullDiskAccess.isGranted(home: home.root, systemRoot: system.root))
}

@Test func settingsURLIsAllFilesPane() {
    #expect(FullDiskAccess.settingsURL.absoluteString == "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
}
