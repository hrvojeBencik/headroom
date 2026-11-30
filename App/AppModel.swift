import Foundation
import Observation
import HeadroomKit

enum SidebarItem: String, CaseIterable, Identifiable {
    case overview, clean, drives, history

    var id: String { rawValue }

    var title: LocalizedStringResource {
        switch self {
        case .overview: "Overview"
        case .clean: "Clean"
        case .drives: "Drives"
        case .history: "History"
        }
    }

    var symbol: String {
        switch self {
        case .overview: "gauge.with.dots.needle.33percent"
        case .clean: "sparkles"
        case .drives: "externaldrive"
        case .history: "clock.arrow.circlepath"
        }
    }
}

enum ScanState: Equatable {
    case idle
    case scanning(finishedGroups: Set<RuleGroup>)
    case done
}

enum CleanState: Equatable {
    case idle
    case running(current: Finding.ID?, done: Int, total: Int)
    case finished(CleanRun)
}

/// How one finding stands during a clean run.
enum CleanItemState: Equatable {
    case waiting
    case running
    case done
    case failed(String)
}

struct DiskStatus: Equatable {
    var freeBytes: Int64
    var totalBytes: Int64

    /// Used bytes, and the last scan's reclaimable bytes clamped so they never exceed used.
    func usage(reclaimable: Int64?) -> (used: Int64, reclaimable: Int64) {
        let used = max(totalBytes - freeBytes, 0)
        return (used, min(max(reclaimable ?? 0, 0), used))
    }
}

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

/// Another erase is already running.
struct EraseInProgress: Error, LocalizedError {
    var errorDescription: String? { String(localized: "Another erase is already running.") }
}

@MainActor @Observable
final class AppModel {
    var selection: SidebarItem = .overview
    var settings: AppSettings
    var internalDisk: DiskStatus?
    /// The startup volume's name, read once in `bootstrap()`.
    var internalDiskName = "Macintosh HD"
    var findings: [Finding] = []
    var scanState: ScanState = .idle
    var cleanState: CleanState = .idle
    var isCleaning: Bool { if case .running = cleanState { true } else { false } }
    var heldApps: [RunningApp] = []
    var heldCount = 0
    /// Set when a retry skipped findings that were switched to "Delete permanently" after the confirmation.
    var deleteNotice = false
    @ObservationIgnored private var lastConfirmedDeletes = Set<Finding.ID>()
    var itemStates: [Finding.ID: CleanItemState] = [:]
    /// Past clean runs, newest first.
    var history: [CleanRun] = []
    /// The run History should show selected, set by the summary's "View in History".
    var selectedHistoryRunID: CleanRun.ID?
    /// Mounted external drives, refreshed on every mount, unmount and rename.
    var drives: [Drive] = []
    /// The drive an erase is running on, held here so navigation cannot lose it.
    var erasingDriveID: Drive.ID?
    var lastEraseResult: EraseResult?
    /// The drive the erase sheet is open for.
    var eraseSheetDrive: Drive?

    // Relocation
    var relocations: [Relocation] = []
    /// Set while a relocation operation or launch recovery runs. Every relocation action is disabled meanwhile, so
    /// only one runs at a time (the kit's journal also refuses a second one).
    var isRelocationBusy = false
    var relocationActivity: RelocationActivity?
    var relocationIssues: [Relocation.ID: RelocationIssue] = [:]
    /// Relocations whose link the health check pointed at the drive's new mount path this session.
    var rewrittenLinks: Set<Relocation.ID> = []
    /// Relocations whose link needed rewriting but could not be rewritten.
    var rewriteFailures: Set<Relocation.ID> = []
    var journalUnreadable = false
    var relocationsUnreadable = false
    /// What launch recovery did, shown once in an alert and in the menu bar panel.
    var recoveryMessage: String?
    /// The drive the Move folder sheet is open for.
    var moveSheetDrive: Drive?
    var moveProgress: [MoveProgressItem] = []
    /// Set while the Move folder sheet's targets run; the sheet cannot be closed meanwhile.
    var isMoving = false
    var driveCopyPrompt: DriveCopyPrompt?
    /// A relocation message with no row to show it in, such as a failed drive copy deletion.
    var relocationAlert: String?

