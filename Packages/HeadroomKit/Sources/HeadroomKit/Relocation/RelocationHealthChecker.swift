import Foundation
import os

public struct HealthReport: Sendable, Equatable {
    public let relocationId: UUID
    public let state: RelocationState
    public let linkRewritten: Bool

    public init(relocationId: UUID, state: RelocationState, linkRewritten: Bool) {
        self.relocationId = relocationId
        self.state = state
        self.linkRewritten = linkRewritten
    }
}

/// What `check` found: a report per relocation, in input order.
public struct HealthCheckResult: Sendable, Equatable {
    public let reports: [HealthReport]
    /// The journal could not be read, so an operation may be in flight: no link was rewritten, states were still saved.
    public let journalUnreadable: Bool
    /// Relocations whose link needed rewriting but could not be rewritten; their old link was put back.
    public let rewriteFailures: [UUID]

    public init(reports: [HealthReport], journalUnreadable: Bool = false, rewriteFailures: [UUID] = []) {
        self.reports = reports
        self.journalUnreadable = journalUnreadable
        self.rewriteFailures = rewriteFailures
    }
}

/// How Repair ended. With `leftover`, the relocation is linked again but the folder Repair merged remains at `path`:
/// it could not be removed completely, or something was written into it after the merge was verified and it no longer
/// matches the drive copy. It is never removed in that case.
public enum RepairOutcome: Sendable, Equatable { case done, leftover(path: String) }

/// Why Repair refused to finish. The source folder is untouched in both cases.
public enum RepairError: Error, Equatable {
    /// The source and the drive copy hold different kinds of item (a file and a folder) at this path.
    case conflict(String)
    /// After merging, this source item is missing in the drive copy or is newer there.
    case incomplete(String)
}

/// Decides each relocation's state, rewrites links after a drive's mount path changed, and repairs a relocation whose
/// link was replaced by a real folder.
///
/// Every removal, copy, rename and link creation passes a `PathGuard` built for the call and acts on the URL it checked.
public struct RelocationHealthChecker: Sendable {
    private static let log = Logger(subsystem: "io.github.hrvojebencik.headroom", category: "relocation")

    typealias Hook = @Sendable (_ tombstone: URL) throws -> Void

    private let home: URL
    private let store: RelocationStore
    private let journal: RelocationJournal
    private let tools: ToolsInUse
    private let afterLink: Hook

    /// `apps` and `runner` check that the target's tools are stopped before Repair, as for Undo.
    public init(home: URL, store: RelocationStore, journal: RelocationJournal, apps: any RunningAppChecking,
                runner: any ProcessRunning) {
        self.init(home: home, store: store, journal: journal, apps: apps, runner: runner, afterLink: { _ in })
    }

    /// Test hook: `afterLink` runs in Repair right after the link is created, before the tombstone is removed.
    init(home: URL, store: RelocationStore, journal: RelocationJournal, apps: any RunningAppChecking,
         runner: any ProcessRunning, afterLink: @escaping Hook) {
        self.home = home
        self.store = store
        self.journal = journal
        self.tools = ToolsInUse(apps: apps, runner: runner)
        self.afterLink = afterLink
    }

    // MARK: Evaluate

    /// A link that must be pointed at `dest` before the relocation is in the state evaluated.
    private struct Rewrite {
        let source: URL
        let dest: URL
        let pathGuard: PathGuard
    }

    private struct Assessment {
        let state: RelocationState
        var rewrite: Rewrite?
    }

    /// The relocation's state, as it will be once `check` has rewritten a link that only needs its mount path updated.
    /// A link is rewritable when it dangles or its target ends in `/<destinationPath>` (the same folder under an older
    /// mount path), and the guard allows removing and recreating the link itself. Only reads the disk.
    public func evaluate(_ r: Relocation, drives: [Drive]) -> RelocationState { assess(r, drives: drives).state }

