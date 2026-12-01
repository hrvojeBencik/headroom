import Foundation
import HeadroomKit

/// A problem or notice to show under a relocation row. `failure` is set for a refusal that has a fix button.
struct RelocationIssue: Equatable {
    let message: String
    var failure: RelocationFailure?
}

/// One step of a running relocation operation: copying, verifying, linking or another named step.
struct RelocationActivity: Equatable {
    /// The relocation the operation runs on; nil for a move (its progress is in the Move folder sheet) and for
    /// deleting a drive copy (its progress is in the drive's box).
    let relocationID: Relocation.ID?
    /// The volume UUID of the drive the operation works on. Eject is disabled for it meanwhile.
    let driveID: String?
    var step: String
    /// Whether Stop is offered: moves and moves back can be cancelled while copying and verifying.
    var stoppable: Bool
}

/// One target of a move, as the Move folder sheet shows it.
struct MoveProgressItem: Identifiable, Equatable {
    enum Step: Equatable { case waiting, copying, verifying, linking, puttingBack, done, failed(String) }

    let id: String
    let title: String
    var step: Step = .waiting
    var movedBytes: Int64?
}

/// A finished move back whose drive copy the user may delete.
struct DriveCopyPrompt: Identifiable, Equatable {
    var id: Relocation.ID { relocation.id }
    let relocation: Relocation
    let driveName: String
}

// Relocation state lives in `AppModel`; these are its operations: launch recovery, health checks, moves, confirm,
// undo, move back, repair and the fixes for refused preconditions.
extension AppModel {
    /// Relocations waiting for Delete backup or Undo.
    var backupsAwaitingCount: Int { relocations.filter { $0.state == .awaitingConfirmation }.count }

    /// Relocations in Drive missing, Destination missing or Broken.
    var relocationWarnings: [Relocation] { relocations.filter { $0.state.isWarning } }

    /// True while any relocation is Drive missing, Destination missing or Broken: the menu bar icon shows a warning.
    var hasRelocationWarning: Bool { relocations.contains { $0.state.isWarning } }

    /// The relocation's drive when it is mounted.
    func connectedDrive(for relocation: Relocation) -> Drive? {
        drives.first { $0.volumeUUID == relocation.driveVolumeUUID && $0.mountPath != nil }
    }

    /// The drive's current name when mounted, else the name saved with the relocation.
    func driveName(for relocation: Relocation) -> String {
        connectedDrive(for: relocation)?.name ?? relocation.driveName
    }

    func relocations(on drive: Drive) -> [Relocation] {
        relocations.filter { $0.driveVolumeUUID == drive.volumeUUID }
    }

    func displayPath(_ path: String) -> String { RelocationText.displayPath(path, home: homePath) }

    var homeURL: URL { services.home }

    /// Why a folder picked for the `projects` target cannot be moved, or nil when it can: it must resolve strictly
    /// inside the home folder, and the path guard must allow renaming it (home and protected folders are refused).
    func projectsSourceRefusal(_ url: URL) -> String? {
        let refused = String(localized: "Headroom cannot move \(displayPath(url.path(percentEncoded: false))). Choose a folder inside your home folder that is not a folder macOS protects, such as Documents or Library.")
        guard let resolved = try? currentGuard().check(url, for: .rename, within: nil),
              let home = try? PathGuard.resolve(services.home) else { return refused }
        let parts = { (u: URL) in
            u.path(percentEncoded: false).split(separator: "/").map { $0.precomposedStringWithCanonicalMapping.lowercased() }
        }
        let r = parts(resolved), h = parts(home)
        guard r.count > h.count, Array(r.prefix(h.count)) == h else { return refused }
        return nil
    }

    var journalPath: String { services.journalURL.path(percentEncoded: false) }
    var relocationsPath: String { services.relocationsURL.path(percentEncoded: false) }