    @ObservationIgnored private var services: AppServices
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var cleanTask: Task<Void, Never>?
    @ObservationIgnored private var timerTask: Task<Void, Never>?
    @ObservationIgnored private var driveTask: Task<Void, Never>?
    @ObservationIgnored private var heldIDs: [Finding.ID] = []
    @ObservationIgnored private var didBootstrap = false
    @ObservationIgnored private var didStart = false
    @ObservationIgnored private var bootstrapTask: Task<Void, Never>?
    @ObservationIgnored private var activeCleaner: Cleaner?
    @ObservationIgnored private var rulesCache: [String: Rule]?
    @ObservationIgnored private var startupTask: Task<Void, Never>?
    @ObservationIgnored private var healthTask: Task<Void, Never>?
    @ObservationIgnored private var operationTask: Task<Void, Never>?
    /// A health check was asked for while one ran: it runs once more right after.
    @ObservationIgnored private var healthRerunRequested = false

    init(services: AppServices) {
        self.services = services
        self.settings = services.settingsStore.load(home: services.home)
        refreshDiskStatus()
    }

    /// Runs `bootstrap()` then `startTimers()`, once. Called at launch.
    func start() {
        guard !didStart else { return }
        didStart = true
        bootstrapTask = Task { [weak self] in
            await self?.bootstrap()
            self?.startTimers()
        }
        startupTask = Task { [weak self] in
            await self?.bootstrapTask?.value
            await self?.startRelocationMonitoring()
        }
    }

    /// Launch order: drives, recovery of an interrupted operation (once), relocations, health check, then drive events.
    private func startRelocationMonitoring() async {
        // The stream is created first so no event is lost while the startup steps run.
        let events = services.driveMonitor.events()
        isRelocationBusy = true
        await reloadDrives()
        await recoverInterruptedOperation()
        await reloadRelocations()
        isRelocationBusy = false
        await runHealthCheck()
        startDriveMonitoring(events)
    }

    /// Loads the login shell's `PATH` once and rebuilds the services that run commands.
    func bootstrap() async {
        guard !didBootstrap else { return }
        didBootstrap = true
        if let name = try? URL(filePath: "/").resourceValues(forKeys: [.volumeLocalizedNameKey]).volumeLocalizedName {
            internalDiskName = name
        }
        let environment = await ShellEnvironment.load(home: services.home)
        services = .live(environment: environment, home: services.home)
        rulesCache = nil
        Log.app.info("Headroom bootstrap finished")
    }

    // MARK: Scan

    func startScan() {
        if case .running = cleanState { return }
        scanTask?.cancel()
        itemStates = [:]
        lastConfirmedDeletes = []
        deleteNotice = false
        findings = []
        scanState = .scanning(finishedGroups: [])
        scanTask = Task { [weak self] in
            await self?.bootstrapTask?.value
            await self?.startupTask?.value
            guard !Task.isCancelled, let self else { return }
            let roots = self.settings.projectRoots.map { HomePaths(home: self.services.home).expand($0) }
            let staleDays = self.settings.staleDays
            let service = self.services.scanService
            let stream = await service.scan(projectRoots: roots, staleDays: staleDays)
            for await event in stream {
                if Task.isCancelled { return }
                self.apply(event)
            }
            if !Task.isCancelled { self.scanStreamEnded() }
        }
    }

    func cancelScan() {
        scanTask?.cancel()
        scanTask = nil
        scanState = .idle
    }

