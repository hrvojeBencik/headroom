import Foundation
import ServiceManagement
import HeadroomKit

/// Settings, onboarding and the login item.
extension AppModel {
    // MARK: Login item

    /// Registers or unregisters Headroom as a login item. On failure the setting keeps its old value (so the
    /// toggle reverts) and `loginItemError` says why.
    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginItemError = nil
        } catch {
            loginItemError = error.localizedDescription
        }
        settings.launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    /// The system is the source of truth: the user can switch the login item off in System Settings.
    func syncLoginItem() {
        let enabled = SMAppService.mainApp.status == .enabled
        if settings.launchAtLogin != enabled { settings.launchAtLogin = enabled }
    }

    // MARK: Onboarding

    func completeOnboarding() {
        settings.onboardingDone = true
        services.settingsStore.save(settings)
    }

    // MARK: Project roots

    /// Adds a folder as a project root. Returns a message when the folder is refused: the home folder itself and
    /// folders the path guard protects (Documents, Library …). A folder already in the list is ignored.
    func addProjectRoot(_ url: URL) -> String? {
        let paths = HomePaths(home: services.home)
        guard let resolved = try? PathGuard.resolve(url), let home = try? PathGuard.resolve(services.home) else {
            return String(localized: "Headroom cannot read this folder.")
        }
        let refused = String(localized: "\(displayPath(url.path(percentEncoded: false))) cannot be a project folder. Choose a folder inside your home folder that is not your home folder itself or a folder macOS protects, such as Documents or Library.")
        if Self.comparable(resolved) == Self.comparable(home) { return refused }
        do {
            try currentGuard().check(url, for: .rename, within: nil)
        } catch {
            switch error {
            case .protectedPath, .gitFolder: return refused
            default: break
            }
        }
        let known = settings.projectRoots.compactMap { root in
            (try? PathGuard.resolve(paths.expand(root))).map(Self.comparable)
        }
        if known.contains(Self.comparable(resolved)) { return nil }
        settings.projectRoots.append(displayPath(url.path(percentEncoded: false)))
        return nil
    }

    func removeProjectRoot(_ root: String) {
        settings.projectRoots.removeAll { $0 == root }
    }

    private static func comparable(_ url: URL) -> String {
        url.path(percentEncoded: false).precomposedStringWithCanonicalMapping.lowercased()
    }

    // MARK: History

    /// Deletes the clean history file (Headroom's own data) and reloads the list. Returns false on failure.
    func deleteHistory() async -> Bool {
        do {
            try await services.historyStore.deleteAll()
        } catch {
            Log.app.error("History delete failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
        await reloadHistory()
        return true
    }
}
