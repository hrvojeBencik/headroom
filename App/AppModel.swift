import Foundation
import Observation
import HeadroomKit

enum SidebarItem: String, CaseIterable, Identifiable {
    case overview, clean, drives, history, apps

    var id: String { rawValue }

    var title: LocalizedStringResource {
        switch self {
        case .overview: "Overview"
        case .clean: "Clean"
        case .drives: "Drives"
        case .history: "History"
        case .apps: "Apps"
        }
    }

    var symbol: String {
        switch self {
        case .overview: "gauge.with.dots.needle.33percent"
        case .clean: "sparkles"
        case .drives: "externaldrive"
        case .history: "clock.arrow.circlepath"
        case .apps: "square.grid.2x2"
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

/// Another erase is already running.
struct EraseInProgress: Error, LocalizedError {
    var errorDescription: String? { String(localized: "Another erase is already running.") }
}

@MainActor @Observable
final class AppModel {
    var selection: SidebarItem = .overview
    var settings: AppSettings {
        didSet {
            services.settingsStore.save(settings)
            // A new threshold starts a fresh policy, armed again, once the value has settled (a Stepper changes
            // it step by step), and is checked right away.
            if settings.lowSpaceThresholdGB != oldValue.lowSpaceThresholdGB {
                thresholdTask?.cancel()
                thresholdTask = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(1500))
                    guard !Task.isCancelled, let self else { return }
                    self.lowSpacePolicy = LowSpaceAlertPolicy(thresholdGB: self.settings.lowSpaceThresholdGB)
                    self.refreshDiskStatus()
                }
            }
        }
    }
    var internalDisk: DiskStatus?
    /// The startup volume's name, read once in `init`.
    var internalDiskName = "Macintosh HD"
    var findings: [Finding] = []
    var scanState: ScanState = .idle
    var cleanState: CleanState = .idle
    var isCleaning: Bool { if case .running = cleanState { true } else { false } }
    var heldApps: [RunningApp] = []
    var heldCount = 0
    /// A notification click asked for the main window before the menu bar label could open it (cold launch).
    var pendingOpenMainWindow = false
    /// Same for the onboarding window, set at launch while onboarding is not done.
    var pendingOpenOnboarding = false
    /// Why the last login item change failed, shown next to the toggle.
    var loginItemError: String?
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

    // Apps
    var installedApps: [InstalledApp] = []
    var appsScanState: AppsScanState = .idle
    /// The app being moved to the Trash; only one runs at a time.
    var uninstallingAppID: InstalledApp.ID?
    var lastUninstall: AppUninstallResult?

    @ObservationIgnored var services: AppServices
    @ObservationIgnored private var lowSpacePolicy: LowSpaceAlertPolicy
    @ObservationIgnored private var thresholdTask: Task<Void, Never>?
    /// Volume UUIDs the user ejected from Headroom: their unmount posts no "disconnected" notification.
    @ObservationIgnored private var ejectedByUser: Set<String> = []
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var cleanTask: Task<Void, Never>?
    @ObservationIgnored private var timerTask: Task<Void, Never>?
    @ObservationIgnored private var driveTask: Task<Void, Never>?
    @ObservationIgnored private var heldIDs: [Finding.ID] = []
    @ObservationIgnored private var didBootstrap = false
    @ObservationIgnored private var didStart = false
    @ObservationIgnored var bootstrapTask: Task<Void, Never>?
    @ObservationIgnored private var activeCleaner: Cleaner?
    @ObservationIgnored private var rulesCache: [String: Rule]?
    @ObservationIgnored var startupTask: Task<Void, Never>?
    @ObservationIgnored var healthTask: Task<Void, Never>?
    @ObservationIgnored var operationTask: Task<Void, Never>?
    @ObservationIgnored var appsScanTask: Task<Void, Never>?
    /// A health check was asked for while one ran: it runs once more right after.
    @ObservationIgnored var healthRerunRequested = false

    init(services: AppServices) {
        self.services = services
        let settings = services.settingsStore.load(home: services.home)
        self.settings = settings
        self.lowSpacePolicy = LowSpaceAlertPolicy(thresholdGB: settings.lowSpaceThresholdGB)
        // Read before the first disk check, so a low space notification at launch names the disk.
        if let name = try? URL(filePath: "/").resourceValues(forKeys: [.volumeLocalizedNameKey]).volumeLocalizedName {
            internalDiskName = name
        }
        refreshDiskStatus()
    }

    /// Runs `bootstrap()` then `startTimers()`, once. Called at launch.
    func start() {
        guard !didStart else { return }
        didStart = true
        syncLoginItem()
        // `--onboarding` shows the welcome window again, for manual testing.
        if !settings.onboardingDone || CommandLine.arguments.contains("--onboarding") {
            pendingOpenOnboarding = true
        }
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
        resetHeld()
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

    /// Drops the scan's findings and stops a running scan. Called after every relocation operation.
    func discardScanResults() {
        guard !isCleaning else { return }
        cancelScan()
        findings = []
        itemStates = [:]
        resetHeld()
    }

    /// Forgets the last run's held findings, so no banner or retry refers to findings of an older scan.
    private func resetHeld() {
        heldApps = []
        heldIDs = []
        heldCount = 0
        deleteNotice = false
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

    /// Quit was confirmed while work runs: stops a clean after its current item and a stoppable relocation step, then
    /// waits until both tasks have ended, including the kit's rollback of a stopped move, for at most `limit`.
    /// A step that cannot be stopped is left to finish within that time; launch recovery handles anything later.
    func stopForQuit(limit: Duration = .seconds(90)) async {
        if isCleaning { stopClean() }
        if isRelocationBusy { stopRelocationOperation() }
        let tasks = [cleanTask, operationTask, startupTask].compactMap { $0 }
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for task in tasks { await task.value }
            }
            group.addTask { try? await Task.sleep(for: limit) }
            await group.next()
            group.cancelAll()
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

    private func startClean(only ids: Set<Finding.ID>, confirmedDeletes: Set<Finding.ID>) {
        if case .running = cleanState { return }
        // Clean and relocation never run together.
        guard !isRelocationBusy else { return }
        var selected = findings.filter { ids.contains($0.id) }
        // Unconfirmed permanent deletes are left out here so they never show as waiting; the Cleaner also refuses
        // them (Ruling 11).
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
            let stream = await cleaner.run(selected, guard: pathGuard, confirmedDeletes: confirmedDeletes)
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
            for await event in events {
                if Task.isCancelled { return }
                // The unplugged drive's name comes from the list as it was before the reload.
                let unplugged = self?.unpluggedDriveName(for: event)
                await self?.reloadDrives()
                if let unplugged { self?.notifyUnplugged(volumeUUID: unplugged.uuid, knownName: unplugged.name) }
                self?.refreshDiskStatus()
                await self?.runHealthCheck()
            }
        }
    }

    private func unpluggedDriveName(for event: DriveEvent) -> (uuid: String, name: String?)? {
        guard case .unmounted(let uuid) = event else { return nil }
        if ejectedByUser.remove(uuid) != nil { return nil }
        return (uuid, drives.first { $0.volumeUUID == uuid }?.name)
    }

    /// Posts the unplug notification when the drive holds relocated folders.
    private func notifyUnplugged(volumeUUID: String, knownName: String?) {
        let affected = relocations.filter { $0.driveVolumeUUID == volumeUUID }
        guard let first = affected.first else { return }
        let name = knownName ?? first.driveName
        let count = affected.count
        let body = count == 1
            ? String(localized: "1 relocated folder is unavailable until you reconnect it.")
            : String(localized: "\(count) relocated folders are unavailable until you reconnect it.")
        Notifications.shared.post(title: String(localized: "\(name) disconnected"), body: body, target: .drives)
    }

    func reloadDrives() async {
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
        // Every volume of the drive's physical disk goes with the erase, mounted or not (Ruling 23):
        // the eraser reads their UUIDs from diskutil and refuses if any relocation lives there.
        try await services.driveEraser.erase(
            drive, newName: newName, relocationVolumeUUIDs: relocations.map(\.driveVolumeUUID),
            isInternal: false, isStartup: false)
        await reloadDrives()
        refreshDiskStatus()
    }

    func eject(_ drive: Drive) async throws(EjectError) {
        if isErasing(drive) { throw .failed(String(localized: "The drive is being erased.")) }
        if isRelocating(on: drive) { throw .failed(String(localized: "Headroom is working on a folder on this drive.")) }
        await bootstrapTask?.value
        ejectedByUser.insert(drive.volumeUUID)
        do {
            try await services.driveEraser.eject(drive)
        } catch {
            ejectedByUser.remove(drive.volumeUUID)
            throw error
        }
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
        if lowSpacePolicy.shouldAlert(freeBytes: free) {
            let left = free.formatted(.byteCount(style: .file))
            Notifications.shared.post(
                title: String(localized: "Your disk is almost full"),
                body: String(localized: "\(left) left on \(internalDiskName)."), target: .overview)
        }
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
}
