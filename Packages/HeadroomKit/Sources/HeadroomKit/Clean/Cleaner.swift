import Darwin
import Foundation

/// Progress of a clean run, in order: `held` (only when findings are held), then `itemStarted` and `itemFinished`
/// per processed finding, then `finished`. Held, unconfirmed and stopped findings get `itemFinished` without
/// `itemStarted`.
public enum CleanEvent: Sendable {
    case itemStarted(Finding.ID)
    case itemFinished(Finding.ID, CleanRunItem)
    case held([Finding.ID], apps: [RunningApp])
    case finished(CleanRun)
}

/// The only code that removes user data. It processes the findings the user checked, one at a time: it moves them
/// to the Trash, deletes them permanently, or runs a tool's cleanup command. Every removal passes `PathGuard`
/// immediately before it runs.
public actor Cleaner {
    private let catalog: RuleCatalog
    private let paths: HomePaths
    private let remover: any FileRemoving
    private let runner: any ProcessRunning
    private let apps: any RunningAppChecking
    private let space: any VolumeSpaceReading
    /// The active run's stop flag; nil when no run is active. Only one run is active at a time.
    private var currentStop: StopFlag?

    public init(
        catalog: RuleCatalog, paths: HomePaths, remover: any FileRemoving, runner: any ProcessRunning,
        apps: any RunningAppChecking, space: any VolumeSpaceReading
    ) {
        self.catalog = catalog; self.paths = paths; self.remover = remover
        self.runner = runner; self.apps = apps; self.space = space
    }

    /// Cleans the findings that are checked and ready, in the given order. The guard is passed per run because its
    /// drive zones change as drives and relocations change.
    ///
    /// A finding set to "Delete permanently" runs only when its ID is in `confirmedDeletes`, the set the user confirmed
    /// in the destructive confirmation (Ruling 11); any other is recorded as skipped with "Not confirmed".
    ///
    /// Only one run is active at a time. While one is active, a new run removes nothing: its stream emits only
    /// `finished`, with every given finding skipped as "Another clean is running".
    public func run(_ findings: [Finding], guard pathGuard: PathGuard, confirmedDeletes: Set<Finding.ID>) -> AsyncStream<CleanEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: CleanEvent.self)
        guard currentStop == nil else {
            let now = Date()
            let items = findings.map { Work.record($0, .skipped, "Another clean is running") }
            continuation.yield(.finished(CleanRun(startedAt: now, finishedAt: now, items: items)))
            continuation.finish()
            return stream
        }
        let stop = StopFlag()
        currentStop = stop
        let work = Work(
            catalog: catalog, paths: paths, remover: remover, runner: runner, apps: apps, space: space,
            pathGuard: pathGuard, confirmedDeletes: confirmedDeletes, stop: stop)
        // A consumer that goes away stops the run after the current item, like `stop()`.
        continuation.onTermination = { _ in stop.set() }
        Task.detached { [self] in
            let run = await work.process(findings) { _ = continuation.yield($0) }
            // Cleared before `finished` is emitted, so a consumer may start the next run as soon as it sees it.
            await end(stop)
            continuation.yield(.finished(run))
            continuation.finish()
        }
        return stream
    }

    private func end(_ stop: StopFlag) {
        if currentStop === stop { currentStop = nil }
    }

    /// Lets the current item finish; every remaining item is recorded as skipped with "Stopped".
    public func stop() {
        currentStop?.set()
    }
}

/// A stop request for one run. Set from the actor while the run works off it.
private final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.withLock { value = true } }
    var isSet: Bool { lock.withLock { value } }
}

/// One run's work, done off the actor so `stop()` is heard between items.
private struct Work: Sendable {
    let catalog: RuleCatalog
    let paths: HomePaths
    let remover: any FileRemoving
    let runner: any ProcessRunning
    let apps: any RunningAppChecking
    let space: any VolumeSpaceReading
    let pathGuard: PathGuard
    let confirmedDeletes: Set<Finding.ID>
    let stop: StopFlag

    private static let stderrLimit = 500

    /// Processes the run and returns it; the caller emits `finished`.
    func process(_ all: [Finding], emit: (CleanEvent) -> Void) async -> CleanRun {
        var run = CleanRun(startedAt: Date())
        let findings = all.filter { $0.isChecked && $0.status == .ready }
        // Permanent deletes the user did not confirm never run, so they are never held either.
        let unconfirmed = Set(findings.filter { $0.action == .delete && !confirmedDeletes.contains($0.id) }.map(\.id))
        let runnable = findings.filter { !unconfirmed.contains($0.id) }

        // Hold back findings whose quit-first apps are running.
        let quitFirst = Dictionary(runnable.map { ($0.id, catalog.rule(id: $0.ruleId)?.quitFirst ?? []) }) { a, _ in a }
        var wanted: [String] = []
        for f in runnable { for id in quitFirst[f.id] ?? [] where !wanted.contains(id) { wanted.append(id) } }
        let running = wanted.isEmpty ? [] : apps.running(among: wanted)
        var heldReasons: [Finding.ID: String] = [:]
        for f in runnable {
            let blocking = running.filter { (quitFirst[f.id] ?? []).contains($0.bundleID) }
            if !blocking.isEmpty { heldReasons[f.id] = "Quit \(blocking.map(\.name).joined(separator: ", ")) first" }
        }
        if !heldReasons.isEmpty {
            let heldIDs = runnable.map(\.id).filter { heldReasons[$0] != nil }
            let heldApps = running.filter { app in heldIDs.contains { (quitFirst[$0] ?? []).contains(app.bundleID) } }
            emit(.held(heldIDs, apps: heldApps))
        }

        // Free space before the first item, once per affected volume.
        var probes: [(VolumeRef, URL)] = []
        for f in runnable where heldReasons[f.id] == nil && !probes.contains(where: { $0.0 == f.volume }) {
            probes.append((f.volume, probeURL(for: f)))
        }
        let before = probes.map { space.freeSpace(at: $0.1) }

        for f in findings {
            let item: CleanRunItem
            if unconfirmed.contains(f.id) {
                item = record(f, .skipped, "Not confirmed")
            } else if let reason = heldReasons[f.id] {
                item = record(f, .skipped, reason)
            } else if stop.isSet {
                item = record(f, .skipped, "Stopped")
            } else {
                emit(.itemStarted(f.id))
                item = await clean(f)
            }
            run.items.append(item)
            if item.result == .removed {
                switch item.action {
                case .trash: run.trashedBytes += item.sizeBytes ?? 0
                case .delete, .run: run.freedBytes += item.sizeBytes ?? 0
                }
            }
            emit(.itemFinished(f.id, item))
        }

        // Free space after the last item, from the same probes. A reading from another volume (the probe's own
        // volume went away) is unavailable, and that volume adds nothing.
        for (index, probe) in probes.enumerated() {
            if let b = before[index], let a = space.freeSpace(at: probe.1), a.volumeID == b.volumeID {
                run.measuredFreedBytes += a.bytes - b.bytes
            }
        }
        run.finishedAt = Date()
        return run
    }

