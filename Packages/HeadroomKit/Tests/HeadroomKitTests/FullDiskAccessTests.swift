import Foundation
import Testing
@testable import HeadroomKit

@Test func notGrantedWhenTCCDatabaseMissing() {
    let home = TempHome(); defer { home.remove() }
    #expect(!FullDiskAccess.isGranted(home: home.root))
}

@Test func grantedWhenReadable() {
    let home = TempHome(); defer { home.remove() }
    home.file("Library/Application Support/com.apple.TCC/TCC.db", bytes: 16)
    #expect(FullDiskAccess.isGranted(home: home.root))
}

@Test func settingsURLIsAllFilesPane() {
    #expect(FullDiskAccess.settingsURL.absoluteString == "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
}