    func reloadRelocations() async {
        do {
            let stored = try await services.relocationStore.all()
            if relocations != stored { relocations = stored }
            relocationsUnreadable = false
        } catch {
            relocationsUnreadable = true
            Log.app.error("Relocations load failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Evaluates every relocation, rewrites links after a mount path change and saves the states. Skipped while a
    /// relocation operation runs (the operation runs it when it ends). A call during a running check asks for one more
    /// check right after it, and waits for both.
    func runHealthCheck() async {
        if let healthTask {
            healthRerunRequested = true
            await healthTask.value
            return
        }
        guard !isRelocationBusy else { return }
        let task = Task { [weak self] in
            guard let self else { return }
            repeat {
                self.healthRerunRequested = false
                await self.performHealthCheck()
            } while self.healthRerunRequested && !self.isRelocationBusy
        }
        healthTask = task
        await task.value
        healthTask = nil
    }

    private func performHealthCheck() async {
        let store = services.relocationStore
        let checker = services.healthChecker
        let current = drives
        let stored: [Relocation]
        do {
            stored = try await store.all()
            relocationsUnreadable = false
        } catch {
            relocationsUnreadable = true
            Log.app.error("Relocations load failed: \(error.localizedDescription, privacy: .public)")
            return
        }
        do {
            let result = try await checker.check(stored, drives: current)
            journalUnreadable = result.journalUnreadable
            rewriteFailures = Set(result.rewriteFailures)
            rewrittenLinks.formUnion(result.reports.filter(\.linkRewritten).map(\.relocationId))
        } catch {
            Log.app.error("Relocation health check failed: \(error.localizedDescription, privacy: .public)")
        }
        await reloadRelocations()
    }

    func recoverInterruptedOperation() async {
        do {
            if let outcome = try await services.relocator.recoverInterrupted(drives: drives) {
                recoveryMessage = RelocationText.recovery(outcome, home: homePath)
                Log.app.info("Recovered an interrupted relocation operation")
            }
        } catch {
            recoveryMessage = RelocationText.recoveryFailed(error)
            Log.app.error("Relocation recovery failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Starts `body` as the one relocation operation, after a running health check. Returns false while another
    /// operation runs. Afterwards relocations, drives and health are reloaded.
    @discardableResult
    private func runRelocationOperation(_ relocationID: Relocation.ID?, driveID: String?, step: String,
                                        stoppable: Bool = false, _ body: @escaping @MainActor () async -> Void) -> Bool {
        guard !isRelocationBusy, !isCleaning else { return false }
        isRelocationBusy = true
        if let relocationID { relocationIssues[relocationID] = nil }
        relocationActivity = RelocationActivity(
            relocationID: relocationID, driveID: driveID, step: step, stoppable: stoppable)
        operationTask = Task { [weak self] in
            guard let self else { return }
            await self.startupTask?.value
            await self.healthTask?.value
            await body()
            // The move changed folders the last scan saw: its rows are stale and must not be cleaned.
            self.discardScanResults()
            await self.reloadRelocations()
            self.relocationActivity = nil
            self.isRelocationBusy = false
            self.operationTask = nil
            await self.reloadDrives()
            self.refreshDiskStatus()
            await self.runHealthCheck()
        }
        return true
    }

    /// Cancels a running move or move back. The kit discards the partial copy and leaves the source as it was.
    func stopRelocationOperation() {
        guard relocationActivity?.stoppable == true else { return }
        operationTask?.cancel()
    }

    /// After a cancelled stream the kit is still finishing: rolling back, or completing a step it was past stopping.
    /// Waits (up to a minute) until its journal is clear, so the outcome can be read from the store and the next
    /// operation does not start meanwhile. The wait itself is not cancelled. Returns false when the journal stayed.
    private func waitForRollback() async -> Bool {
        relocationActivity?.stoppable = false
        relocationActivity?.step = String(localized: "Putting things back…")
        let journal = services.relocationJournal
        return await Task.detached {
            for _ in 0..<300 {
                let pending: Bool
                do { pending = try await journal.current() != nil } catch { return true }
                guard pending else { return true }
                try? await Task.sleep(for: .milliseconds(200))
            }
            return false
        }.value
    }

    /// Whether a relocation operation works on the drive now.
    func isRelocating(on drive: Drive) -> Bool { relocationActivity?.driveID == drive.volumeUUID }

    /// Relocation actions are disabled while one runs, during launch recovery and while a clean runs.
    var relocationActionsDisabled: Bool { isRelocationBusy || isCleaning }

    private func isConnected(_ volumeUUID: String) -> Bool {
        drives.contains { $0.volumeUUID == volumeUUID && $0.mountPath != nil }
    }

    private func report(_ error: Error, for relocation: Relocation) {
        let message = RelocationText.message(
            for: error, driveName: driveName(for: relocation), home: homePath,
            driveConnected: isConnected(relocation.driveVolumeUUID))
        relocationIssues[relocation.id] = RelocationIssue(message: message, failure: error as? RelocationFailure)
        Log.app.error("Relocation operation failed: \(String(describing: error), privacy: .private)")
    }

    private static func stepTitle(_ progress: RelocationProgress) -> String {
        switch progress {
        case .copying: String(localized: "Copying…")
        case .verifying: String(localized: "Verifying…")
        case .linking: String(localized: "Linking…")
        case .finished: String(localized: "Done")
        }
    }

    // MARK: Move

    func presentMoveSheet(_ drive: Drive) {
        guard !relocationActionsDisabled else { return }
        moveProgress = []
        moveSheetDrive = drive
    }

    func dismissMoveSheet() {
        guard !isMoving else { return }
        moveSheetDrive = nil
        moveProgress = []
    }

    func preconditionFailures(_ target: RelocationTarget, source: URL, drive: Drive) async -> [RelocationFailure] {
        await bootstrapTask?.value
        return await services.relocator.preconditionFailures(target: target, source: source, drive: drive)
    }

    /// Relocates the targets one after another. Each ends done or failed with its reason in `moveProgress`.
    func relocate(_ targets: [(RelocationTarget, URL)], to drive: Drive) {
        guard !targets.isEmpty, !relocationActionsDisabled else { return }
        moveProgress = targets.map { MoveProgressItem(id: $0.0.id, title: $0.0.displayName) }
        isMoving = true
        let step = String(localized: "Moving…")
        runRelocationOperation(nil, driveID: drive.volumeUUID, step: step, stoppable: true) { [weak self] in
            guard let self else { return }
            for (index, (target, source)) in targets.enumerated() {
                if Task.isCancelled {
                    self.setMoveStep(index, .failed(String(localized: "Stopped")))
                    continue
                }
                await self.relocateOne(target, source: source, drive: drive, index: index)
            }
            self.isMoving = false
        }
    }

    private func setMoveStep(_ index: Int, _ step: MoveProgressItem.Step, movedBytes: Int64? = nil) {
        guard moveProgress.indices.contains(index) else { return }
        moveProgress[index].step = step
        if let movedBytes { moveProgress[index].movedBytes = movedBytes }
    }

    private func relocateOne(_ target: RelocationTarget, source: URL, drive: Drive, index: Int) async {
        setMoveStep(index, .copying)
        relocationActivity?.stoppable = true
        let before = Set(relocations.map(\.id))
        var finished = false
        do {
            for try await progress in await services.relocator.relocate(target: target, source: source, drive: drive) {
                switch progress {
                case .copying:
                    setMoveStep(index, .copying)
                    relocationActivity?.stoppable = true
                case .verifying: setMoveStep(index, .verifying)
                case .linking:
                    // From linking on the move completes even when stopped.
                    setMoveStep(index, .linking)
                    relocationActivity?.stoppable = false
                case .finished(let record):
                    finished = true
                    setMoveStep(index, .done, movedBytes: record.sizeBytes)
                }
            }
            if !finished { await settleStoppedMove(target, source: source, index: index, before: before) }
        } catch {
            let message = RelocationText.message(
                for: error, driveName: drive.name, home: homePath, driveConnected: isConnected(drive.volumeUUID))
            setMoveStep(index, .failed(message))
            Log.app.error("Move failed: \(String(describing: error), privacy: .private)")
        }
        await reloadRelocations()
    }

    /// The stream ended without `.finished` because Stop was clicked. Waits for the kit to finish, then reads the
    /// store: a new record for the source means the move completed after all.
    private func settleStoppedMove(_ target: RelocationTarget, source: URL, index: Int,
                                   before: Set<Relocation.ID>) async {
        setMoveStep(index, .puttingBack)
        let settled = await waitForRollback()
        await reloadRelocations()
        let path = Self.comparablePath(source)
        let completed = relocations.first {
            !before.contains($0.id) && $0.targetId == target.id
                && Self.comparablePath(URL(filePath: $0.sourcePath)) == path
        }
        if let record = completed {
            setMoveStep(index, .done, movedBytes: record.sizeBytes)
        } else if settled {
            setMoveStep(index, .failed(String(localized: "Stopped")))
        } else {
            setMoveStep(index, .failed(RelocationText.unfinishedRollback))
        }
    }

    private static func comparablePath(_ url: URL) -> String {
        var p = url.standardizedFileURL.path(percentEncoded: false)
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        return p.precomposedStringWithCanonicalMapping.lowercased()
    }

    // MARK: Confirm, undo, move back, repair

    func deleteBackup(_ relocation: Relocation) {
        let step = String(localized: "Deleting backup…")
        runRelocationOperation(relocation.id, driveID: relocation.driveVolumeUUID, step: step) { [weak self] in
            guard let self else { return }
            do {
                if case .leftover(let path) = try await self.services.relocator.deleteBackup(relocation.id) {
                    self.relocationIssues[relocation.id] = RelocationIssue(
                        message: RelocationText.backupLeftover(path, home: self.homePath))
                }
            } catch {
                self.report(error, for: relocation)
            }
        }
    }

    func undo(_ relocation: Relocation) {
        guard let drive = connectedDrive(for: relocation) else {
            report(RelocationFailure.driveNotConnected, for: relocation)
            return
        }
        let step = String(localized: "Undoing…")
        runRelocationOperation(relocation.id, driveID: drive.volumeUUID, step: step) { [weak self] in
            guard let self else { return }
            do {
                try await self.services.relocator.undo(relocation.id, drive: drive)
            } catch {
                self.report(error, for: relocation)
            }
        }
    }

    /// Moves the folder back. On success, asks whether to delete the drive copy.
    func restore(_ relocation: Relocation) {
        guard let drive = connectedDrive(for: relocation) else {
            report(RelocationFailure.driveNotConnected, for: relocation)
            return
        }
        let step = Self.stepTitle(.copying)
        runRelocationOperation(relocation.id, driveID: drive.volumeUUID, step: step, stoppable: true) { [weak self] in
            guard let self else { return }
            var restored: Relocation?
            do {
                for try await progress in await self.services.relocator.restore(relocation.id, drive: drive) {
                    if case .finished(let record) = progress { restored = record }
                    self.relocationActivity?.step = Self.stepTitle(progress)
                    if progress == .linking { self.relocationActivity?.stoppable = false }
                }
                if restored == nil {
                    // Stopped: the kit finishes first. The record gone from the store means the folder is back.
                    let settled = await self.waitForRollback()
                    await self.reloadRelocations()
                    if !self.relocations.contains(where: { $0.id == relocation.id }) {
                        restored = relocation
                    } else if settled {
                        self.report(CancellationError(), for: relocation)
                    } else {
                        self.relocationIssues[relocation.id] = RelocationIssue(
                            message: RelocationText.unfinishedRollback)
                    }
                }
                if let restored {
                    self.driveCopyPrompt = DriveCopyPrompt(relocation: restored, driveName: drive.name)
                }
            } catch {
                self.report(error, for: relocation)
            }
        }
    }

    /// Deletes the drive copy of a moved-back folder. The kit refuses when anything still uses the copy.
    func deleteDriveCopy(_ prompt: DriveCopyPrompt) {
        driveCopyPrompt = nil
        Task { [weak self] in
            guard let self else { return }
            await self.operationTask?.value
            guard let drive = self.drives.first(where: { $0.volumeUUID == prompt.relocation.driveVolumeUUID }) else {
                self.relocationAlert = RelocationText.failure(.driveNotConnected)
                return
            }
            let step = String(localized: "Deleting the copy on \(drive.name)…")
            let started = self.runRelocationOperation(nil, driveID: drive.volumeUUID, step: step) { [weak self] in
                guard let self else { return }
                do {
                    try await self.services.relocator.deleteDriveCopy(of: prompt.relocation, drive: drive)
                } catch {
                    self.relocationAlert = RelocationText.message(
                        for: error, driveName: drive.name, home: self.homePath, driveConnected: true)
                    Log.app.error("Drive copy deletion failed: \(String(describing: error), privacy: .private)")
                }
            }
            if !started {
                self.relocationAlert = String(localized: "Another relocation operation is running. Try again when it ends.")
            }
        }
    }

    func repair(_ relocation: Relocation) {
        guard let drive = connectedDrive(for: relocation) else {
            report(RelocationFailure.driveNotConnected, for: relocation)
            return
        }
        let step = String(localized: "Repairing…")
        runRelocationOperation(relocation.id, driveID: drive.volumeUUID, step: step) { [weak self] in
            guard let self else { return }
            do {
                if case .leftover(let path) = try await self.services.healthChecker.repair(relocation, drive: drive) {
                    self.relocationIssues[relocation.id] = RelocationIssue(
                        message: RelocationText.repairLeftover(path, home: self.homePath))
                }
            } catch {
                self.report(error, for: relocation)
            }
        }
    }

    /// Clears a relocation's message, after the user fixed what it named.
    func clearIssue(_ id: Relocation.ID) { relocationIssues[id] = nil }

    // MARK: Fixes

    /// Returns an error message, or nil when the daemons were stopped.
    func stopGradleDaemons() async -> String? {
        await bootstrapTask?.value
        do {
            try await services.relocator.stopGradleDaemons()
            return nil
        } catch {
            return RelocationText.message(for: error, driveName: "", home: homePath)
        }
    }

    /// Returns an error message, or nil when every simulator was shut down.
    func shutDownSimulators() async -> String? {
        await bootstrapTask?.value
        do {
            try await services.relocator.shutDownSimulators()
            return nil
        } catch {
            return RelocationText.message(for: error, driveName: "", home: homePath)
        }
    }
}
