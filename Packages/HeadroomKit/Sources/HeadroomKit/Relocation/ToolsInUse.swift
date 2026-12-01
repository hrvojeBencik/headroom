import Foundation

/// The checks that a target's tools are stopped, shared by Relocate, Undo, Move back and Repair: anything writing into the folder
/// while it is moved or merged would lose those writes.
struct ToolsInUse: Sendable {
    let apps: any RunningAppChecking
    let runner: any ProcessRunning

    /// The target's quit-first apps that are running, its Gradle daemons and its booted simulators, in that order.
    func failures(_ target: RelocationTarget) async -> [RelocationFailure] {
        var failures: [RelocationFailure] = []
        let running = apps.running(among: target.quitFirst)
        if !running.isEmpty { failures.append(.appsRunning(running)) }
        if target.extraPrecondition == .gradleDaemonsStopped, await gradleDaemonsRunning() { failures.append(.gradleDaemonsRunning) }
        if target.extraPrecondition == .simulatorsShutDown, await simulatorsBooted() { failures.append(.simulatorsBooted) }
        return failures
    }

    /// The first failure for the relocation's target, when the target is known.
    func firstFailure(targetId: String) async -> RelocationFailure? {
        guard let target = RelocationTarget.all.first(where: { $0.id == targetId }) else { return nil }
        return await failures(target).first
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
}
