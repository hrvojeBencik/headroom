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

    @Test func volumeNamesFromCapturedAPFSImage() throws {
        let data = try fixture("diskutil-list-apfs-image")
        #expect(DiskutilParsing.volumeNames(onPhysicalDisk: "disk46", fromFullListPlist: data) == ["FixtureVol"])
        // The synthesized container disk is not a physical disk, and disk4 is not a prefix match for disk46.
        #expect(DiskutilParsing.volumeNames(onPhysicalDisk: "disk47", fromFullListPlist: data).isEmpty)
        #expect(DiskutilParsing.volumeNames(onPhysicalDisk: "disk4", fromFullListPlist: data).isEmpty)
    }

    @Test func volumeNamesCombinePartitionsAndContainersAndSkipEFI() throws {
        let data = try plist(["AllDisksAndPartitions": [
            ["DeviceIdentifier": "disk4", "Partitions": [
                ["DeviceIdentifier": "disk4s1", "VolumeName": "EFI"],
                ["DeviceIdentifier": "disk4s2", "VolumeName": "Plain"],
                ["DeviceIdentifier": "disk4s3", "VolumeName": ""],
                ["DeviceIdentifier": "disk4s4", "Content": "Apple_APFS"],
            ]],
            ["DeviceIdentifier": "disk5", "APFSPhysicalStores": [["DeviceIdentifier": "disk4s4"]], "APFSVolumes": [
                ["DeviceIdentifier": "disk5s1", "VolumeName": "T7 1"],
                ["DeviceIdentifier": "disk5s2", "VolumeName": ""],
            ]],
            ["DeviceIdentifier": "disk6", "APFSPhysicalStores": [["DeviceIdentifier": "disk9s2"]], "APFSVolumes": [
                ["DeviceIdentifier": "disk6s1", "VolumeName": "Other"],
            ]],
        ]])
        #expect(DiskutilParsing.volumeNames(onPhysicalDisk: "disk4", fromFullListPlist: data) == ["Plain", "T7 1"])
    }

    @Test func volumeNamesGarbageGivesEmpty() throws {
        #expect(DiskutilParsing.volumeNames(onPhysicalDisk: "disk4", fromFullListPlist: Data("nope".utf8)).isEmpty)
        #expect(DiskutilParsing.volumeNames(onPhysicalDisk: "disk4", fromFullListPlist: try plist(["Other": 1])).isEmpty)
    }
    /// disk4 holds a plain partition and an APFS container (disk5) with one mounted and one unmounted volume.
    private func listWithUnmountedVolume() throws -> Data {
        try plist(["AllDisksAndPartitions": [
            ["DeviceIdentifier": "disk4", "Partitions": [
                ["DeviceIdentifier": "disk4s1", "VolumeName": "EFI", "VolumeUUID": "0E239BC6-F960-3107-89CF-1C97F78BB46B"],
                ["DeviceIdentifier": "disk4s2", "VolumeName": "Plain", "VolumeUUID": "aaaaaaaa-1111-2222-3333-444444444444",
                 "MountPoint": "/Volumes/Plain"],
                ["DeviceIdentifier": "disk4s3", "Content": "Apple_APFS"],
            ]],
            ["DeviceIdentifier": "disk5", "APFSPhysicalStores": [["DeviceIdentifier": "disk4s3"]], "APFSVolumes": [
                ["DeviceIdentifier": "disk5s1", "VolumeName": "T7", "VolumeUUID": "BBBBBBBB-1111-2222-3333-444444444444",
                 "MountPoint": "/Volumes/T7"],
                ["DeviceIdentifier": "disk5s2", "VolumeName": "Hidden", "VolumeUUID": "CCCCCCCC-1111-2222-3333-444444444444"],
            ]],
            ["DeviceIdentifier": "disk6", "APFSPhysicalStores": [["DeviceIdentifier": "disk9s2"]], "APFSVolumes": [
                ["DeviceIdentifier": "disk6s1", "VolumeName": "Other", "VolumeUUID": "DDDDDDDD-1111-2222-3333-444444444444"],
            ]],
            ["DeviceIdentifier": "disk44", "Partitions": [
                ["DeviceIdentifier": "disk44s1", "VolumeName": "Prefix", "VolumeUUID": "EEEEEEEE-1111-2222-3333-444444444444"],
            ]],
        ]])
    }

    @Test func volumeUUIDsIncludeUnmountedVolumesOfTheDisk() throws {
        let uuids = DiskutilParsing.volumeUUIDs(onPhysicalDisk: "disk4", fromFullListPlist: try listWithUnmountedVolume())
        #expect(uuids == ["0E239BC6-F960-3107-89CF-1C97F78BB46B", "AAAAAAAA-1111-2222-3333-444444444444",
                          "BBBBBBBB-1111-2222-3333-444444444444", "CCCCCCCC-1111-2222-3333-444444444444"])
    }

    @Test func volumeUUIDsFromCapturedAPFSImage() throws {
        let data = try fixture("diskutil-list-apfs-image")
        #expect(DiskutilParsing.volumeUUIDs(onPhysicalDisk: "disk46", fromFullListPlist: data) == ["B986BDC7-3CE1-40B1-8C85-C8808B378C06"])
        #expect(DiskutilParsing.volumeUUIDs(onPhysicalDisk: "disk4", fromFullListPlist: data) == [])
    }

    @Test func volumeUUIDsUnreadableGivesNil() throws {
        #expect(DiskutilParsing.volumeUUIDs(onPhysicalDisk: "disk4", fromFullListPlist: Data("nope".utf8)) == nil)
        #expect(DiskutilParsing.volumeUUIDs(onPhysicalDisk: "disk4", fromFullListPlist: try plist(["Other": 1])) == nil)
    }
}
