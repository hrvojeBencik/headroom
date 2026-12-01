import Foundation

// MARK: Recovery

/// What `recoverInterrupted` did, for the app to put into words. Paths are absolute.
public enum RecoveryOutcome: Sendable, Equatable {
    /// A move was finished up to the link: the folder is on the drive and its internal backup still exists, so the user
    /// should check it before deleting the backup.
    case completedMove(source: String)
    /// A move was cancelled or undone: the folder is at `source`, as before. `copyLeftOnDrive` names a drive copy that
    /// may remain (the drive was not mounted, the copy is used by a saved relocation, or it could not be removed).
    case rolledBack(source: String, copyLeftOnDrive: String?)
    /// A move back was cancelled: the folder is still on the drive named `driveName` (nil when unknown), linked from
    /// `source`.
    case restoreRolledBack(source: String, driveName: String?)
    /// A move back finished: the folder is at `source`; the drive copy at `driveCopy` stays until it is deleted.
    case restoreFinished(source: String, driveCopy: String)
    /// A repair was cancelled or undone: the folder is at `source`, as before.
    case repairRolledBack(source: String)
    /// A repair finished. `leftover` names the merged folder when it could not be removed.
    case repairFinished(source: String, leftover: String?)
    /// Nothing was changed: recovery needs the drive. `name` is nil when neither a mounted drive nor a saved record names
    /// it. The journal is kept, so recovery runs again.
    case connectDrive(name: String?, source: String)
    /// Nothing was deleted and these paths need the user's attention. The journal is kept, except after a repair whose
    /// source folder is intact, where only a leftover tombstone is named.
    case manualAttention(paths: [String])
}

/// What recovery reads before acting on a journal entry.
private struct Interrupted {
    let entry: JournalEntry
    /// S: the internal path.
    let source: URL
    let record: Relocation?
    /// The drive with the entry's volume UUID, when it is mounted.
    let drive: Drive?
    /// D on the mounted drive: the record's destination when a record exists (the mount path may have changed since the
    /// entry was written), otherwise the journaled destination when it sits strictly inside the current mount path.
    /// Nil when the drive is not mounted or the folder cannot be placed on it; drive paths are then never touched.
    let dest: URL?
    let driveName: String?

    /// D as journaled at operation time.
    var journaledDest: URL { Files.plain(URL(filePath: entry.destination)) }
    var destPresent: Bool { dest.map { Files.kind($0, followingLinks: true) == .directory } ?? false }
    /// S is a link that leads nowhere.
    var sourceDangles: Bool { Files.kind(source) == .link && Files.kind(source, followingLinks: true) == .missing }

    /// S is a link to D as journaled.
    var sourceLinksToJournaledDest: Bool {
        Files.linkTarget(source).map { Files.comparable($0) == Files.comparable(journaledDest) } ?? false
    }

    /// S is a link to the drive folder: to D on the mounted drive, or to D as journaled.
    var sourceLinksToDest: Bool {
        guard let target = Files.linkTarget(source).map(Files.comparable) else { return false }
        return target == Files.comparable(journaledDest) || dest.map { target == Files.comparable($0) } == true
    }
}

extension Relocator {
    /// Finishes or rolls back an operation the app was killed in, deciding from the file system with the journal phase
    /// as a hint. Never deletes the entry's `preservedPath`. Returns what it did, or nil when nothing was in flight.
    /// The journal stays (`manualAttention` or `connectDrive`) whenever the state is not one the rules recognise or a
    /// step needs a drive that is not mounted.
    public func recoverInterrupted(drives: [Drive]) async throws -> RecoveryOutcome? {
        guard let entry = try await journal.current() else { return nil }
        let record = try await store.all().first { $0.id == entry.relocationId }
        let drive = drives.first { $0.volumeUUID == entry.driveVolumeUUID && connectedMount($0) != nil }
        let mount = drive.flatMap { connectedMount($0) }
        let s = Interrupted(entry: entry, source: Files.plain(URL(filePath: entry.source)), record: record, drive: drive,
                            dest: mount.flatMap { Self.driveFolder(entry, record: record, mount: $0) },
                            driveName: drive?.name ?? record?.driveName)
        switch entry.operation {
        case .relocate: return try await recoverRelocate(s)
        case .restore: return try await recoverRestore(s)
        case .repair: return try await recoverRepair(s)
        }
    }