    private func assess(_ r: Relocation, drives: [Drive]) -> Assessment {
        guard let drive = drives.first(where: { $0.volumeUUID == r.driveVolumeUUID && Files.connectedMount($0, home: home) != nil }),
              let mount = Files.connectedMount(drive, home: home) else { return Assessment(state: .driveMissing) }
        let source = Files.plain(URL(filePath: r.sourcePath))
        guard Files.kind(source) == .link, Relocation.isValidDestinationPath(r.destinationPath) else { return Assessment(state: .broken) }
        let dest = Files.destination(mount, r.destinationPath)
        guard Files.kind(dest, followingLinks: true) == .directory else { return Assessment(state: .destinationMissing) }
        let settled: RelocationState = r.backupPath != nil ? .awaitingConfirmation : .active
        if Files.linksTo(source, dest) { return Assessment(state: settled) }

        // The link points elsewhere: rewritten only when it is the same folder under another mount path, or leads nowhere.
        guard Files.kind(source, followingLinks: true) == .missing || Self.endsWith(Files.linkTarget(source), r.destinationPath)
        else { return Assessment(state: .broken) }
        let pathGuard = PathGuard(home: home, driveZones: DriveZone.zones(drives: [drive], relocations: [r], projectRoots: []))
        guard (try? pathGuard.check(source, for: .remove, within: source)) != nil,
              (try? pathGuard.check(source, for: .link, within: source)) != nil else { return Assessment(state: .broken) }
        return Assessment(state: settled, rewrite: Rewrite(source: source, dest: dest, pathGuard: pathGuard))
    }

    /// `target`'s last components equal `relative`'s, compared as the guard compares names.
    private static func endsWith(_ target: URL?, _ relative: String) -> Bool {
        guard let target else { return false }
        let name = { (s: Substring) in s.precomposedStringWithCanonicalMapping.lowercased() }
        let t = target.path(percentEncoded: false).split(separator: "/").map(name)
        let r = relative.split(separator: "/").map(name)
        return t.count > r.count && Array(t.suffix(r.count)) == r
    }

    // MARK: Check

    /// Evaluates every relocation, points links at the drive's current mount path where needed, and saves each state
    /// that changed. A relocation with an operation in the journal keeps its stored state until recovery has run. When
    /// the journal cannot be read, no link is rewritten. A link that needs rewriting but is not rewritten is `.broken`.
    public func check(_ relocations: [Relocation], drives: [Drive]) async throws -> HealthCheckResult {
        var inFlight: UUID?
        var journalUnreadable = false
        do {
            inFlight = try await journal.current()?.relocationId
        } catch {
            journalUnreadable = true
            Self.log.error("Health check could not read the journal: \(String(describing: error), privacy: .private)")
        }
        var reports: [HealthReport] = []
        var failures: [UUID] = []
        for r in relocations {
            guard r.id != inFlight else {
                reports.append(HealthReport(relocationId: r.id, state: r.state, linkRewritten: false))
                continue
            }
            let assessment = assess(r, drives: drives)
            guard let rewrite = assessment.rewrite else {
                reports.append(HealthReport(relocationId: r.id, state: assessment.state, linkRewritten: false))
                continue
            }
            var rewritten = false
            if !journalUnreadable {
                do {
                    try rewriteLink(rewrite)
                    rewritten = true
                } catch {
                    failures.append(r.id)
                    Self.log.error("Could not rewrite the link at \(rewrite.source.path(percentEncoded: false), privacy: .private): \(String(describing: error), privacy: .private)")
                }
            }
            reports.append(HealthReport(relocationId: r.id, state: rewritten ? assessment.state : .broken, linkRewritten: rewritten))
        }
        let stored = try await store.all()
        for report in reports where report.relocationId != inFlight {
            guard var r = stored.first(where: { $0.id == report.relocationId }), r.state != report.state else { continue }
            r.state = report.state
            try await store.upsert(r)
        }
        return HealthCheckResult(reports: reports, journalUnreadable: journalUnreadable, rewriteFailures: failures)
    }

    /// Removes the link and recreates it pointing at the drive copy. If the new link cannot be made, the old one is put
    /// back, through the guard.
    private func rewriteLink(_ rewrite: Rewrite) throws {
        let source = rewrite.source
        let old = try FileManager.default.destinationOfSymbolicLink(atPath: source.path(percentEncoded: false))
        try rewrite.pathGuard.check(source, for: .remove, within: source)
        try Files.removeLink(source)
        do {
            try rewrite.pathGuard.check(source, for: .link, within: source)
            try Files.createLink(source, rewrite.dest)
        } catch {
            if (try? rewrite.pathGuard.check(source, for: .link, within: source)) != nil {
                try? FileManager.default.createSymbolicLink(atPath: source.path(percentEncoded: false), withDestinationPath: old)
            }
            throw error
        }
    }

