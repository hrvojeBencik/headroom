import Foundation

public enum CommandMeasurement: Sendable, Equatable {
    case notInstalled, toolNotRunning, bytes(Int64, upperBound: Bool), failed(String)
}

/// Measures how much a command rule would free, using only read-only commands.
public struct CommandRuleSizer: Sendable {
    static let sizeTimeout: Duration = .seconds(60)

    private let runner: any ProcessRunning
    private let environment: ShellEnvironment
    private let sizes: SizeCalculator
    private let paths: HomePaths

    public init(runner: any ProcessRunning, environment: ShellEnvironment, sizes: SizeCalculator, paths: HomePaths) {
        self.runner = runner
        self.environment = environment
        self.sizes = sizes
        self.paths = paths
    }

    public func measure(_ rule: Rule) async -> CommandMeasurement {
        guard let tool = rule.command?.first, environment.resolve(tool) != nil else { return .notInstalled }
        guard let sizeCommand = rule.sizeCommand, let executable = sizeCommand.first else {
            return .failed("Unsupported command rule")
        }
        let upperBound: Bool
        switch rule.id {
        case "simulator.unavailable", "packages.go": upperBound = false
        case "packages.pnpm", "packages.homebrew", "docker.prune": upperBound = true
        default: return .failed("Unsupported command rule")
        }

        let result: ProcessResult
        do {
            result = try await runner.run(executable, Array(sizeCommand.dropFirst()), timeout: Self.sizeTimeout)
        } catch {
            return .failed(Self.describe(error))
        }
        if result.exitCode != 0 {
            if rule.id == "docker.prune", result.stderr.contains("Cannot connect to the Docker daemon") {
                return .toolNotRunning
            }
            let message = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return .failed(message.isEmpty ? "Command exited with status \(result.exitCode)" : message)
        }

        switch rule.id {
        case "simulator.unavailable": return await simulatorBytes(result.stdout)
        case "docker.prune": return .bytes(Self.parseDockerReclaimable(result.stdout), upperBound: true)
        default: return await folderBytes(result.stdout, upperBound: upperBound)
        }
    }

    private func simulatorBytes(_ stdout: String) async -> CommandMeasurement {
        let devices = paths.expand("~/Library/Developer/CoreSimulator/Devices")
        var total: Int64 = 0
        for udid in Self.unavailableDeviceIDs(fromSimctlJSON: Data(stdout.utf8)) {
            do {
                total += try await sizes.measure(devices.appending(path: udid, directoryHint: .isDirectory)).allocatedBytes
            } catch MeasureError.missing {
                continue
            } catch {
                return .failed(Self.describe(error))
            }
        }
        return .bytes(total, upperBound: false)
    }

    private func folderBytes(_ stdout: String, upperBound: Bool) async -> CommandMeasurement {
        let path = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return .failed("No path reported") }
        do {
            let m = try await sizes.measure(paths.expand(path))
            return .bytes(m.allocatedBytes, upperBound: upperBound)
        } catch MeasureError.missing {
            return .bytes(0, upperBound: upperBound)
        } catch {
            return .failed(Self.describe(error))
        }
    }

    private static func describe(_ error: Error) -> String {
        switch error {
        case ProcessError.notFound(let name): "\(name) not found"
        case ProcessError.timedOut(let seconds): "Timed out after \(seconds) seconds"
        case ProcessError.launchFailed(let reason): reason
        case MeasureError.unreadable(let path): "Cannot read \(path)"
        case MeasureError.missing(let path): "Missing \(path)"
        default: String(describing: error)
        }
    }

    public static func parseDockerReclaimable(_ jsonLines: String) -> Int64 {
        var total: Int64 = 0
        for line in jsonLines.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty,
                  let object = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8)) as? [String: Any],
                  let text = object["Reclaimable"] as? String,
                  let bytes = parseHumanSize(text) else { continue }
            let (sum, overflow) = total.addingReportingOverflow(bytes)
            total = overflow ? .max : sum
        }
        return total
    }

    /// Parses Docker's decimal sizes ("1.5GB (40%)", "512kB"). Returns nil for anything else, including sizes too
    /// large for `Int64`.
    public static func parseHumanSize(_ s: String) -> Int64? {
        var text = s.trimmingCharacters(in: .whitespaces)
        if text.hasSuffix(")"), let open = text.lastIndex(of: "(") {
            text = String(text[..<open]).trimmingCharacters(in: .whitespaces)
        }
        let units: [(String, Double)] = [
            ("TB", 1e12), ("GB", 1e9), ("MB", 1e6), ("kB", 1e3), ("KB", 1e3), ("B", 1),
        ]
        for (suffix, factor) in units where text.hasSuffix(suffix) {
            let number = text.dropLast(suffix.count).trimmingCharacters(in: .whitespaces)
            guard let value = Double(number), value >= 0, value.isFinite else { return nil }
            return Int64(exactly: (value * factor).rounded())
        }
        return nil
    }

    public static func unavailableDeviceIDs(fromSimctlJSON data: Data) -> [String] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let devices = root["devices"] as? [String: Any] else { return [] }
        return devices.values.flatMap { ($0 as? [[String: Any]]) ?? [] }.compactMap { $0["udid"] as? String }
    }
}