    private static func driveFolder(_ entry: JournalEntry, record: Relocation?, mount: URL) -> URL? {
        let candidate = if let record, record.driveVolumeUUID == entry.driveVolumeUUID,
                           Relocation.isValidDestinationPath(record.destinationPath) {
            Files.destination(mount, record.destinationPath)
        } else {
            Files.plain(URL(filePath: entry.destination))
        }
        let c = Files.comparable(candidate), m = Files.comparable(mount)
        guard c.count > m.count, Files.isInside(c, m), c != m + ["headroom"] else { return nil }
        return candidate
    }

    // MARK: Relocate entries

    private func recoverRelocate(_ s: Interrupted) async throws -> RecoveryOutcome {
        let backup = Files.backupURL(for: s.source)
        let name = path(s.source)
        let sourceKind = Files.kind(s.source), backupKind = Files.kind(backup)
        let manual = RecoveryOutcome.manualAttention(paths: [name, path(backup), path(s.journaledDest)])

        // 1. The source is intact: discard the copy.
        if sourceKind == .directory && backupKind == .missing {
            let left = await discardDriveCopy(s, backup: backup)
            try await journal.clear()
            return .rolledBack(source: name, copyLeftOnDrive: left)
        }

        // Ruling 19: linked to the journaled drive folder while the drive is away. The move may be complete, so nothing
        // changes until the drive is back.
        if sourceKind == .link && s.sourceLinksToJournaledDest && s.drive == nil {
            return .connectDrive(name: s.driveName, source: name)
        }

        // 2. Moved and linked: keep everything and let the user confirm or undo.
        if backupKind == .directory && sourceKind == .link && s.sourceLinksToDest, let dest = s.dest, s.destPresent {
            if s.record == nil {
                guard let record = await recoveredRecord(s, dest: dest, backup: backup) else { return manual }
                try await store.upsert(record)
                if let drive = s.drive, let mount = connectedMount(drive) { try? await writeMarker(drive: drive, mount: mount) }
            }
            try await journal.clear()
            return .completedMove(source: name)
        }

        // 3. The source was renamed but is not linked to the copy (the link leads elsewhere, or the drive is mounted and
        // the copy is missing): put it back.
        if backupKind == .directory && (sourceKind == .missing || sourceKind == .link) {
            let pathGuard = try await recoveryGuard(s)
            let oldLink = try? FileManager.default.destinationOfSymbolicLink(atPath: s.source.path(percentEncoded: false))
            do {
                if sourceKind == .link {
                    try pathGuard.check(s.source, for: .remove, within: s.source)
                    try Files.removeLink(s.source)
                }
                try pathGuard.check(backup, for: .rename, within: nil)
                try pathGuard.check(s.source, for: .rename, within: nil)
                try rename(backup, s.source)
            } catch {
                Self.log.error("Recovery could not rename the backup back: \(String(describing: error), privacy: .private)")
                if let oldLink, Files.kind(s.source) == .missing, (try? pathGuard.check(s.source, for: .link, within: s.source)) != nil {
                    try? FileManager.default.createSymbolicLink(atPath: s.source.path(percentEncoded: false), withDestinationPath: oldLink)
                }
                return manual
            }
            // A saved record means the copy was in use, so it is kept; the record goes, as the move was undone.
            let left = await discardDriveCopy(s, backup: backup)
            if s.record != nil {
                try await store.remove(id: s.entry.relocationId)
                if let drive = s.drive, let mount = connectedMount(drive) { try? await writeMarker(drive: drive, mount: mount) }
            }
            try await journal.clear()
            return .rolledBack(source: name, copyLeftOnDrive: left)
        }

        // 4. Source and backup both missing, or a state the rules do not cover: delete nothing.
        return manual
    }

    /// Deletes the relocate's drive copy when it may: the drive is mounted, the copy is the entry's `createdPath`, it
    /// does not overlap the source or its backup, and no saved relocation on the drive uses it. Returns the path of a
    /// copy that may remain on the drive.
    private func discardDriveCopy(_ s: Interrupted, backup: URL) async -> String? {
        guard let dest = s.dest else { return path(s.journaledDest) }
        guard Files.kind(dest) != .missing else { return nil }
        let created = s.entry.createdPath
        let d = Files.comparable(dest)
        let overlaps = { (other: URL) in let o = Files.comparable(other); return Files.isInside(d, o) || Files.isInside(o, d) }
        guard !created.isEmpty, Files.comparable(Files.plain(URL(filePath: created))) == Files.comparable(s.journaledDest),
              !overlaps(Files.plain(URL(filePath: s.entry.preservedPath))), !overlaps(s.source), !overlaps(backup),
              let drive = s.drive, let mount = connectedMount(drive),
              let stored = try? await store.all(),
              !stored.contains(where: { $0.driveVolumeUUID == drive.volumeUUID && Relocation.isValidDestinationPath($0.destinationPath)
                                        && overlaps(Files.destination(mount, $0.destinationPath)) })
        else { return path(dest) }
        do {
            try Files.removeIfPresent(dest, guard: try await recoveryGuard(s))
            return nil
        } catch {
            Self.log.error("Recovery could not remove \(dest.path(percentEncoded: false), privacy: .private): \(String(describing: error), privacy: .private)")
            return path(dest)
        }
    }

