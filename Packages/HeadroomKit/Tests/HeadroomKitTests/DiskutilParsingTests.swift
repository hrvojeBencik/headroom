import Testing
import Foundation
@testable import HeadroomKit

@Suite struct DiskutilParsingTests {
    private func fixture(_ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "plist", subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    @Test func physicalDiskFromAPFSFixture() throws {
        #expect(DiskutilParsing.physicalDisk(fromInfoPlist: try fixture("diskutil-info-apfs")) == "disk46")
    }

    @Test func physicalDiskFromExFATFixture() throws {
        #expect(DiskutilParsing.physicalDisk(fromInfoPlist: try fixture("diskutil-info-exfat")) == "disk46")
    }

    @Test func garbageGivesNil() {
        #expect(DiskutilParsing.physicalDisk(fromInfoPlist: Data("nope".utf8)) == nil)
    }

    @Test func blockingProcessParsed() {
        #expect(DiskutilParsing.blockingProcess(fromEjectError: "Unmount of disk4 failed: at least one volume could not be unmounted\nUnmount was dissented by PID 812 (/Applications/Visual Studio Code.app/Contents/MacOS/Electron)") == "Visual Studio Code")
        #expect(DiskutilParsing.blockingProcess(fromEjectError: "dissented by PID 5 (/usr/bin/mdworker)") == "mdworker")
        #expect(DiskutilParsing.blockingProcess(fromEjectError: "Volume busy") == nil)
    }
}
