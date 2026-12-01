import Foundation

public enum DiskutilParsing {
    /// Physical disk of a volume from `diskutil info -plist` output.
    /// APFS volumes report their physical store (`disk4s2`), whose slice suffix is stripped;
    /// a store that is already a whole disk (`disk4`) is returned as-is.
    /// An APFS volume with a store entry never falls back to `ParentWholeDisk`, which names the
    /// synthesized container disk; an unrecognised store value gives nil.
    /// Other volumes use `ParentWholeDisk`.
    public static func physicalDisk(fromInfoPlist data: Data) -> String? {
        guard let plist = dictionary(data) else { return nil }
        if let stores = plist["APFSPhysicalStores"] as? [[String: Any]],
           let store = stores.first?["APFSPhysicalStore"] as? String {
            return wholeDisk(ofStore: store)
        }
        return plist["ParentWholeDisk"] as? String
    }

    /// Number of `APFSPhysicalStores` entries; 0 for non-APFS volumes and unreadable data.
    /// More than one means the container spans several disks, so no single physical disk can be named.
    public static func apfsPhysicalStoreCount(fromInfoPlist data: Data) -> Int {
        (dictionary(data)?["APFSPhysicalStores"] as? [Any])?.count ?? 0
    }

    /// The `Internal` flag of `diskutil info -plist` output, or nil when it is missing or unreadable.
    public static func isInternal(fromInfoPlist data: Data) -> Bool? {
        dictionary(data)?["Internal"] as? Bool
    }

    /// Volume names on one physical disk from the full `diskutil list -plist` output (no disk argument).
    /// APFS volumes live in a synthesized container disk, so this takes the entry whose `DeviceIdentifier`
    /// is `disk` (its `Partitions` names) plus every entry whose `APFSPhysicalStores` name a slice of `disk`
    /// (its `APFSVolumes` names). Empty names and "EFI" are skipped; order is kept.
    public static func volumeNames(onPhysicalDisk disk: String, fromFullListPlist data: Data) -> [String] {
        guard let entries = dictionary(data)?["AllDisksAndPartitions"] as? [[String: Any]] else { return [] }
        func names(_ entry: [String: Any], _ key: String) -> [String] {
            (entry[key] as? [[String: Any]] ?? []).compactMap { $0["VolumeName"] as? String }
                .filter { !$0.isEmpty && $0 != "EFI" }
        }
        var result: [String] = []
        for entry in entries {
            if entry["DeviceIdentifier"] as? String == disk { result += names(entry, "Partitions") }
            if isContainer(entry, onPhysicalDisk: disk) { result += names(entry, "APFSVolumes") }
        }
        return result
    }

    /// Volume UUIDs (uppercased) on one physical disk from the full `diskutil list -plist` output, mounted or not.
    /// Takes the `VolumeUUID` of the disk's own `Partitions` plus the `APFSVolumes` of every container whose
    /// `APFSPhysicalStores` name a slice of `disk`. Nil when the listing is unreadable.
    public static func volumeUUIDs(onPhysicalDisk disk: String, fromFullListPlist data: Data) -> Set<String>? {
        guard let entries = dictionary(data)?["AllDisksAndPartitions"] as? [[String: Any]] else { return nil }
        func uuids(_ entry: [String: Any], _ key: String) -> [String] {
            (entry[key] as? [[String: Any]] ?? []).compactMap { ($0["VolumeUUID"] as? String)?.uppercased() }
        }
        var result: Set<String> = []
        for entry in entries {
            if entry["DeviceIdentifier"] as? String == disk { result.formUnion(uuids(entry, "Partitions")) }
            if isContainer(entry, onPhysicalDisk: disk) { result.formUnion(uuids(entry, "APFSVolumes")) }
        }
        return result
    }

    /// Process name from text like `dissented by PID 812 (/Applications/Visual Studio Code.app/...)`.
    public static func blockingProcess(fromEjectError message: String) -> String? {
        guard let match = message.firstMatch(of: /dissented by PID \d+ \((.+?)\)(?:\s|$)/) else { return nil }
        let path = String(match.1)
        let components = path.split(separator: "/").map(String.init)
        if let app = components.first(where: { $0.hasSuffix(".app") }) {
            return String(app.dropLast(4))
        }
        return components.last
    }

    /// An APFS container entry whose physical store is a slice of `disk`.
    private static func isContainer(_ entry: [String: Any], onPhysicalDisk disk: String) -> Bool {
        let stores = (entry["APFSPhysicalStores"] as? [[String: Any]] ?? []).compactMap { $0["DeviceIdentifier"] as? String }
        return stores.contains { $0.wholeMatch(of: /(disk\d+)s\d+/)?.1 == Substring(disk) }
    }

    private static func dictionary(_ data: Data) -> [String: Any]? {
        try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    }

    private static func wholeDisk(ofStore store: String) -> String? {
        guard let match = store.wholeMatch(of: /(disk\d+)(?:s\d+)?/) else { return nil }
        return String(match.1)
    }
}
