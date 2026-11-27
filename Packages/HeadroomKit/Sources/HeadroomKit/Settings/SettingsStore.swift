import Foundation

/// Keeps `AppSettings` as JSON data in UserDefaults under the key "settings".
public final class SettingsStore: @unchecked Sendable {
    private static let key = "settings"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults) { self.defaults = defaults }

    public func load(home: URL) -> AppSettings {
        guard let data = defaults.data(forKey: Self.key) else { return AppSettings.defaults(home: home) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let settings = try? decoder.decode(AppSettings.self, from: data) else { return AppSettings.defaults(home: home) }
        return settings.clamped()
    }

    public func save(_ s: AppSettings) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(s) else { return }
        defaults.set(data, forKey: Self.key)
    }
}
