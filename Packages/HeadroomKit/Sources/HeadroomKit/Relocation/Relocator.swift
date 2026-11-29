import Darwin
import Foundation
import os

/// A reason a folder cannot be relocated now, in the order of the spec's precondition list.
public enum RelocationFailure: Error, Equatable {
    case sourceNotRealFolder, protectedSource, destinationExists, backupExists, driveNotSuitable
    case insufficientSpace(needed: Int64, available: Int64), appsRunning([RunningApp]), gradleDaemonsRunning, simulatorsBooted, driveNotConnected
}

public enum RelocationProgress: Sendable, Equatable { case copying, verifying, linking, finished(Relocation) }

/// Why an operation on an existing relocation was refused.
public enum RelocatorError: Error, Equatable {
    case relocationNotFound
    case wrongState(RelocationState)
    /// The source is not the link Headroom left there.
    case sourceNotLink
    /// The internal backup is gone or is not where the record says.
    case backupMissing
    /// The drive copy cannot be reached.
    case destinationMissing
    /// The drive copy is still in use by a relocation.
    case stillRelocated
    /// The drive copy no longer matches the backup, so files were changed through the link. Undo would lose them.
    case driveCopyChanged
    /// Something is already at the `.headroom-deleting` path that Delete backup renames the backup to. It may not be
    /// Headroom's, so it is left alone.
    case tombstoneExists(String)
    case commandFailed(exitCode: Int32, stderr: String)
}

/// How Delete backup ended. With `leftover`, the backup is no longer a backup (the record is active) but some of it
/// could not be deleted and remains at `path`.
public enum DeleteBackupOutcome: Sendable, Equatable { case done, leftover(path: String) }