    // MARK: Repair

    /// Merges the real folder that replaced the link into the drive copy, then links the source to the drive copy again.
    ///
    /// Files missing in the drive copy, or older there, are copied under a temporary name and renamed into place, so an
    /// interrupted merge never leaves a truncated file under a real name; a newer drive file is never replaced. Once every
    /// source file is in the drive copy with a modification date no older, the source is renamed to
    /// `<parent>/.<name>.headroom-repair-tombstone`, the link is created, and the tombstone is verified against the drive
    /// copy again; only when that passes is it removed. The target's tools must be stopped first, as for Undo.
    @discardableResult
    public func repair(_ r: Relocation, drive: Drive) async throws -> RepairOutcome {
        guard r.driveVolumeUUID == drive.volumeUUID, let mount = Files.connectedMount(drive, home: home) else {
            throw RelocationFailure.driveNotConnected
        }
        guard Relocation.isValidDestinationPath(r.destinationPath) else { throw RelocatorError.destinationMissing }
        let source = Files.plain(URL(filePath: r.sourcePath))
        let dest = Files.destination(mount, r.destinationPath)
        let tombstone = Files.repairTombstoneURL(for: source)
        guard Files.kind(source) == .directory else { throw RelocationFailure.sourceNotRealFolder }
        guard Files.kind(dest) == .directory else { throw RelocatorError.destinationMissing }
        guard Files.kind(tombstone) == .missing else { throw RelocatorError.tombstoneExists(tombstone.path(percentEncoded: false)) }
        // A tool writing into the folder during the merge would lose those writes.
        if let busy = await tools.firstFailure(targetId: r.targetId) { throw busy }

        let stored = try await store.all()
        let pathGuard = PathGuard(home: home, driveZones: DriveZone.zones(drives: [drive], relocations: stored + [r], projectRoots: []))
        // The merge is one copy from the source into the drive copy, checked like Relocate's copy.
        try pathGuard.check(source, for: .copy, within: nil)
        try pathGuard.check(dest, for: .copy, within: nil)

        try await journal.begin(JournalEntry(
            operation: .repair, relocationId: r.id, phase: .copying, source: source.path(percentEncoded: false),
            destination: dest.path(percentEncoded: false), driveVolumeUUID: drive.volumeUUID,
            backup: tombstone.path(percentEncoded: false), createdPath: "", preservedPath: source.path(percentEncoded: false)))

        // Until the rename the source is only read; on failure the journal goes and the source stays.
        do {
            try FolderMerger.merge(source, into: dest, guard: pathGuard)
            try FolderMerger.verify(source, mergedInto: dest)
            try await journal.advance(to: .verified)
            try pathGuard.check(source, for: .rename, within: nil)
            try pathGuard.check(tombstone, for: .rename, within: nil)
            try await journal.advance(to: .sourceMoved)
            try Files.rename(source, to: tombstone)
        } catch {
            try? await journal.clear()
            throw error
        }

        do {
            try await journal.advance(to: .linked)
            try pathGuard.check(source, for: .link, within: nil)
            try Files.createLink(source, dest)
        } catch {
            // Put the folder back; if that fails too, the journal stays for recovery.
            if Files.kind(source) == .missing, (try? pathGuard.check(tombstone, for: .rename, within: nil)) != nil,
               (try? pathGuard.check(source, for: .rename, within: nil)) != nil, (try? Files.rename(tombstone, to: source)) != nil {
                try? await journal.clear()
            }
            throw error
        }

        // Something may have written into the folder between the verification and the rename: remove the tombstone
        // only while it still matches the drive copy.
        try? afterLink(tombstone)
        var outcome = RepairOutcome.done
        let path = tombstone.path(percentEncoded: false)
        do {
            try FolderMerger.verify(tombstone, mergedInto: dest, beforeRemoving: true)
            try Files.removeIfPresent(tombstone, guard: pathGuard)
        } catch {
            Self.log.error("Repair left \(path, privacy: .private): \(String(describing: error), privacy: .private)")
            outcome = .leftover(path: path)
        }
        try await journal.clear()
        if var updated = try await store.all().first(where: { $0.id == r.id }) {
            updated.state = evaluate(updated, drives: [drive])
            try await store.upsert(updated)
        }
        return outcome
    }
}

