import Foundation
import RadarKit

/// Where the Radar AU server lives.
///
/// The app token is a shared secret for a handful of known users, not an
/// authentication system. It keeps the endpoint from being trivially scraped;
/// it is not a defence against anyone who has the app.
struct BackendConfig: Codable, Equatable {
    var baseUrl: String
    var appToken: String

    var trimmedUrl: String {
        var url = baseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        while url.hasSuffix("/") { url.removeLast() }
        return url
    }

    var trimmedToken: String {
        appToken.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// True when there is a real server to talk to, not a placeholder.
    var isUsable: Bool {
        guard let url = URL(string: trimmedUrl),
              let scheme = url.scheme, scheme == "https" || scheme == "http",
              url.host != nil
        else { return false }
        let placeholder = trimmedUrl.contains("example.workers.dev")
            || trimmedUrl.contains("YOUR-SUBDOMAIN")
        return !placeholder && !trimmedToken.isEmpty
    }
}

enum Backend {
    private static let key = "au.radar.backend"

    /// What the build baked in from Config.xcconfig and Local.xcconfig, with
    /// the environment as a fallback for a quick run from Xcode.
    static var bundled: BackendConfig {
        BackendConfig(
            baseUrl: plist("RadarBaseUrl") ?? env("RADAR_BASE_URL") ?? "",
            appToken: plist("RadarAppToken") ?? env("RADAR_APP_TOKEN") ?? ""
        )
    }

    /// The server typed into Settings wins over the one built in.
    static func load() -> BackendConfig {
        if let data = UserDefaults.standard.data(forKey: key),
           let saved = try? JSONDecoder().decode(BackendConfig.self, from: data) {
            return saved
        }
        return bundled
    }

    static func save(_ config: BackendConfig) {
        if config == bundled {
            UserDefaults.standard.removeObject(forKey: key)
        } else if let data = try? JSONEncoder().encode(config) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    static func api(_ config: BackendConfig) -> RadarApi? {
        guard config.isUsable else { return nil }
        return RadarApi(baseUrl: config.trimmedUrl, appToken: config.trimmedToken, deviceId: deviceId)
    }

    /// A random id minted on first launch. It is not tied to the device, the
    /// person or anything Apple assigns, and it disappears with the app.
    static var deviceId: String {
        let key = "au.radar.deviceId"
        if let existing = UserDefaults.standard.string(forKey: key) { return existing }
        let fresh = UUID().uuidString
        UserDefaults.standard.set(fresh, forKey: key)
        return fresh
    }

    /// An unset xcconfig variable arrives as an empty string, which is not a
    /// configured value.
    private static func plist(_ key: String) -> String? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String,
              !value.trimmingCharacters(in: .whitespaces).isEmpty,
              !value.hasPrefix("$(")
        else { return nil }
        return value
    }

    private static func env(_ key: String) -> String? {
        guard let value = ProcessInfo.processInfo.environment[key], !value.isEmpty else { return nil }
        return value
    }
}