    private func apply(_ event: ScanEvent) {
        switch event {
        case .groupStarted:
            break
        case .groupFinished(let group, let groupFindings):
            findings.removeAll { $0.group == group }
            findings += groupFindings
            if case .scanning(var done) = scanState {
                done.insert(group)
                scanState = .scanning(finishedGroups: done)
            }
        case .finished(let all):
            findings = all
            scanState = .done
            settings.lastScanAt = Date()
            settings.lastScanReclaimableBytes = all
                .filter { $0.isChecked && $0.status == .ready }
                .reduce(0) { $0 + ($1.sizeBytes ?? 0) }
            services.settingsStore.save(settings)
        }
    }

    private func scanStreamEnded() {
        if case .scanning = scanState { scanState = .idle }
    }

    // MARK: Review

    var catalog: RuleCatalog { services.catalog }
    var homePath: String { services.home.path }

    /// Checks or unchecks findings in one pass. Findings that are not `.ready` stay unchecked.
    func setChecked(_ ids: Set<Finding.ID>, _ checked: Bool) {
        guard !ids.isEmpty else { return }
        var updated = findings
        for index in updated.indices where ids.contains(updated[index].id) && updated[index].status == .ready {
            updated[index].isChecked = checked
        }
        findings = updated
    }

    /// Sets Trash or Delete permanently in one pass. Command findings and non-ready findings are left alone.
    func setAction(_ action: CleanAction, for ids: Set<Finding.ID>) {
        guard action != .run, !ids.isEmpty else { return }
        var updated = findings
        for index in updated.indices
        where ids.contains(updated[index].id) && updated[index].status == .ready && updated[index].action != .run {
            updated[index].action = action
        }
        findings = updated
    }

    /// The rule's "Rebuilt by" text, looked up in a dictionary built once from the catalog.
    func rebuiltBy(ruleId: String) -> String {
        if ruleId.hasPrefix("projects.") { return String(localized: "Rebuilt by the next install or build") }
        return rulesByID()[ruleId]?.rebuiltBy ?? ""
    }

    /// The rule's command line, from the same memoised lookup.
    func ruleCommand(ruleId: String) -> [String] {
        rulesByID()[ruleId]?.command ?? []
    }

