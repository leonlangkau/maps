import Foundation
import RadarKit
import SwiftUI

enum Appearance: String, Codable, CaseIterable, Identifiable {
    case dark, light, system

    var id: String { rawValue }

    var label: String {
        switch self {
        case .dark: return "Dark"
        case .light: return "Light"
        case .system: return "Match iPhone"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .dark: return .dark
        case .light: return .light
        case .system: return nil
        }
    }
}

enum MapKind: String, Codable, CaseIterable, Identifiable {
    case standard, hybrid

    var id: String { rawValue }

    var label: String {
        switch self {
        case .standard: return "Map"
        case .hybrid: return "Satellite"
        }
    }
}

/// How the app looks and talks. Alert and fuel preferences live in RadarKit's
/// own types, because Android shares their shape.
struct AppPreferences: Codable, Equatable {
    var appearance: Appearance = .dark
    var mapKind: MapKind = .standard
    var showsTraffic = true
    /// Tilt the map and turn it with the car, rather than north-up and flat.
    var drivingView3D = true
    var keepScreenOn = true
    /// Spoken turn-by-turn. Camera and hazard warnings have their own switch.
    var voiceGuidance = true
    var voiceVolume = 1.0
    var showCamerasOnMap = true

    init() {}

    /// Missing fields keep their defaults, so a new preference in a later
    /// version never resets the ones already chosen.
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func take<T: Decodable>(_ key: CodingKeys, _ type: T.Type) -> T? {
            (try? c.decodeIfPresent(type, forKey: key)) ?? nil
        }
        appearance = take(.appearance, Appearance.self) ?? appearance
        mapKind = take(.mapKind, MapKind.self) ?? mapKind
        showsTraffic = take(.showsTraffic, Bool.self) ?? showsTraffic
        drivingView3D = take(.drivingView3D, Bool.self) ?? drivingView3D
        keepScreenOn = take(.keepScreenOn, Bool.self) ?? keepScreenOn
        voiceGuidance = take(.voiceGuidance, Bool.self) ?? voiceGuidance
        voiceVolume = take(.voiceVolume, Double.self) ?? voiceVolume
        showCamerasOnMap = take(.showCamerasOnMap, Bool.self) ?? showCamerasOnMap
    }
}

/// Everything the driver chose, kept in UserDefaults as one JSON blob per
/// area so a bad blob in one cannot reset the others.
enum PreferenceStore {
    private static let alertsKey = "au.radar.alertSettings"
    private static let fuelKey = "au.radar.fuelSettings"
    private static let appKey = "au.radar.appPreferences"
    private static let onboardedKey = "au.radar.onboarded"

    static func loadAlerts() -> AlertSettings {
        guard let data = UserDefaults.standard.data(forKey: alertsKey),
              let saved = try? JSONDecoder().decode(AlertSettings.self, from: data)
        else { return AlertSettings() }
        // Fill in kinds added since the blob was written, so a new feed type is
        // never silently unconfigured.
        var merged = saved
        merged.kinds = AlertSettings.defaultKinds.merging(saved.kinds) { _, mine in mine }
        return merged
    }

    static func saveAlerts(_ settings: AlertSettings) {
        save(settings, key: alertsKey)
    }

    static func loadFuel() -> FuelSettings {
        load(FuelSettings.self, key: fuelKey) ?? FuelSettings()
    }

    static func saveFuel(_ settings: FuelSettings) {
        save(settings, key: fuelKey)
    }

    static func loadApp() -> AppPreferences {
        load(AppPreferences.self, key: appKey) ?? AppPreferences()
    }

    static func saveApp(_ prefs: AppPreferences) {
        save(prefs, key: appKey)
    }

    static var hasOnboarded: Bool {
        get { UserDefaults.standard.bool(forKey: onboardedKey) }
        set { UserDefaults.standard.set(newValue, forKey: onboardedKey) }
    }

    private static func load<T: Decodable>(_ type: T.Type, key: String) -> T? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static func save<T: Encodable>(_ value: T, key: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}
