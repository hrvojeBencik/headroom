import Foundation
import HeadroomKit

/// The service instances the app runs on. Services that run commands depend on the `ShellEnvironment`, so the
/// whole set is built again once the real login `PATH` is known.
struct AppServices {
    let home: URL
    let environment: ShellEnvironment
    let catalog: RuleCatalog
    let settingsStore: SettingsStore
    let historyStore: HistoryStore
    let scanService: ScanService
    let cleaner: Cleaner
    let trashEmptier: TrashEmptier
    let volumeSpace: any VolumeSpaceReading
    let runner: any ProcessRunning
    let driveMonitor: any DriveMonitoring
    let driveEraser: DriveEraser

    /// Built with the fallback `PATH` merge, so the app can start before the login shell has been asked.
    static func live() -> AppServices {
        let home = HomePaths.current.home
        return live(environment: .merged(loginPath: nil, home: home))
    }

    static func live(environment: ShellEnvironment, home: URL = HomePaths.current.home) -> AppServices {
        let paths = HomePaths(home: home)
        let catalog: RuleCatalog
        do {
            catalog = try RuleCatalog.bundled()
        } catch {
            Log.app.error("Bundled rule catalog failed to load: \(error.localizedDescription, privacy: .public)")
            catalog = emptyCatalog()
        }
        let sizes = SizeCalculator()
        let volumes = SystemVolumeResolver()
        let runner = ProcessRunner(environment: environment)
        let space = SystemVolumeSpace()
        let scanService = ScanService(
            catalog: catalog,
            fileScanner: FileRuleScanner(paths: paths, sizes: sizes, volumes: volumes),
            commandSizer: CommandRuleSizer(runner: runner, environment: environment, sizes: sizes, paths: paths),
            artifactFinderFactory: { staleDays in
                ProjectArtifactFinder(sizes: sizes, volumes: volumes, staleDays: staleDays, now: { Date() }, home: home)
            })
        let cleaner = Cleaner(
            catalog: catalog, paths: paths, remover: FileManagerRemover(), runner: runner,
            apps: WorkspaceRunningAppCheck(), space: space)
        return AppServices(
            home: home, environment: environment, catalog: catalog,
            settingsStore: SettingsStore(defaults: .standard),
            historyStore: HistoryStore(
                fileURL: AppDirectories.applicationSupport(home: home).appending(path: "history.jsonl")),
            scanService: scanService, cleaner: cleaner, trashEmptier: TrashEmptier(runner: runner),
            volumeSpace: space, runner: runner, driveMonitor: DriveMonitor(runner: runner),
            driveEraser: DriveEraser(runner: runner))
    }

    private static func emptyCatalog() -> RuleCatalog {
        // The literal is valid JSON, so this cannot fail.
        try! RuleCatalog(data: Data(#"{"rules":[]}"#.utf8))
    }
}