    private func rulesByID() -> [String: Rule] {
        if let rulesCache { return rulesCache }
        let built = Dictionary(services.catalog.rules.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        rulesCache = built
        return built
    }

    // MARK: Clean

    /// Cleans everything checked except findings set to "Delete permanently": those need the confirmation sheet.
    func clean() { startClean(only: nil, confirmedDeletes: []) }

    /// Cleans only the findings the user confirmed. A finding set to "Delete permanently" runs only if its ID
    /// is in `confirmedDeletes`, the set that passed the confirmation sheet.
    func clean(only ids: Set<Finding.ID>, confirmedDeletes: Set<Finding.ID>) {
        lastConfirmedDeletes = confirmedDeletes
        startClean(only: ids, confirmedDeletes: confirmedDeletes)
    }

    /// Held findings that are set to "Delete permanently" but were not confirmed.
    var heldNeedsConfirmation: Bool {
        _ = heldCount
        return findings.contains { heldIDs.contains($0.id) && $0.action == .delete && !lastConfirmedDeletes.contains($0.id) }
    }

    func retryHeld() {
        let ids = Set(heldIDs)
        guard !ids.isEmpty else { return }
        let confirmed = lastConfirmedDeletes.intersection(ids)
        let dropsDeletes = heldNeedsConfirmation
        let runnable = findings.contains { ids.contains($0.id) && $0.isChecked && $0.status == .ready
            && ($0.action != .delete || confirmed.contains($0.id)) }
        if runnable { startClean(only: ids, confirmedDeletes: confirmed) }
        deleteNotice = dropsDeletes
    }

    func stopClean() {
        if let cleaner = activeCleaner {
            Task { await cleaner.stop() }
        } else {
            // Still waiting for bootstrap: nothing has started, so cancelling the task is enough.
            cleanTask?.cancel()
        }
    }

    /// Closes the summary sheet.
    func dismissSummary() {
        if case .finished = cleanState { cleanState = .idle }
    }

    func emptyTrash() async throws {
        try await services.trashEmptier.emptyTrash()
    }

    func currentGuard() -> PathGuard {
        let paths = HomePaths(home: services.home)
        let roots = settings.projectRoots.map { paths.expand($0) }
        return PathGuard(
            home: services.home, driveZones: DriveZone.zones(drives: drives, relocations: relocations, projectRoots: roots))
    }

    private func startClean(only ids: Set<Finding.ID>?, confirmedDeletes: Set<Finding.ID>) {
        if case .running = cleanState { return }
        // Clean and relocation never run together.
        guard !isRelocationBusy else { return }
        var selected = ids.map { set in findings.filter { set.contains($0.id) } } ?? findings
        selected.removeAll { $0.action == .delete && !confirmedDeletes.contains($0.id) }
        deleteNotice = false
        let total = selected.filter { $0.isChecked && $0.status == .ready }.count
        heldApps = []
        heldIDs = []
        heldCount = 0
        var states: [Finding.ID: CleanItemState] = [:]
        for finding in selected where finding.isChecked && finding.status == .ready { states[finding.id] = .waiting }
        itemStates = states
        cleanState = .running(current: nil, done: 0, total: total)
        cleanTask = Task { [weak self] in
            await self?.bootstrapTask?.value
            await self?.startupTask?.value
            guard let self else { return }
            if Task.isCancelled {
                self.cleanState = .idle
                return
            }
            let cleaner = self.services.cleaner
            let history = self.services.historyStore
            let pathGuard = self.currentGuard()
            self.activeCleaner = cleaner
            let stream = await cleaner.run(selected, guard: pathGuard)
            var removed = Set<Finding.ID>()
            var done = 0
            for await event in stream {
                switch event {
                case .itemStarted(let id):
                    self.itemStates[id] = .running
                    self.cleanState = .running(current: id, done: done, total: total)
                case .itemFinished(let id, let item):
                    done += 1
                    if item.result == .removed { removed.insert(id) }
                    switch item.result {
                    case .removed: self.itemStates[id] = .done
                    case .failed: self.itemStates[id] = .failed(item.error ?? String(localized: "Failed"))
                    case .skipped: self.itemStates[id] = .failed(item.error ?? String(localized: "Skipped"))
                    }
                    self.cleanState = .running(current: nil, done: done, total: total)
                case .held(let heldFindingIDs, let apps):
                    self.heldIDs = heldFindingIDs
                    self.heldApps = apps
                    self.heldCount = heldFindingIDs.count
                case .finished(let run):
                    self.activeCleaner = nil
                    await self.finishClean(run, removed: removed, history: history)
                }
            }
            self.activeCleaner = nil
        }
    }

    private func finishClean(_ run: CleanRun, removed: Set<Finding.ID>, history: HistoryStore) async {
        itemStates = itemStates.filter { if case .failed = $0.value { true } else { false } }
        let refused = !run.items.isEmpty
            && run.items.allSatisfy { $0.result == .skipped && $0.error == "Another clean is running" }
        guard !refused else {
            cleanState = .idle
            return
        }
        cleanState = .finished(run)
        findings.removeAll { removed.contains($0.id) }
        do {
            try await history.append(run)
        } catch {
            Log.app.error("History append failed: \(error.localizedDescription, privacy: .public)")
        }
        await reloadHistory()
        refreshDiskStatus()
    }

    /// Reads the history file. On error it logs and keeps the old list.
    func reloadHistory() async {
        do {
            history = try await services.historyStore.all()
        } catch {
            Log.app.error("History load failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: Drives

    /// Reloads the drives, the startup disk status and relocation health on every drive event.
    private func startDriveMonitoring(_ events: AsyncStream<DriveEvent>) {
        guard driveTask == nil else { return }
        driveTask = Task { [weak self] in
            for await _ in events {
                if Task.isCancelled { return }
                await self?.reloadDrives()
                self?.refreshDiskStatus()
                await self?.runHealthCheck()
            }
        }
    }

    private func reloadDrives() async {
        let current = await services.driveMonitor.currentDrives()
        if drives != current { drives = current }
    }

    /// Volume names on the drive's physical disk (read-only listing).
    func volumeNames(on drive: Drive) async throws -> [String] {
        await bootstrapTask?.value
        return try await services.driveEraser.volumeNames(on: drive)
    }

    func isErasing(_ drive: Drive) -> Bool { erasingDriveID == drive.id }

    /// Opens the erase sheet, hosted by the main window, so it survives sidebar changes.
    func presentErase(_ drive: Drive) {
        guard erasingDriveID == nil else { return }
        lastEraseResult = nil
        eraseSheetDrive = drive
    }

    func dismissEraseSheet() {
        guard erasingDriveID == nil else { return }
        eraseSheetDrive = nil
        lastEraseResult = nil
    }

    /// Runs the erase in a model-owned task, so the outcome is kept whatever the views do meanwhile.
    func startErase(_ drive: Drive, newName: String) {
        guard erasingDriveID == nil else { return }
        erasingDriveID = drive.id
        lastEraseResult = nil
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.performErase(drive, newName: newName)
                self.lastEraseResult = .done
            } catch {
                Log.app.error("Erase failed: \(error.localizedDescription, privacy: .public)")
                self.lastEraseResult = EraseResult(error: error)
            }
            self.erasingDriveID = nil
        }
    }

    /// Erases the drive's whole physical disk as APFS. `DriveMonitor` lists only external, non-startup volumes.
    /// Refuses while another erase runs.
    func erase(_ drive: Drive, newName: String) async throws {
        guard erasingDriveID == nil else { throw EraseInProgress() }
        erasingDriveID = drive.id
        defer { erasingDriveID = nil }
        try await performErase(drive, newName: newName)
    }

    private func performErase(_ drive: Drive, newName: String) async throws {
        await bootstrapTask?.value
        await reloadRelocations()
        // Every volume of the drive's physical disk goes with the erase.
        let volumes = Set(drives.filter { $0.physicalDiskBsdName == drive.physicalDiskBsdName }.map(\.volumeUUID))
            .union([drive.volumeUUID])
        let relocationCount = relocations.filter { volumes.contains($0.driveVolumeUUID) }.count
        try await services.driveEraser.erase(
            drive, newName: newName, relocationCount: relocationCount, isInternal: false, isStartup: false)
        await reloadDrives()
        refreshDiskStatus()
    }

    func eject(_ drive: Drive) async throws(EjectError) {
        if isErasing(drive) { throw .failed(String(localized: "The drive is being erased.")) }
        if isRelocating(on: drive) { throw .failed(String(localized: "Headroom is working on a folder on this drive.")) }
        await bootstrapTask?.value
        try await services.driveEraser.eject(drive)
        await reloadDrives()
        refreshDiskStatus()
    }

    // MARK: Disk status

    func refreshDiskStatus() {
        let space = services.volumeSpace
        let home = services.home
        guard let free = space.freeBytes(at: home), let total = space.totalBytes(at: home) else { return }
        let status = DiskStatus(freeBytes: free, totalBytes: total)
        if internalDisk != status { internalDisk = status }
    }

    func startTimers() {
        guard timerTask == nil else { return }
        timerTask = Task { [weak self] in
            var minutes = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                if Task.isCancelled { return }
                self?.refreshDiskStatus()
                minutes += 1
                // Relocation health every 300 seconds.
                if minutes % 5 == 0 { await self?.runHealthCheck() }
            }
        }
    }

    // MARK: Relocation

    /// Relocations waiting for Delete backup or Undo.
    var backupsAwaitingCount: Int { relocations.filter { $0.state == .awaitingConfirmation }.count }

    /// Relocations in Drive missing, Destination missing or Broken.
    var relocationWarnings: [Relocation] { relocations.filter { $0.state.isWarning } }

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

    private func recoverInterruptedOperation() async {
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