/// Repair's merge of a folder into a drive copy. The caller checks the guard once for the whole merge (Ruling 21).
enum FolderMerger {
    private static let log = Logger(subsystem: "io.github.hrvojebencik.headroom", category: "relocation")

    /// The temporary names `copyIntoPlace` uses: `.<name>.headroom-repair-<UUID>`.
    static func isTemporaryName(_ name: String) -> Bool {
        name.wholeMatch(of: /\..+\.headroom-repair-[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}/) != nil
    }

    /// Copies every item of `source` that is missing in `dest`, and every file that is older in `dest` (to the whole
    /// second, which every drive format keeps). Folders are created; links and files go through a temporary name.
    static func merge(_ source: URL, into dest: URL, guard pathGuard: PathGuard) throws {
        for relative in try items(of: source) {
            try Task.checkCancellation()
            let from = Files.plain(source.appending(path: relative, directoryHint: .notDirectory))
            let to = Files.plain(dest.appending(path: relative, directoryHint: .notDirectory))
            let fromKind = Files.kind(from), toKind = Files.kind(to)
            switch (fromKind, toKind) {
            case (.directory, .missing):
                try FileManager.default.createDirectory(at: to, withIntermediateDirectories: false)
            case (.directory, .directory):
                continue
            case (.link, .link):
                if Files.linkTarget(from) != Files.linkTarget(to) {
                    log.info("Repair kept the drive copy's link at \(to.path(percentEncoded: false), privacy: .private); the folder's link differs")
                }
            case (.link, .missing), (.other, .missing):
                try copyIntoPlace(from, to, replacing: false, guard: pathGuard)
            case (.other, .other):
                let fromSeconds = Files.modifiedSeconds(from) ?? 0, toSeconds = Files.modifiedSeconds(to) ?? 0
                if toSeconds < fromSeconds {
                    try copyIntoPlace(from, to, replacing: true, guard: pathGuard)
                } else if toSeconds == fromSeconds && Files.size(from) != Files.size(to) {
                    log.info("Repair kept the drive copy's \(to.path(percentEncoded: false), privacy: .private); same modification time, different size")
                }
            default:
                throw RepairError.conflict(relative)
            }
        }
    }

    /// Throws unless every item of `source` is in `dest` with the same kind, and every file there is no older.
    /// With `beforeRemoving` (the check before a tombstone is removed), a file with the same modification second but a
    /// different size also counts as not merged: the merge kept the drive's file, so the folder's file exists only here.
    static func verify(_ source: URL, mergedInto dest: URL, beforeRemoving: Bool = false) throws {
        for relative in try items(of: source) {
            let from = Files.plain(source.appending(path: relative, directoryHint: .notDirectory))
            let to = Files.plain(dest.appending(path: relative, directoryHint: .notDirectory))
            let fromKind = Files.kind(from)
            guard Files.kind(to) == fromKind else { throw RepairError.incomplete(relative) }
            guard fromKind == .other else { continue }
            let fromSeconds = Files.modifiedSeconds(from) ?? 0, toSeconds = Files.modifiedSeconds(to) ?? 0
            if toSeconds < fromSeconds { throw RepairError.incomplete(relative) }
            if beforeRemoving && toSeconds == fromSeconds && Files.size(to) != Files.size(from) {
                throw RepairError.incomplete(relative)
            }
        }
    }

    /// Relative paths of everything inside `folder`, parents before children. Links are listed, never followed.
    private static func items(of folder: URL) throws -> [String] {
        try FileManager.default.subpathsOfDirectory(atPath: folder.path(percentEncoded: false)).sorted()
    }

    /// Copies to `.<name>.headroom-repair-<uuid>` beside `to`, then renames that into place.
    private static func copyIntoPlace(_ from: URL, _ to: URL, replacing: Bool, guard pathGuard: PathGuard) throws {
        let temp = Files.plain(to.deletingLastPathComponent()
            .appending(path: ".\(to.lastPathComponent).headroom-repair-\(UUID().uuidString)", directoryHint: .notDirectory))
        do {
            try FileManager.default.copyItem(at: from, to: temp)
            if replacing { try Files.replace(temp, to: to) } else { try Files.rename(temp, to: to) }
        } catch {
            if Files.kind(temp) != .missing, (try? pathGuard.check(temp, for: .remove, within: temp)) != nil {
                try? FileManager.default.removeItem(at: temp)
            }
            throw error
        }
    }
}
