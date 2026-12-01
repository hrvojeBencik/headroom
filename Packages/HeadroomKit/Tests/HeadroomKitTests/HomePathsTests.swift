import Testing
import Foundation
@testable import HeadroomKit

@Test func expandsTildeAgainstInjectedHome() {
    let paths = HomePaths(home: URL(filePath: "/tmp/fakehome"))
    #expect(paths.expand("~/.gradle/caches").path == "/tmp/fakehome/.gradle/caches")
    #expect(paths.expand("/usr/bin").path == "/usr/bin")
}

@Test func applicationSupportIsUnderHome() {
    #expect(AppDirectories.applicationSupport(home: URL(filePath: "/h")).path == "/h/Library/Application Support/Headroom")
}

@Test func tempHomeRootIsResolved() {
    let t = TempHome(); defer { t.remove() }
    #expect(t.root.path.hasPrefix("/private/"))
}
