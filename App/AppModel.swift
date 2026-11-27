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

struct DiskStatus: Equatable {
    var freeBytes: Int64
    var totalBytes: Int64
}

@MainActor @Observable
final class AppModel {
    var selection: SidebarItem = .overview
    var settings: AppSettings
    var internalDisk: DiskStatus?
    var findings: [Finding] = []
    var scanState: ScanState = .idle
    var cleanState: CleanState = .idle
    var heldApps: [RunningApp] = []

    @ObservationIgnored private var services: AppServices
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var cleanTask: Task<Void, Never>?
    @ObservationIgnored private var timerTask: Task<Void, Never>?
    @ObservationIgnored private var heldIDs: [Finding.ID] = []
    @ObservationIgnored private var didBootstrap = false
    @ObservationIgnored private var didStart = false

    init(services: AppServices) {
        self.services = services
        self.settings = services.settingsStore.load(home: services.home)
        refreshDiskStatus()
    }

    /// Runs `bootstrap()` then `startTimers()`, once. Called at launch.
    func start() {
        guard !didStart else { return }
        didStart = true
        Task { [weak self] in
            await self?.bootstrap()
            self?.startTimers()
        }
    }

    /// Loads the login shell's `PATH` once and rebuilds the services that run commands.
    func bootstrap() async {
        guard !didBootstrap else { return }
        didBootstrap = true
        let environment = await ShellEnvironment.load(home: services.home)
        services = .live(environment: environment, home: services.home)
        Log.app.info("Headroom bootstrap finished")
    }

    // MARK: Scan

    func startScan() {
        scanTask?.cancel()
        findings = []
        scanState = .scanning(finishedGroups: [])
        let roots = settings.projectRoots.map { HomePaths(home: services.home).expand($0) }
        let staleDays = settings.staleDays
        let service = services.scanService
        scanTask = Task { [weak self] in
            let stream = await service.scan(projectRoots: roots, staleDays: staleDays)
            for await event in stream {
                if Task.isCancelled { return }
                self?.apply(event)
            }
            if !Task.isCancelled { self?.scanStreamEnded() }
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

    // MARK: Clean

    func clean() { startClean(only: nil) }

    func retryHeld() {
        let ids = Set(heldIDs)
        guard !ids.isEmpty else { return }
        startClean(only: ids)
    }

    func stopClean() {
        let cleaner = services.cleaner
        Task { await cleaner.stop() }
    }

    func emptyTrash() async throws {
        try await services.trashEmptier.emptyTrash()
    }

    func currentGuard() -> PathGuard {
        PathGuard(home: services.home, driveZones: [])
    }

    private func startClean(only ids: Set<Finding.ID>?) {
        if case .running = cleanState { return }
        let selected = ids.map { set in findings.filter { set.contains($0.id) } } ?? findings
        let total = selected.filter { $0.isChecked && $0.status == .ready }.count
        heldApps = []
        heldIDs = []
        cleanState = .running(current: nil, done: 0, total: total)
        let cleaner = services.cleaner
        let pathGuard = currentGuard()
        cleanTask = Task { [weak self] in
            let stream = await cleaner.run(selected, guard: pathGuard)
            var removed = Set<Finding.ID>()
            var done = 0
            for await event in stream {
                guard let self else { return }
                switch event {
                case .itemStarted(let id):
                    self.cleanState = .running(current: id, done: done, total: total)
                case .itemFinished(let id, let item):
                    done += 1
                    if item.result == .removed { removed.insert(id) }
                    self.cleanState = .running(current: nil, done: done, total: total)
                case .held(let heldFindingIDs, let apps):
                    self.heldIDs = heldFindingIDs
                    self.heldApps = apps
                case .finished(let run):
                    await self.finishClean(run, removed: removed)
                }
            }
        }
    }

    private func finishClean(_ run: CleanRun, removed: Set<Finding.ID>) async {
        cleanState = .finished(run)
        let refused = !run.items.isEmpty
            && run.items.allSatisfy { $0.result == .skipped && $0.error == "Another clean is running" }
        guard !refused else { return }
        findings.removeAll { removed.contains($0.id) }
        try? await services.historyStore.append(run)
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
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                if Task.isCancelled { return }
                self?.refreshDiskStatus()
            }
        }
    }
}
