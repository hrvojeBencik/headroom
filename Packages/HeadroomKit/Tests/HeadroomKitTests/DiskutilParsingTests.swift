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

    private func plist(_ dict: [String: Any]) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
    }

    @Test func apfsStoreSliceIsStripped() throws {
        let data = try plist(["APFSPhysicalStores": [["APFSPhysicalStore": "disk12s3"]], "ParentWholeDisk": "disk13"])
        #expect(DiskutilParsing.physicalDisk(fromInfoPlist: data) == "disk12")
    }

    @Test func apfsStoreWholeDiskIsReturnedAsIs() throws {
        let data = try plist(["APFSPhysicalStores": [["APFSPhysicalStore": "disk4"]], "ParentWholeDisk": "disk5"])
        #expect(DiskutilParsing.physicalDisk(fromInfoPlist: data) == "disk4")
    }

    @Test func malformedAPFSStoreNeverFallsBackToParentWholeDisk() throws {
        let data = try plist(["APFSPhysicalStores": [["APFSPhysicalStore": "weird"]], "ParentWholeDisk": "disk5"])
        #expect(DiskutilParsing.physicalDisk(fromInfoPlist: data) == nil)
    }

    @Test func nonAPFSUsesParentWholeDisk() throws {
        #expect(DiskutilParsing.physicalDisk(fromInfoPlist: try plist(["ParentWholeDisk": "disk7"])) == "disk7")
    }

    @Test func apfsStoreCount() throws {
        #expect(DiskutilParsing.apfsPhysicalStoreCount(fromInfoPlist: try fixture("diskutil-info-apfs")) == 1)
        #expect(DiskutilParsing.apfsPhysicalStoreCount(fromInfoPlist: try fixture("diskutil-info-exfat")) == 0)
        let two = try plist(["APFSPhysicalStores": [["APFSPhysicalStore": "disk4s2"], ["APFSPhysicalStore": "disk5s2"]]])
        #expect(DiskutilParsing.apfsPhysicalStoreCount(fromInfoPlist: two) == 2)
        #expect(DiskutilParsing.apfsPhysicalStoreCount(fromInfoPlist: Data("nope".utf8)) == 0)
    }

    @Test func internalFlag() throws {
        #expect(DiskutilParsing.isInternal(fromInfoPlist: try fixture("diskutil-info-apfs")) == false)
        #expect(DiskutilParsing.isInternal(fromInfoPlist: try plist(["Internal": true])) == true)
        #expect(DiskutilParsing.isInternal(fromInfoPlist: try plist(["DeviceIdentifier": "disk4"])) == nil)
        #expect(DiskutilParsing.isInternal(fromInfoPlist: Data("nope".utf8)) == nil)
    }

    @Test func garbageGivesNil() {
        #expect(DiskutilParsing.physicalDisk(fromInfoPlist: Data("nope".utf8)) == nil)
    }

    @Test func blockingProcessParsed() {
        #expect(DiskutilParsing.blockingProcess(fromEjectError: "Unmount of disk4 failed: at least one volume could not be unmounted\nUnmount was dissented by PID 812 (/Applications/Visual Studio Code.app/Contents/MacOS/Electron)") == "Visual Studio Code")
        #expect(DiskutilParsing.blockingProcess(fromEjectError: "dissented by PID 5 (/usr/bin/mdworker)") == "mdworker")
        #expect(DiskutilParsing.blockingProcess(fromEjectError: "Volume busy") == nil)
    }

    @Test func volumeNamesFromListPlist() throws {
        let data = try plist(["AllDisksAndPartitions": [
            ["DeviceIdentifier": "disk4", "Partitions": [
                ["DeviceIdentifier": "disk4s1", "VolumeName": "EFI"],
                ["DeviceIdentifier": "disk4s2", "Content": "Apple_APFS"],
                ["DeviceIdentifier": "disk4s3", "VolumeName": ""],
            ]],
            ["DeviceIdentifier": "disk5", "APFSVolumes": [
                ["DeviceIdentifier": "disk5s1", "VolumeName": "T7 1"],
                ["DeviceIdentifier": "disk5s2", "VolumeName": ""],
                ["DeviceIdentifier": "disk5s3", "VolumeName": "Data"],
            ]],
        ]])
        #expect(DiskutilParsing.volumeNames(fromListPlist: data) == ["EFI", "T7 1", "Data"])
    }

    @Test func volumeNamesGarbageGivesEmpty() throws {
        #expect(DiskutilParsing.volumeNames(fromListPlist: Data("nope".utf8)).isEmpty)
        #expect(DiskutilParsing.volumeNames(fromListPlist: try plist(["Other": 1])).isEmpty)
    }
}
