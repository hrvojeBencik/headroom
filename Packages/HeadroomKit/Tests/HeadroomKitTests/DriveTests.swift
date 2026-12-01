import Testing
import Foundation
import DiskArbitration
@testable import HeadroomKit

@Suite struct DriveTests {
    @Test func ratings() {
        #expect(DriveFormat(volumeKind: "apfs").rating == .ready)
        #expect(DriveFormat(volumeKind: "hfs").rating == .usable)
        #expect(DriveFormat(volumeKind: "exfat").rating == .notSuitable)
        #expect(DriveFormat(volumeKind: "msdos").rating == .notSuitable)
        #expect(DriveFormat(volumeKind: "ntfs").rating == .notSuitable)
        #expect(DriveFormat.exfat.ratingMessage == "Breaks file permissions and links that git, Xcode and Gradle need.")
        #expect(DriveFormat.apfs.ratingMessage == "Ready for projects and caches.")
        #expect(DriveFormat.hfs.ratingMessage == "Works. APFS is faster on SSDs.")
    }

    @Test func volumeKindMapping() {
        #expect(DriveFormat(volumeKind: "APFS") == .apfs)
        #expect(DriveFormat(volumeKind: "ExFAT") == .exfat)
        #expect(DriveFormat(volumeKind: "zfs") == .other)
        #expect(DriveFormat.other.rating == .notSuitable)
        #expect(DriveFormat.other.ratingMessage == DriveFormat.exfat.ratingMessage)
    }

    private func description(internal isInternal: Bool = false, network: Bool = false, model: String = "Portable SSD") -> [String: Any] {
        [
            kDADiskDescriptionDeviceInternalKey as String: isInternal,
            kDADiskDescriptionVolumeNetworkKey as String: network,
            kDADiskDescriptionDeviceModelKey as String: model,
        ]
    }

    @Test func eligibility() {
        let usb = URL(filePath: "/Volumes/SSD")
        #expect(DriveMonitor.isEligibleExternal(description: description(), mountPath: usb))
        #expect(!DriveMonitor.isEligibleExternal(description: description(internal: true), mountPath: usb))
        #expect(!DriveMonitor.isEligibleExternal(description: description(network: true), mountPath: usb))
        #expect(!DriveMonitor.isEligibleExternal(description: description(model: "Disk Image"), mountPath: usb))
        #expect(!DriveMonitor.isEligibleExternal(description: description(), mountPath: URL(filePath: "/")))
    }

    @Test func mountMapMergeKeepsConcurrentMountsAndDropsOnlyVanished() {
        let snapshot = ["/Volumes/A": "uuid-a", "/Volumes/B": "uuid-b"]
        // While the enumeration ran, /Volumes/C mounted (added by an event) and A got a new UUID by erase.
        let current = ["/Volumes/A": "uuid-a", "/Volumes/B": "uuid-b", "/Volumes/C": "uuid-c"]
        let merged = DriveMonitor.mergedMountMap(
            current: current, snapshot: snapshot,
            mountedPaths: ["/Volumes/A"], fresh: ["/Volumes/A": "uuid-a2"])
        #expect(merged == ["/Volumes/A": "uuid-a2", "/Volumes/C": "uuid-c"])
    }

    @Test func mountMapMergeKeepsEntryChangedSinceSnapshot() {
        // B vanished from the enumeration, but an event re-mapped it meanwhile, so it stays.
        let merged = DriveMonitor.mergedMountMap(
            current: ["/Volumes/B": "uuid-new"], snapshot: ["/Volumes/B": "uuid-old"],
            mountedPaths: [], fresh: [:])
        #expect(merged == ["/Volumes/B": "uuid-new"])
    }

    @Test func mountMapMergeDropsOldPathOfRenamedVolume() {
        let merged = DriveMonitor.mergedMountMap(
            current: ["/Volumes/Old": "uuid-a"], snapshot: ["/Volumes/Old": "uuid-a"],
            mountedPaths: ["/Volumes/New"], fresh: ["/Volumes/New": "uuid-a"])
        #expect(merged == ["/Volumes/New": "uuid-a"])
    }

    private func info(_ dict: [String: Any]) -> Data {
        try! PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
    }

    @Test func resolvesAPFSFromSingleStore() {
        let r = DriveMonitor.resolvePhysicalDisk(
            infoPlist: info(["APFSPhysicalStores": [["APFSPhysicalStore": "disk4s2"]], "ParentWholeDisk": "disk5"]),
            isAPFS: true, daWholeDisk: "disk5", bsdName: "disk5s1")
        #expect(r.disk == "disk4" && r.resolved)
    }

    @Test func multipleStoresAreUnresolved() {
        let r = DriveMonitor.resolvePhysicalDisk(
            infoPlist: info(["APFSPhysicalStores": [["APFSPhysicalStore": "disk4s2"], ["APFSPhysicalStore": "disk6s2"]]]),
            isAPFS: true, daWholeDisk: "disk5", bsdName: "disk5s1")
        #expect(r.disk == "disk4" && !r.resolved)
    }

    @Test func apfsFallbackToDAWholeDiskIsUnresolved() {
        let r = DriveMonitor.resolvePhysicalDisk(infoPlist: nil, isAPFS: true, daWholeDisk: "disk5", bsdName: "disk5s1")
        #expect(r.disk == "disk5" && !r.resolved)
        let malformed = DriveMonitor.resolvePhysicalDisk(
            infoPlist: info(["APFSPhysicalStores": [["APFSPhysicalStore": "weird"]]]),
            isAPFS: true, daWholeDisk: "disk5", bsdName: "disk5s1")
        #expect(malformed.disk == "disk5" && !malformed.resolved)
    }

    @Test func apfsWithoutStoreEntryIsUnresolved() {
        let r = DriveMonitor.resolvePhysicalDisk(infoPlist: info(["ParentWholeDisk": "disk5"]),
                                                 isAPFS: true, daWholeDisk: "disk5", bsdName: "disk5s1")
        #expect(!r.resolved)
    }

    @Test func nonAPFSResolvesFromParentOrDAWholeDisk() {
        let parsed = DriveMonitor.resolvePhysicalDisk(infoPlist: info(["ParentWholeDisk": "disk7"]),
                                                      isAPFS: false, daWholeDisk: "disk7", bsdName: "disk7s1")
        #expect(parsed.disk == "disk7" && parsed.resolved)
        let fallback = DriveMonitor.resolvePhysicalDisk(infoPlist: nil, isAPFS: false, daWholeDisk: "disk7", bsdName: "disk7s1")
        #expect(fallback.disk == "disk7" && fallback.resolved)
    }

    @Test func noWholeDiskAtAllIsUnresolved() {
        let r = DriveMonitor.resolvePhysicalDisk(infoPlist: nil, isAPFS: false, daWholeDisk: nil, bsdName: "disk7s1")
        #expect(r.disk == "disk7s1" && !r.resolved)
    }
}
