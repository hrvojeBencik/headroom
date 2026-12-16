import Foundation
import HeadroomKit

enum AppsScanState: Equatable {
    case idle
    case scanning(done: Int, total: Int)
    case done
}

/// How the last "Move to Trash" of an app ended, shown above the apps list.
struct AppUninstallResult: Equatable, Identifiable {
    let id = UUID()
    let appName: String
    let run: CleanRun

    var appRemoved: Bool { run.items.first?.result == .removed }
    /// Items that were not moved, with why.
    var problems: [CleanRunItem] { run.items.filter { $0.result != .removed } }
}

extension AppModel {
    var isScanningApps: Bool { if case .scanning = appsScanState { true } else { false } }

    /// Lists and measures every app again. A running scan is replaced.
    func scanApps() {
        appsScanTask?.cancel()
        appsScanState = .scanning(done: 0, total: 0)
        let inventory = services.appInventory
        let progress: @Sendable (Int, Int) -> Void = { [weak self] done, total in
            Task { @MainActor [weak self] in
                guard let self, case .scanning = self.appsScanState else { return }
                self.appsScanState = .scanning(done: done, total: total)
            }
        }
        appsScanTask = Task { [weak self] in
            let apps = await inventory.scan(progress: progress)
            guard !Task.isCancelled, let self else { return }
            self.installedApps = apps
            self.appsScanState = .done
        }
    }

    func cancelAppsScan() {
        appsScanTask?.cancel()
        appsScanTask = nil
        appsScanState = installedApps.isEmpty ? .idle : .done
    }

    /// The app, if it is running now.
    func runningApp(for app: InstalledApp) -> RunningApp? {
        services.appUninstaller.running(app)
    }

    /// Moves the app and the chosen data items to the Trash, records the run in History, and updates the list.
    func uninstallApp(_ app: InstalledApp, data: [AppDataItem]) {
        guard uninstallingAppID == nil else { return }
        uninstallingAppID = app.id
        lastUninstall = nil
        let uninstaller = services.appUninstaller
        Task { [weak self] in
            let run = await uninstaller.uninstall(app, data: data)
            guard let self else { return }
            do {
                try await self.services.historyStore.append(run)
            } catch {
                Log.app.error("History append failed: \(error.localizedDescription, privacy: .public)")
            }
            await self.reloadHistory()
            let removed = Set(run.items.filter { $0.result == .removed }.map(\.path))
            if removed.contains(app.bundleURL.path(percentEncoded: false)) {
                self.installedApps.removeAll { $0.id == app.id }
            }
            self.lastUninstall = AppUninstallResult(appName: app.name, run: run)
            self.uninstallingAppID = nil
            self.refreshDiskStatus()
        }
    }
}