    /// The finding's location; the home folder for the internal disk and for command findings.
    private func probeURL(for finding: Finding) -> URL {
        if finding.volume == .internalDisk { return paths.home }
        return finding.location ?? paths.home
    }

    private func clean(_ finding: Finding) async -> CleanRunItem {
        // Fail closed: every finding comes from a catalog rule or from the project artifact finder.
        let rule = catalog.rule(id: finding.ruleId)
        guard rule != nil || finding.ruleId.hasPrefix("projects.") else { return record(finding, .failed, "Unknown rule") }
        if let line = finding.commandLine {
            // Only the exact command the catalog defines is ever run.
            guard let command = rule?.command, line == command else {
                return record(finding, .failed, "Command does not match the catalog")
            }
            return await runCommand(finding, line)
        }
        guard let path = finding.path else { return record(finding, .failed, "No path") }
        guard let location = finding.location else { return record(finding, .failed, "No location") }
        guard finding.action != .run else { return record(finding, .failed, "Invalid action") }
        if Self.isGone(path) { return record(finding, .skipped, "Already gone") }
        // The scanner never offers a final link (Ruling 8), so a link here appeared after the scan, for example a
        // relocation that moved the folder to a drive. Never remove it.
        if Files.kind(path) == .link { return record(finding, .skipped, "Changed since scan") }
        do {
            // Checked immediately before removal. The checked path itself is removed, never the resolved form,
            // so a link is removed as a link.
            try pathGuard.check(path, for: .remove, within: location)
            if finding.action == .trash { try remover.trash(path) } else { try remover.delete(path) }
            return record(finding, .removed, nil)
        } catch let refusal as GuardRefusal {
            return record(finding, .failed, Self.describe(refusal))
        } catch {
            return record(finding, .failed, error.localizedDescription)
        }
    }

    private func runCommand(_ finding: Finding, _ line: [String]) async -> CleanRunItem {
        guard finding.action == .run, let executable = line.first else {
            return record(finding, .failed, line.isEmpty ? "No command" : "Invalid action")
        }
        do {
            let result = try await runner.run(executable, Array(line.dropFirst()), timeout: .commandTimeout)
            guard result.exitCode == 0 else {
                let stderr = String(result.stderr.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.stderrLimit))
                return record(finding, .failed, stderr.isEmpty ? "Exited with code \(result.exitCode)" : stderr)
            }
            return record(finding, .removed, nil)
        } catch ProcessError.notFound(let name) {
            return record(finding, .failed, "\(name) not found")
        } catch ProcessError.timedOut(let seconds) {
            return record(finding, .failed, "Timed out after \(seconds) seconds")
        } catch ProcessError.launchFailed(let reason) {
            return record(finding, .failed, reason)
        } catch {
            return record(finding, .failed, error.localizedDescription)
        }
    }

    private func record(_ finding: Finding, _ result: CleanItemResult, _ error: String?) -> CleanRunItem {
        Self.record(finding, result, error)
    }

    static func record(_ finding: Finding, _ result: CleanItemResult, _ error: String?) -> CleanRunItem {
        let path = finding.commandLine.map { $0.joined(separator: " ") } ?? finding.path?.path(percentEncoded: false) ?? ""
        return CleanRunItem(
            ruleId: finding.ruleId, path: path, sizeBytes: finding.sizeBytes, action: finding.action,
            result: result, error: error)
    }

    /// True when the final component no longer exists. Uses `lstat`, so a dangling link still counts as present.
    private static func isGone(_ url: URL) -> Bool {
        var info = stat()
        if lstat(url.path(percentEncoded: false), &info) == 0 { return false }
        return errno == ENOENT || errno == ENOTDIR
    }

    private static func describe(_ refusal: GuardRefusal) -> String {
        switch refusal {
        case .protectedPath(let p): "Refused: \(p) is a protected folder"
        case .gitFolder(let p): "Refused: \(p) is inside a Git folder"
        case .outsideLocation(let p): "Refused: \(p) is outside the rule's location"
        case .outsideAllowedZone(let p): "Refused: \(p) is outside the allowed folders"
        case .unresolvable(let p): "Refused: \(p) could not be resolved"
        }
    }
}
