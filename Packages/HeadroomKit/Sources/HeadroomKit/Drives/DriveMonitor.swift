import AppKit
import DiskArbitration
import Foundation

public enum DriveEvent: Sendable {
    case mounted(Drive)
    case unmounted(volumeUUID: String)
    case renamed(Drive)
}

public protocol DriveMonitoring: Sendable {
    func currentDrives() async -> [Drive]
    func events() -> AsyncStream<DriveEvent>
}

public final class DriveMonitor: DriveMonitoring, @unchecked Sendable {
    private let runner: any ProcessRunning
    private let lock = NSLock()
    private var uuidByMountPath: [String: String] = [:]

    public init(runner: any ProcessRunning) {
        self.runner = runner
    }

    /// Pure filter: external, non-network, not a disk image, not the startup volume.
    static func isEligibleExternal(description: [String: Any], mountPath: URL) -> Bool {
        guard mountPath.standardizedFileURL.path != "/" else { return false }
        guard (description[kDADiskDescriptionDeviceInternalKey as String] as? Bool) == false else { return false }
        if (description[kDADiskDescriptionVolumeNetworkKey as String] as? Bool) == true { return false }
        if (description[kDADiskDescriptionDeviceModelKey as String] as? String) == "Disk Image" { return false }
        return true
    }

    public func currentDrives() async -> [Drive] {
        let snapshot = withLock { uuidByMountPath }
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? []
        var drives: [Drive] = []
        for url in urls {
            if let drive = await buildDrive(at: url) { drives.append(drive) }
        }
        let fresh = Dictionary(drives.compactMap { d in d.mountPath.map { (Self.key($0), d.volumeUUID) } },
                               uniquingKeysWith: { _, last in last })
        let mounted = Set(urls.map(Self.key))
        withLock {
            uuidByMountPath = Self.mergedMountMap(current: uuidByMountPath, snapshot: snapshot,
                                                  mountedPaths: mounted, fresh: fresh)
        }
        return drives
    }

    /// Merges a fresh enumeration into the mount path → UUID map without dropping entries
    /// that mount events added while the enumeration ran.
    /// Removes only entries that were in `snapshot`, are unchanged since, and whose path is no longer mounted.
    static func mergedMountMap(current: [String: String], snapshot: [String: String],
                               mountedPaths: Set<String>, fresh: [String: String]) -> [String: String] {
        var map = current
        for (path, uuid) in snapshot where !mountedPaths.contains(path) && map[path] == uuid {
            map.removeValue(forKey: path)
        }
        for (path, uuid) in fresh {
            map[path] = uuid
        }
        return map
    }

    public func events() -> AsyncStream<DriveEvent> {
        AsyncStream { continuation in
            let center = NSWorkspace.shared.notificationCenter
            let names: [Notification.Name] = [
                NSWorkspace.didMountNotification,
                NSWorkspace.didUnmountNotification,
                NSWorkspace.didRenameVolumeNotification,
            ]
            let tokens = names.map { name in
                center.addObserver(forName: name, object: nil, queue: nil) { [self] note in
                    guard let url = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
                    let name = note.name
                    Task { await handle(name: name, url: url, continuation: continuation) }
                }
            }
            nonisolated(unsafe) let observers = tokens
            continuation.onTermination = { _ in
                for token in observers { center.removeObserver(token) }
            }
        }
    }

    private func handle(name: Notification.Name, url: URL, continuation: AsyncStream<DriveEvent>.Continuation) async {
        let key = Self.key(url)
        if name == NSWorkspace.didUnmountNotification {
            let uuid = withLock { uuidByMountPath.removeValue(forKey: key) }
            if let uuid { continuation.yield(.unmounted(volumeUUID: uuid)) }
            return
        }
        guard let drive = await buildDrive(at: url) else { return }
        withLock {
            uuidByMountPath = uuidByMountPath.filter { $0.value != drive.volumeUUID }
            uuidByMountPath[key] = drive.volumeUUID
        }
        continuation.yield(name == NSWorkspace.didMountNotification ? .mounted(drive) : .renamed(drive))
    }

    private func buildDrive(at url: URL) async -> Drive? {
        guard let session = DASessionCreate(kCFAllocatorDefault),
              let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, url as CFURL),
              let description = DADiskCopyDescription(disk) as? [String: Any],
              Self.isEligibleExternal(description: description, mountPath: url),
              let bsdName = description[kDADiskDescriptionMediaBSDNameKey as String] as? String,
              let values = try? url.resourceValues(forKeys: [
                  .volumeLocalizedNameKey, .volumeUUIDStringKey, .volumeTotalCapacityKey,
                  .volumeAvailableCapacityForImportantUsageKey,
              ]),
              let uuid = values.volumeUUIDString
        else { return nil }

        let format = DriveFormat(volumeKind: description[kDADiskDescriptionVolumeKindKey as String] as? String ?? "")
        let physical = await physicalDisk(bsdName: bsdName, isAPFS: format == .apfs, fallbackFrom: disk)
        return Drive(
            volumeUUID: uuid,
            name: values.volumeLocalizedName ?? url.lastPathComponent,
            bsdName: bsdName,
            physicalDiskBsdName: physical.disk,
            physicalDiskResolved: physical.resolved,
            format: format,
            capacityBytes: Int64(values.volumeTotalCapacity ?? 0),
            freeBytes: values.volumeAvailableCapacityForImportantUsage ?? 0,
            mountPath: url
        )
    }

    private func physicalDisk(bsdName: String, isAPFS: Bool, fallbackFrom disk: DADisk) async -> (disk: String, resolved: Bool) {
        var info: Data?
        if let result = try? await runner.run("diskutil", ["info", "-plist", bsdName], timeout: .seconds(10)),
           result.exitCode == 0 {
            info = Data(result.stdout.utf8)
        }
        var daWholeDisk: String?
        if let whole = DADiskCopyWholeDisk(disk), let cName = DADiskGetBSDName(whole) {
            daWholeDisk = String(cString: cName)
        }
        return Self.resolvePhysicalDisk(infoPlist: info, isAPFS: isAPFS, daWholeDisk: daWholeDisk, bsdName: bsdName)
    }

    /// Pure resolution of a volume's physical disk.
    /// Parsed `diskutil info` wins; an APFS volume is resolved only with exactly one physical store.
    /// The DiskArbitration whole disk is a fallback, resolved only for non-APFS volumes
    /// (for APFS it is the synthesized container). The volume's own BSD name is never resolved.
    static func resolvePhysicalDisk(infoPlist: Data?, isAPFS: Bool, daWholeDisk: String?,
                                    bsdName: String) -> (disk: String, resolved: Bool) {
        if let infoPlist, let parsed = DiskutilParsing.physicalDisk(fromInfoPlist: infoPlist) {
            let stores = DiskutilParsing.apfsPhysicalStoreCount(fromInfoPlist: infoPlist)
            return (parsed, isAPFS ? stores == 1 : stores <= 1)
        }
        if let daWholeDisk { return (daWholeDisk, !isAPFS) }
        return (bsdName, false)
    }

    private static func key(_ url: URL) -> String { url.standardizedFileURL.path }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}
