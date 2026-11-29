import Foundation

public enum DiskutilParsing {
    /// Physical disk of a volume from `diskutil info -plist` output.
    /// APFS volumes report their physical store (`disk4s2`), whose slice suffix is stripped;
    /// a store that is already a whole disk (`disk4`) is returned as-is.
    /// An APFS volume with a store entry never falls back to `ParentWholeDisk`, which names the
    /// synthesized container disk; an unrecognised store value gives nil.
    /// Other volumes use `ParentWholeDisk`.
    public static func physicalDisk(fromInfoPlist data: Data) -> String? {
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return nil
        }
        if let stores = plist["APFSPhysicalStores"] as? [[String: Any]],
           let store = stores.first?["APFSPhysicalStore"] as? String {
            return wholeDisk(ofStore: store)
        }
        return plist["ParentWholeDisk"] as? String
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

    private static func wholeDisk(ofStore store: String) -> String? {
        guard let match = store.wholeMatch(of: /(disk\d+)(?:s\d+)?/) else { return nil }
        return String(match.1)
    }
}