    /// The record a relocate that stopped after linking would have saved, with the target read from the destination:
    /// `Headroom/<id>` for a cache target, a single folder name for `projects`.
    private func recoveredRecord(_ s: Interrupted, dest: URL, backup: URL) async -> Relocation? {
        guard let drive = s.drive, let mount = connectedMount(drive),
              let destParts = try? PathGuard.resolve(dest).pathComponents, let mountParts = try? PathGuard.resolve(mount).pathComponents,
              destParts.count > mountParts.count else { return nil }
        let parts = Array(destParts.dropFirst(mountParts.count))
        let relative = parts.joined(separator: "/")
        guard Relocation.isValidDestinationPath(relative) else { return nil }
        let targetId: String
        if parts.count == 1 {
            targetId = "projects"
        } else if parts.count == 2, parts[0].lowercased() == "headroom",
                  let target = RelocationTarget.all.first(where: { $0.id != "projects" && $0.id == parts[1] }) {
            targetId = target.id
        } else {
            return nil
        }
        let size = (try? await sizes.measure(backup))?.allocatedBytes ?? 0
        return Relocation(id: s.entry.relocationId, targetId: targetId, sourcePath: s.source.path(percentEncoded: false),
                          destinationPath: relative, driveVolumeUUID: drive.volumeUUID, driveName: drive.name,
                          state: .awaitingConfirmation, sizeBytes: size, backupPath: backup.path(percentEncoded: false))
    }

    // MARK: Restore entries

    private func recoverRestore(_ s: Interrupted) async throws -> RecoveryOutcome {
        let copy = Files.restoreCopyURL(for: s.source)
        let name = path(s.source)
        let manual = RecoveryOutcome.manualAttention(paths: [name, path(copy), path(s.journaledDest)])
        let cancelled = RecoveryOutcome.restoreRolledBack(source: name, driveName: s.driveName)
        let finished = RecoveryOutcome.restoreFinished(source: name, driveCopy: path(s.dest ?? s.journaledDest))
        // R is what recovery may delete: it must be the entry's createdPath and must not overlap the drive copy.
        let c = Files.comparable(copy), preserved = Files.comparable(Files.plain(URL(filePath: s.entry.preservedPath)))
        guard c == Files.comparable(Files.plain(URL(filePath: s.entry.createdPath))),
              !Files.isInside(c, preserved), !Files.isInside(preserved, c) else { return manual }
        let sourceKind = Files.kind(s.source), copyKind = Files.kind(copy)

        // 1. The link still leads to the drive copy: the swap never happened.
        if sourceKind == .link && s.sourceLinksToDest && s.destPresent {
            do { try Files.removeIfPresent(copy, guard: try await recoveryGuard(s)) } catch { return manual }
            try await journal.clear()
            return cancelled
        }

        // 2. The link is gone or leads nowhere, and the copy exists.
        let unlinked = sourceKind == .missing || s.sourceDangles || (sourceKind == .link && s.sourceLinksToDest && !s.destPresent)
        if unlinked && copyKind == .directory {
            let pathGuard = try await recoveryGuard(s)
            if s.entry.phase == .sourceMoved || s.entry.phase == .linked {
                // The copy was verified before the link was touched: put it in place.
                do {
                    if sourceKind == .link {
                        try pathGuard.check(s.source, for: .remove, within: s.source)
                        try Files.removeLink(s.source)
                    }
                    try pathGuard.check(copy, for: .rename, within: nil)
                    try pathGuard.check(s.source, for: .rename, within: nil)
                    try rename(copy, s.source)
                } catch {
                    if Files.kind(s.source) == .missing, let dest = s.dest { relink(s.source, to: dest, guard: pathGuard) }
                    return manual
                }
                if s.record != nil {
                    try await store.remove(id: s.entry.relocationId)
                    if let drive = s.drive, let mount = connectedMount(drive) { try? await writeMarker(drive: drive, mount: mount) }
                }
                try await journal.clear()
                return finished
            }
            guard let dest = s.dest else {
                return s.drive == nil ? .connectDrive(name: s.driveName, source: name) : manual
            }
            // The copy may be partial, but it may also be the only one left when the drive copy is gone.
            guard s.destPresent else { return manual }
            do {
                if sourceKind == .link {
                    try pathGuard.check(s.source, for: .remove, within: s.source)
                    try Files.removeLink(s.source)
                }
                try pathGuard.check(s.source, for: .link, within: nil)
                try makeLink(s.source, dest)
                try Files.removeIfPresent(copy, guard: pathGuard)
            } catch {
                return manual
            }
            try await journal.clear()
            return cancelled
        }

        // 3. The folder is back and the copy is gone: the restore finished.
        if sourceKind == .directory && copyKind == .missing {
            if s.record != nil {
                try await store.remove(id: s.entry.relocationId)
                if let drive = s.drive, let mount = connectedMount(drive) { try? await writeMarker(drive: drive, mount: mount) }
            }
            try await journal.clear()
            return finished
        }

        // 4. Anything else: delete nothing.
        return manual
    }

