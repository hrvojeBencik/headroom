import Foundation

/// The bundled list of rules, loaded from `rules.json`.
public struct RuleCatalog: Sendable {
    public let rules: [Rule]

    private struct File: Decodable { let rules: [Rule] }

    public init(data: Data) throws {
        rules = try JSONDecoder().decode(File.self, from: data).rules
    }

    public static func bundled() throws -> RuleCatalog {
        guard let url = Bundle.module.url(forResource: "rules", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try RuleCatalog(data: Data(contentsOf: url))
    }

    public func rule(id: String) -> Rule? { rules.first { $0.id == id } }

    /// Human-readable problems with the catalog; empty when it is valid.
    public func validationProblems() -> [String] {
        var problems: [String] = []
        var seen = Set<String>()
        for r in rules {
            if !seen.insert(r.id).inserted { problems.append("\(r.id): duplicate id") }
            switch r.method {
            case .files:
                if (r.locations ?? []).isEmpty { problems.append("\(r.id): files rule has no locations") }
                if r.defaultAction == .run { problems.append("\(r.id): files rule cannot use action run") }
            case .command:
                if (r.command ?? []).isEmpty || (r.sizeCommand ?? []).isEmpty {
                    problems.append("\(r.id): command rule needs command and sizeCommand")
                }
                if r.defaultAction != .run { problems.append("\(r.id): command rule must use action run") }
            }
            for l in r.locations ?? [] where !l.hasPrefix("~/") {
                problems.append("\(r.id): location \(l) does not start with ~/")
            }
            for e in r.excludes ?? [] where !e.hasPrefix("~/") {
                problems.append("\(r.id): exclude \(e) does not start with ~/")
            }
        }
        return problems
    }
}

public enum KnownApps {
    public static let names: [String: String] = [
        "com.apple.dt.Xcode": "Xcode",
        "com.apple.iphonesimulator": "Simulator",
        "com.google.android.studio": "Android Studio",
        "com.microsoft.VSCode": "Visual Studio Code",
    ]
}
