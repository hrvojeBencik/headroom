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
}
