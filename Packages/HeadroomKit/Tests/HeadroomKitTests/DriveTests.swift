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
}