    // MARK: Repair entries

    private func recoverRepair(_ s: Interrupted) async throws -> RecoveryOutcome {
        let tombstone = Files.repairTombstoneURL(for: s.source)
        let name = path(s.source)
        let manual = RecoveryOutcome.manualAttention(paths: [name, path(tombstone), path(s.journaledDest)])
        let stopped = RecoveryOutcome.repairRolledBack(source: name)
        let sourceKind = Files.kind(s.source), tombstoneKind = Files.kind(tombstone)
        // A killed merge may have left temporary files in the drive copy; they hold nothing that is not elsewhere.
        await removeMergeTemporaries(s)

        // Nothing was removed. A tombstone next to the folder is not Headroom's to judge: name it.
        if sourceKind == .directory {
            try await journal.clear()
            return tombstoneKind == .missing ? stopped : .manualAttention(paths: [path(tombstone)])
        }
        // Stopped between renaming the folder and linking: put the folder back.
        if sourceKind == .missing && tombstoneKind == .directory {
            let pathGuard = PathGuard(home: paths.home, driveZones: [])
            do {
                try pathGuard.check(tombstone, for: .rename, within: nil)
                try pathGuard.check(s.source, for: .rename, within: nil)
                try rename(tombstone, s.source)
            } catch {
                return manual
            }
            try await journal.clear()
            return stopped
        }
        // Linked: remove the tombstone, but only once everything in it is shown to be in the drive copy.
        if sourceKind == .link && s.sourceLinksToDest {
            guard tombstoneKind != .missing else {
                try await journal.clear()
                return .repairFinished(source: name, leftover: nil)
            }
            guard let dest = s.dest else { return s.drive == nil ? .connectDrive(name: s.driveName, source: name) : manual }
            guard tombstoneKind == .directory, s.destPresent, (try? FolderMerger.verify(tombstone, mergedInto: dest, beforeRemoving: true)) != nil else {
                return manual
            }
            var left: String?
            do { try Files.removeIfPresent(tombstone, guard: try await recoveryGuard(s)) } catch { left = path(tombstone) }
            try await journal.clear()
            return .repairFinished(source: name, leftover: left)
        }
        return manual
    }

    // MARK: Recovery helpers

    /// A guard for home, plus the drive's Headroom folder, its saved relocation destinations and D when it is mounted.
    private func recoveryGuard(_ s: Interrupted) async throws -> PathGuard {
        guard let drive = s.drive else { return PathGuard(home: paths.home, driveZones: []) }
        var zones = DriveZone.zones(drives: [drive], relocations: try await store.all(), projectRoots: [])
        if let dest = s.dest { zones.append(DriveZone(root: dest, kind: .relocationDestination)) }
        return PathGuard(home: paths.home, driveZones: zones)
    }

    private func path(_ url: URL) -> String { Files.plain(url).path(percentEncoded: false) }

    /// Removes the merge's `.<name>.headroom-repair-<UUID>` files and links from the drive copy, through the guard.
    private func removeMergeTemporaries(_ s: Interrupted) async {
        guard let dest = s.dest, s.destPresent, let pathGuard = try? await recoveryGuard(s),
              let items = try? FileManager.default.subpathsOfDirectory(atPath: dest.path(percentEncoded: false)) else { return }
        for relative in items where FolderMerger.isTemporaryName(URL(filePath: relative).lastPathComponent) {
            let url = Files.plain(dest.appending(path: relative, directoryHint: .notDirectory))
            // The merge never creates a temporary folder, so a folder with such a name is not one.
            guard Files.kind(url) != .directory, (try? pathGuard.check(url, for: .remove, within: url)) != nil else { continue }
            try? FileManager.default.removeItem(at: url)
        }
    }
}