/// Moves a folder onto a drive behind a link, and back.
///
/// Every copy, rename, link and removal passes a `PathGuard` built for the operation, and acts on the URL it checked.
/// The source is only read until the copy is verified; every failure before then leaves it as it was.
public actor Relocator {
    typealias LinkMaker = @Sendable (_ link: URL, _ target: URL) throws -> Void
    typealias Renamer = @Sendable (_ from: URL, _ to: URL) throws -> Void

    static let createLink: LinkMaker = { try Files.createLink($0, $1) }
    /// Atomic, and never replaces anything at `to`.
    static let renameExclusive: Renamer = { try Files.rename($0, to: $1) }
    private static let log = Logger(subsystem: "io.github.hrvojebencik.headroom", category: "relocation")
    private typealias Emit = @Sendable (RelocationProgress) -> Void

    private let paths: HomePaths
    private let store: RelocationStore
    private let journal: RelocationJournal
    private let copier: any FolderCopying
    private let apps: any RunningAppChecking
    private let runner: any ProcessRunning
    private let space: any VolumeSpaceReading
    private let sizes: SizeCalculator
    private let makeLink: LinkMaker
    private let rename: Renamer

    public init(paths: HomePaths, store: RelocationStore, journal: RelocationJournal, copier: any FolderCopying,
                apps: any RunningAppChecking, runner: any ProcessRunning, space: any VolumeSpaceReading, sizes: SizeCalculator) {
        self.init(paths: paths, store: store, journal: journal, copier: copier, apps: apps, runner: runner, space: space,
                  sizes: sizes, makeLink: Self.createLink, rename: Self.renameExclusive)
    }

    /// Test hook: `makeLink` and `rename` replace link creation and renaming.
    init(paths: HomePaths, store: RelocationStore, journal: RelocationJournal, copier: any FolderCopying,
         apps: any RunningAppChecking, runner: any ProcessRunning, space: any VolumeSpaceReading, sizes: SizeCalculator,
         makeLink: @escaping LinkMaker = Relocator.createLink, rename: @escaping Renamer = Relocator.renameExclusive) {
        self.paths = paths
        self.store = store
        self.journal = journal
        self.copier = copier
        self.apps = apps
        self.runner = runner
        self.space = space
        self.sizes = sizes
        self.makeLink = makeLink
        self.rename = rename
    }

    // MARK: Preconditions

    public func preconditionFailures(target: RelocationTarget, source: URL, drive: Drive) async -> [RelocationFailure] {
        await evaluate(target: target, source: Files.source(source), drive: drive).failures
    }

    private struct Evaluation {
        var failures: [RelocationFailure] = []
        /// Set when the source is a real, relocatable folder.
        var measurement: Result<FolderMeasurement, any Error>?
    }

    private func evaluate(target: RelocationTarget, source: URL, drive: Drive) async -> Evaluation {
        var e = Evaluation()
        let realFolder = Files.kind(source) == .directory
        if !realFolder { e.failures.append(.sourceNotRealFolder) }
        let relocatable = isRelocatableSource(source)
        if !relocatable { e.failures.append(.protectedSource) }

        let mount = connectedMount(drive)
        if let mount {
            let relative = target.destinationRelativePath(source: source)
            // `<drive>/Headroom` holds Headroom's own files, so no folder of that name may be relocated onto it.
            let reserved = relative.precomposedStringWithCanonicalMapping.lowercased() == "headroom"
            if reserved || Files.kind(Files.destination(mount, relative)) != .missing { e.failures.append(.destinationExists) }
        }
        if Files.kind(Files.backupURL(for: source)) != .missing { e.failures.append(.backupExists) }

        if realFolder && relocatable {
            do {
                let measured = try await sizes.measure(source)
                e.measurement = .success(measured)
                if let mount {
                    let needed = measured.allocatedBytes + ByteUnits.spaceMargin
                    let available = space.freeSpace(at: mount)?.bytes ?? 0
                    if available < needed { e.failures.append(.insufficientSpace(needed: needed, available: available)) }
                }
            } catch {
                e.measurement = .failure(error)
            }
        }

        e.failures += await toolsInUse(target)
        if drive.format.rating == .notSuitable { e.failures.append(.driveNotSuitable) }
        if mount == nil { e.failures.append(.driveNotConnected) }
        return e
    }

    /// The target's quit-first apps that are running, its Gradle daemons and its booted simulators, in that order.
    private func toolsInUse(_ target: RelocationTarget) async -> [RelocationFailure] {
        var failures: [RelocationFailure] = []
        let running = apps.running(among: target.quitFirst)
        if !running.isEmpty { failures.append(.appsRunning(running)) }
        if target.extraPrecondition == .gradleDaemonsStopped, await gradleDaemonsRunning() { failures.append(.gradleDaemonsRunning) }
        if target.extraPrecondition == .simulatorsShutDown, await simulatorsBooted() { failures.append(.simulatorsBooted) }
        return failures
    }

    /// A source must sit strictly inside home and must not be home or a protected folder. A guard without drive zones
    /// refuses everything else, so its rename check answers exactly that.
    private func isRelocatableSource(_ source: URL) -> Bool {
        (try? PathGuard(home: paths.home, driveZones: []).check(source, for: .rename, within: nil)) != nil
    }

    /// The drive's mount path when it is mounted, outside home and not an ancestor of home.
    private func connectedMount(_ drive: Drive) -> URL? {
        guard let mount = drive.mountPath.map(Files.plain), Files.kind(mount) == .directory else { return nil }
        let m = Files.comparable(mount), h = Files.comparable(paths.home)
        guard !m.isEmpty, !Files.isInside(m, h), !Files.isInside(h, m) else { return nil }
        return mount
    }

    private func gradleDaemonsRunning() async -> Bool {
        let result = try? await runner.run("/usr/bin/pgrep", ["-f", "GradleDaemon"], timeout: .commandTimeout)
        return result?.exitCode == 0
    }

    /// Fails closed: when simctl cannot run, exits non-zero or prints something unreadable, simulators count as booted.
    private func simulatorsBooted() async -> Bool {
        guard let result = try? await runner.run("/usr/bin/xcrun", ["simctl", "list", "devices", "booted", "-j"], timeout: .commandTimeout),
              result.exitCode == 0 else { return true }
        guard let json = try? JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any],
              let devices = json["devices"] as? [String: Any] else { return true }
        return devices.values.contains { ($0 as? [Any])?.isEmpty == false }
    }

    // MARK: Relocate

    public func relocate(target: RelocationTarget, source: URL, drive: Drive) -> AsyncThrowingStream<RelocationProgress, Error> {
        stream { emit in try await self.performRelocate(target: target, source: Files.source(source), drive: drive, emit: emit) }
    }

    private func performRelocate(target: RelocationTarget, source: URL, drive: Drive, emit: Emit) async throws -> Relocation {
        let evaluation = await evaluate(target: target, source: source, drive: drive)
        if let failure = evaluation.failures.first { throw failure }
        guard let measured = try evaluation.measurement?.get() else { throw RelocationFailure.sourceNotRealFolder }
        guard let mount = connectedMount(drive) else { throw RelocationFailure.driveNotConnected }

        let relative = target.destinationRelativePath(source: source)
        let dest = Files.destination(mount, relative)
        let backup = Files.backupURL(for: source)
        let record = Relocation(targetId: target.id, sourcePath: source.path(percentEncoded: false), destinationPath: relative,
                                driveVolumeUUID: drive.volumeUUID, driveName: drive.name, state: .awaitingConfirmation,
                                sizeBytes: measured.allocatedBytes, backupPath: backup.path(percentEncoded: false), createdAt: Date())
        let pathGuard = try await makeGuard(drive: drive, adding: record)
        if relative.hasPrefix("Headroom/") { try Files.createHeadroomFolder(in: mount) }

        // Throws while another operation awaits recovery; nothing has been touched yet. Each phase is written before
        // the step it names (write-ahead).
        try await journal.begin(JournalEntry(
            operation: .relocate, relocationId: record.id, phase: .copying, source: source.path(percentEncoded: false),
            destination: dest.path(percentEncoded: false), driveVolumeUUID: drive.volumeUUID, backup: backup.path(percentEncoded: false),
            createdPath: dest.path(percentEncoded: false), preservedPath: source.path(percentEncoded: false)))

        // Until the rename the source is only read: any failure or cancellation discards the copy.
        do {
            emit(.copying)
            try pathGuard.check(source, for: .copy, within: nil)
            try pathGuard.check(dest, for: .copy, within: nil)
            try await copier.copy(from: source, to: dest)
            try Task.checkCancellation()
            emit(.verifying)
            try await FolderVerifier.verify(source: source, copy: dest)
            try await journal.advance(to: .verified)
            try Task.checkCancellation()
            emit(.linking)
            try pathGuard.check(source, for: .rename, within: nil)
            try pathGuard.check(backup, for: .rename, within: nil)
            try await journal.advance(to: .sourceMoved)
            try rename(source, backup)
        } catch {
            await discard(dest, guard: pathGuard)
            throw error
        }

        // The source is now the backup. From here the steps are short and are not cancelled.
        var saved = false
        do {
            try await journal.advance(to: .linked)
            try pathGuard.check(source, for: .link, within: nil)
            try makeLink(source, dest)
            try await store.upsert(record)
            saved = true
            try await writeMarker(drive: drive, mount: mount)
        } catch {
            await rollBack(source: source, backup: backup, dest: dest, savedID: saved ? record.id : nil,
                           drive: drive, mount: mount, guard: pathGuard)
            throw error
        }
        try await journal.clear()
        return record
    }

    /// Puts the original folder back after the source was renamed, then discards the copy. If the folder cannot be put
    /// back, the link to the verified drive copy is recreated so the files stay reachable, and the journal entry stays
    /// so recovery finds the backup.
    private func rollBack(source: URL, backup: URL, dest: URL, savedID: UUID?, drive: Drive, mount: URL,
                          guard pathGuard: PathGuard) async {
        do {
            if Files.kind(source) == .link {
                try pathGuard.check(source, for: .remove, within: source)
                try Files.removeLink(source)
            }
            try pathGuard.check(backup, for: .rename, within: nil)
            try pathGuard.check(source, for: .rename, within: nil)
            try rename(backup, source)
        } catch {
            Self.log.error("Relocation rollback could not rename the backup back: \(String(describing: error), privacy: .private)")
            relink(source, to: dest, guard: pathGuard)
            return
        }
        if let savedID {
            try? await store.remove(id: savedID)
            try? await writeMarker(drive: drive, mount: mount)
        }
        await discard(dest, guard: pathGuard)
    }

    /// Removes a copy this operation created and clears the journal. A missing drive or copy is not an error. When the
    /// copy cannot be removed, the journal entry stays so recovery can finish the job.
    private func discard(_ created: URL, guard pathGuard: PathGuard) async {
        do {
            try Files.removeIfPresent(created, guard: pathGuard)
        } catch {
            Self.log.error("Could not remove \(created.path(percentEncoded: false), privacy: .private): \(String(describing: error), privacy: .private)")
            return
        }
        try? await journal.clear()
    }

    /// Creates the link at `source` when nothing is there. Best effort, used only while putting things back.
    @discardableResult
    private func relink(_ source: URL, to dest: URL, guard pathGuard: PathGuard) -> Bool {
        guard Files.kind(source) == .missing, (try? pathGuard.check(source, for: .link, within: nil)) != nil else { return false }
        return (try? makeLink(source, dest)) != nil
    }

    // MARK: Confirm and undo

    /// Deletes the internal backup permanently and makes the relocation active.
    ///
    /// The backup is first renamed to `<parent>/.<name>.headroom-deleting` and the record made active, and only then is
    /// that folder removed. A deletion that stops part-way therefore never leaves a partial "backup" that the record
    /// points to and that Undo would bring back; what remains is reported as `leftover`.
    ///
    /// Retrying is safe. With the backup gone and the tombstone present (stopped before or after the record was made
    /// active) the tombstone is Headroom's and is removed. While the backup still exists, an existing tombstone may not
    /// be Headroom's and is refused with `tombstoneExists`.
    @discardableResult
    public func deleteBackup(_ id: UUID) async throws -> DeleteBackupOutcome {
        var record = try await find(id)
        let source = Files.plain(URL(filePath: record.sourcePath))
        let tombstone = Files.tombstoneURL(for: source)
        let pathGuard = PathGuard(home: paths.home, driveZones: [])

        // An earlier Delete backup made the record active but could not remove everything: finish removing it.
        if record.state == .active && record.backupPath == nil && Files.kind(tombstone) != .missing {
            return removeTombstone(tombstone, guard: pathGuard)
        }
        guard record.state == .awaitingConfirmation else { throw RelocatorError.wrongState(record.state) }
        let backup = try backupOf(record, source: source)
        // The backup is the last internal copy: delete it only while the link leads to the drive copy.
        guard Files.kind(source) == .link else { throw RelocatorError.sourceNotLink }
        guard Files.kind(source, followingLinks: true) == .directory else { throw RelocatorError.destinationMissing }

        let moved = Files.kind(backup) != .missing
        if moved {
            guard Files.kind(tombstone) == .missing else { throw RelocatorError.tombstoneExists(tombstone.path(percentEncoded: false)) }
            try pathGuard.check(backup, for: .rename, within: nil)
            try pathGuard.check(tombstone, for: .rename, within: nil)
            try rename(backup, tombstone)
        }
        record.backupPath = nil
        record.state = .active
        do {
            try await store.upsert(record)
        } catch {
            // The record still points at the backup: put it back.
            if moved, (try? pathGuard.check(tombstone, for: .rename, within: nil)) != nil,
               (try? pathGuard.check(backup, for: .rename, within: nil)) != nil {
                try? rename(tombstone, backup)
            }
            throw error
        }
        // Without a move here, a tombstone present now was left by an earlier attempt at this deletion.
        return Files.kind(tombstone) == .missing ? .done : removeTombstone(tombstone, guard: pathGuard)
    }

    private func removeTombstone(_ tombstone: URL, guard pathGuard: PathGuard) -> DeleteBackupOutcome {
        do {
            try Files.removeIfPresent(tombstone, guard: pathGuard)
            return .done
        } catch {
            let path = tombstone.path(percentEncoded: false)
            Self.log.error("Delete backup left \(path, privacy: .private): \(String(describing: error), privacy: .private)")
            return .leftover(path: path)
        }
    }

    /// Removes the link, renames the backup back, deletes the drive copy and forgets the relocation.
    ///
    /// Before touching anything it verifies the backup against the drive copy: files written through the link exist
    /// only on the drive, so a difference refuses with `driveCopyChanged`. Undo can be retried after an interruption:
    /// a missing source (stopped after removing the link) is accepted, and a real source folder with no backup
    /// (stopped after renaming the backup back) is finished by `finishUndo`.
    public func undo(_ id: UUID, drive: Drive) async throws {
        let record = try await find(id)
        guard record.state == .awaitingConfirmation else { throw RelocatorError.wrongState(record.state) }
        guard record.driveVolumeUUID == drive.volumeUUID, let mount = connectedMount(drive) else {
            throw RelocationFailure.driveNotConnected
        }
        // A tool writing through the link while Undo runs would lose those writes, so the same tools must be stopped.
        if let target = RelocationTarget.all.first(where: { $0.id == record.targetId }),
           let busy = await toolsInUse(target).first {
            throw busy
        }
        let source = Files.plain(URL(filePath: record.sourcePath))
        let backup = try backupOf(record, source: source)
        let dest = Files.destination(mount, record.destinationPath)
        let sourceKind = Files.kind(source)
        if sourceKind == .directory && Files.kind(backup) == .missing {
            try await finishUndo(record, source: source, dest: dest, drive: drive, mount: mount)
            return
        }
        guard Files.kind(backup) == .directory else { throw RelocatorError.backupMissing }
        guard sourceKind == .link || sourceKind == .missing else { throw RelocatorError.sourceNotLink }
        // With the drive copy gone there is nothing to lose: the backup is all there is.
        if Files.kind(dest) != .missing {
            do {
                try await FolderVerifier.verify(source: backup, copy: dest)
            } catch is VerificationMismatch {
                throw RelocatorError.driveCopyChanged
            }
        }
        let pathGuard = try await makeGuard(drive: drive, adding: nil)

        if sourceKind == .link {
            try pathGuard.check(source, for: .remove, within: source)
            try Files.removeLink(source)
        }
        do {
            try pathGuard.check(backup, for: .rename, within: nil)
            try pathGuard.check(source, for: .rename, within: nil)
            try rename(backup, source)
        } catch {
            relink(source, to: dest, guard: pathGuard)
            throw error
        }

        // The original folder is back; the record goes even when the drive copy cannot be deleted.
        var copyError: (any Error)?
        do { try Files.removeIfPresent(dest, guard: pathGuard) } catch { copyError = error }
        try await store.remove(id: id)
        try await writeMarker(drive: drive, mount: mount)
        if let copyError { throw copyError }
    }

    /// Finishes an Undo that stopped after renaming the backup back: the source is a real folder again and the backup
    /// is gone. The drive copy is deleted only when it matches the source; otherwise nothing is touched.
    private func finishUndo(_ record: Relocation, source: URL, dest: URL, drive: Drive, mount: URL) async throws {
        if Files.kind(dest) != .missing {
            do {
                try await FolderVerifier.verify(source: source, copy: dest)
            } catch is VerificationMismatch {
                throw RelocatorError.driveCopyChanged
            }
        }
        try Files.removeIfPresent(dest, guard: try await makeGuard(drive: drive, adding: nil))
        try await store.remove(id: record.id)
        try await writeMarker(drive: drive, mount: mount)
    }

    /// The backup path the record holds, which must be the backup name next to the source.
    private func backupOf(_ record: Relocation, source: URL) throws -> URL {
        guard let path = record.backupPath else { throw RelocatorError.backupMissing }
        let backup = Files.plain(URL(filePath: path))
        guard Files.comparable(backup) == Files.comparable(Files.backupURL(for: source)) else { throw RelocatorError.backupMissing }
        return backup
    }

    // MARK: Restore

    /// Copies the drive folder back to the source. The drive copy stays until `deleteDriveCopy`.
    public func restore(_ id: UUID, drive: Drive) -> AsyncThrowingStream<RelocationProgress, Error> {
        stream { emit in try await self.performRestore(id: id, drive: drive, emit: emit) }
    }

    private func performRestore(id: UUID, drive: Drive, emit: Emit) async throws -> Relocation {
        let record = try await find(id)
        guard record.state == .active else { throw RelocatorError.wrongState(record.state) }
        guard record.driveVolumeUUID == drive.volumeUUID, let mount = connectedMount(drive) else {
            throw RelocationFailure.driveNotConnected
        }
        let source = Files.plain(URL(filePath: record.sourcePath))
        let dest = Files.destination(mount, record.destinationPath)
        let copy = Files.plain(URL(filePath: source.path(percentEncoded: false) + ".headroom-restore"))
        guard Files.kind(source) == .link else { throw RelocatorError.sourceNotLink }
        guard Files.kind(dest) == .directory else { throw RelocatorError.destinationMissing }
        guard Files.kind(copy) == .missing else { throw RelocationFailure.destinationExists }

        let measured = try await sizes.measure(dest)
        let needed = measured.allocatedBytes + ByteUnits.spaceMargin
        let available = space.freeSpace(at: paths.home)?.bytes ?? 0
        guard available >= needed else { throw RelocationFailure.insufficientSpace(needed: needed, available: available) }
        let running = apps.running(among: RelocationTarget.all.first { $0.id == record.targetId }?.quitFirst ?? [])
        guard running.isEmpty else { throw RelocationFailure.appsRunning(running) }
        let pathGuard = try await makeGuard(drive: drive, adding: nil)

        try await journal.begin(JournalEntry(
            operation: .restore, relocationId: id, phase: .copying, source: source.path(percentEncoded: false),
            destination: dest.path(percentEncoded: false), driveVolumeUUID: drive.volumeUUID, backup: copy.path(percentEncoded: false),
            createdPath: copy.path(percentEncoded: false), preservedPath: dest.path(percentEncoded: false)))

        // Until the link is removed, any failure or cancellation discards the restore copy; the link and drive stay.
        do {
            emit(.copying)
            try pathGuard.check(dest, for: .copy, within: nil)
            try pathGuard.check(copy, for: .copy, within: nil)
            try await copier.copy(from: dest, to: copy)
            try Task.checkCancellation()
            emit(.verifying)
            try await FolderVerifier.verify(source: dest, copy: copy)
            try await journal.advance(to: .verified)
            try Task.checkCancellation()
            emit(.linking)
            try pathGuard.check(source, for: .remove, within: source)
            try await journal.advance(to: .sourceMoved)
            try Files.removeLink(source)
        } catch {
            await discard(copy, guard: pathGuard)
            throw error
        }

        do {
            try pathGuard.check(copy, for: .rename, within: nil)
            try pathGuard.check(source, for: .rename, within: nil)
            try await journal.advance(to: .linked)
            try rename(copy, source)
        } catch {
            // The folder is not in place: put the link back. If that fails, the journal stays for recovery.
            if relink(source, to: dest, guard: pathGuard) { await discard(copy, guard: pathGuard) }
            throw error
        }

        // The folder is back. A failure from here leaves the journal at its phase, for recovery to finish.
        try await store.remove(id: id)
        try await writeMarker(drive: drive, mount: mount)
        try await journal.clear()
        return record
    }

    /// Deletes a drive copy nothing uses any more: its relocation is gone and the source holds a real folder again.
    public func deleteDriveCopy(of relocation: Relocation, drive: Drive) async throws {
        guard relocation.driveVolumeUUID == drive.volumeUUID, let mount = connectedMount(drive) else {
            throw RelocationFailure.driveNotConnected
        }
        let stored = try await store.all()
        let dest = Files.destination(mount, relocation.destinationPath)
        let inUse = stored.contains { other in
            guard other.id != relocation.id else { return true }
            guard other.driveVolumeUUID == drive.volumeUUID else { return false }
            let a = Files.comparable(Files.destination(mount, other.destinationPath)), b = Files.comparable(dest)
            return Files.isInside(a, b) || Files.isInside(b, a)
        }
        guard !inUse, Files.kind(Files.plain(URL(filePath: relocation.sourcePath))) == .directory else {
            throw RelocatorError.stillRelocated
        }
        try Files.removeIfPresent(dest, guard: try await makeGuard(drive: drive, adding: relocation))
    }

    // MARK: Commands

    public func stopGradleDaemons() async throws {
        let result = try await runner.run("/usr/bin/pkill", ["-f", "GradleDaemon"], timeout: .commandTimeout)
        // pkill exits 1 when nothing matched.
        guard result.exitCode == 0 || result.exitCode == 1 else {
            throw RelocatorError.commandFailed(exitCode: result.exitCode, stderr: result.stderr)
        }
    }

    public func shutDownSimulators() async throws {
        let result = try await runner.run("/usr/bin/xcrun", ["simctl", "shutdown", "all"], timeout: .commandTimeout)
        guard result.exitCode == 0 else { throw RelocatorError.commandFailed(exitCode: result.exitCode, stderr: result.stderr) }
    }

    // MARK: Helpers

    private func find(_ id: UUID) async throws -> Relocation {
        guard let r = try await store.all().first(where: { $0.id == id }) else { throw RelocatorError.relocationNotFound }
        return r
    }

    /// A guard whose zones are the drive's Headroom folder and every relocation destination on it, plus `extra`.
    private func makeGuard(drive: Drive, adding extra: Relocation?) async throws -> PathGuard {
        let relocations = try await store.all() + (extra.map { [$0] } ?? [])
        return PathGuard(home: paths.home, driveZones: DriveZone.zones(drives: [drive], relocations: relocations, projectRoots: []))
    }

    private func writeMarker(drive: Drive, mount: URL) async throws {
        try RelocationStore.writeMarker(try await store.all(), driveVolumeUUID: drive.volumeUUID, driveMount: mount)
    }

    /// Runs `body` in a task that the stream's consumer cancels by ending the iteration.
    private func stream(_ body: @escaping @Sendable (_ emit: @escaping Emit) async throws -> Relocation)
        -> AsyncThrowingStream<RelocationProgress, Error> {
        let (stream, continuation) = AsyncThrowingStream<RelocationProgress, Error>.makeStream()
        let task = Task {
            do {
                let record = try await body { continuation.yield($0) }
                continuation.yield(.finished(record))
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }
}

/// File-system steps of a relocation. Paths are slash-free so the guard treats a final link as the link itself.
private enum Files {
    enum Kind { case missing, directory, link, other }

    /// What is at `url`; with `followingLinks`, what a link leads to. An error other than "not there" counts as present.
    static func kind(_ url: URL, followingLinks: Bool = false) -> Kind {
        var info = stat()
        let path = url.path(percentEncoded: false)
        guard (followingLinks ? stat(path, &info) : lstat(path, &info)) == 0 else {
            return errno == ENOENT || errno == ENOTDIR ? .missing : .other
        }
        switch info.st_mode & S_IFMT {
        case S_IFDIR: return .directory
        case S_IFLNK: return .link
        default: return .other
        }
    }

    /// The path as given, without empty or "." components and without a trailing "/". Never `standardizedFileURL`,
    /// which rewrites `/private/var` to `/var` and so would act on a different spelling than the one checked.
    static func plain(_ url: URL) -> URL {
        let parts = url.path(percentEncoded: false).split(separator: "/", omittingEmptySubsequences: true).filter { $0 != "." }
        return URL(filePath: "/" + parts.joined(separator: "/"), directoryHint: .notDirectory)
    }

    /// A source as `plain`, with its last component spelled as on disk, so `~/projects` names the backup, the
    /// destination and the link `Projects` as Finder shows it.
    static func source(_ url: URL) -> URL {
        let given = plain(url)
        guard kind(given) != .missing, let name = try? given.resourceValues(forKeys: [.nameKey]).name,
              name.precomposedStringWithCanonicalMapping.lowercased()
                == given.lastPathComponent.precomposedStringWithCanonicalMapping.lowercased()
        else { return given }
        return plain(given.deletingLastPathComponent().appending(path: name, directoryHint: .notDirectory))
    }

    static func destination(_ mount: URL, _ relative: String) -> URL {
        plain(mount.appending(path: relative, directoryHint: .notDirectory))
    }

    /// `<parent>/.<name>.headroom-deleting`: a backup being deleted, which no record points to.
    static func tombstoneURL(for source: URL) -> URL {
        plain(source.deletingLastPathComponent().appending(path: "." + source.lastPathComponent + ".headroom-deleting",
                                                           directoryHint: .notDirectory))
    }

    /// `<parent>/.<name>.headroom-backup`.
    static func backupURL(for source: URL) -> URL {
        plain(source.deletingLastPathComponent().appending(path: "." + source.lastPathComponent + ".headroom-backup",
                                                           directoryHint: .notDirectory))
    }

    static func createHeadroomFolder(in mount: URL) throws {
        let folder = mount.appending(path: "Headroom", directoryHint: .notDirectory)
        if kind(folder) == .missing { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false) }
    }

    /// Renames atomically, refusing to replace anything at `to`.
    static func rename(_ from: URL, to: URL) throws {
        guard renamex_np(from.path(percentEncoded: false), to.path(percentEncoded: false), UInt32(RENAME_EXCL)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    static func createLink(_ link: URL, _ target: URL) throws {
        try FileManager.default.createSymbolicLink(atPath: link.path(percentEncoded: false),
                                                   withDestinationPath: target.path(percentEncoded: false))
    }

    /// Removes the link itself, never what it leads to.
    static func removeLink(_ url: URL) throws {
        guard kind(url) == .link else { throw RelocatorError.sourceNotLink }
        guard unlink(url.path(percentEncoded: false)) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    /// Removes `url` through the guard, with the location set to `url` itself. Nothing there is not an error.
    static func removeIfPresent(_ url: URL, guard pathGuard: PathGuard) throws {
        guard kind(url) != .missing else { return }
        try pathGuard.check(url, for: .remove, within: url)
        try FileManager.default.removeItem(at: url)
    }

    /// Resolved path components, canonically composed and lowercased, as the guard compares them.
    static func comparable(_ url: URL) -> [String] {
        ((try? PathGuard.resolve(url)) ?? url.standardizedFileURL).path(percentEncoded: false)
            .split(separator: "/", omittingEmptySubsequences: true)
            .map { $0.precomposedStringWithCanonicalMapping.lowercased() }
    }

    /// `path` equals `root` or sits inside it.
    static func isInside(_ path: [String], _ root: [String]) -> Bool {
        path.count >= root.count && zip(path, root).allSatisfy(==)
    }
}
