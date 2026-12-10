import Foundation

// Cheapest fuel on the way: the models, the driver's fuel preferences, and the
// hand-off to Waze or Google Maps. The ranking runs on the Worker against the
// route already on screen, so this side is a thin typed wrapper, the same
// shape as android/core/.../Fuel.kt.

public enum FuelType: String, CaseIterable, Codable, Sendable, Identifiable {
    case u91 = "U91", e10 = "E10", p95 = "P95", p98 = "P98"
    case dsl = "DSL", pdsl = "PDSL", lpg = "LPG", e85 = "E85"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .u91: return "91"
        case .e10: return "E10"
        case .p95: return "95"
        case .p98: return "98"
        case .dsl: return "Diesel"
        case .pdsl: return "Prem diesel"
        case .lpg: return "LPG"
        case .e85: return "E85"
        }
    }
}

public enum Amenity: String, CaseIterable, Codable, Sendable, Identifiable {
    case toilets, shop, food, carWash = "car_wash", air, atm, ev

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .toilets: return "Toilets"
        case .shop: return "Shop"
        case .food: return "Food"
        case .carWash: return "Car wash"
        case .air: return "Air"
        case .atm: return "ATM"
        case .ev: return "EV charging"
        }
    }
}

public enum Avoid: String, CaseIterable, Codable, Sendable, Identifiable {
    case tolls, motorways, ferries
    public var id: String { rawValue }
    public var label: String { rawValue.capitalized }
}

public enum NavApp: String, CaseIterable, Codable, Sendable, Identifiable {
    case inApp = "IN_APP", waze = "WAZE", googleMaps = "GOOGLE_MAPS", appleMaps = "APPLE_MAPS"
    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .inApp: return "Radar AU"
        case .waze: return "Waze"
        case .googleMaps: return "Google Maps"
        case .appleMaps: return "Apple Maps"
        }
    }
}

/// Defaults suit a 3.0 flat-six on premium: 98, a 50 litre fill,
/// 10.5 L/100 km, no more than 3 km out of the way.
public struct FuelSettings: Codable, Equatable, Sendable {
    public var fuel: FuelType = .p98
    public var maxDetourKm: Double = 3
    public var fillLitres: Double = 50
    public var litresPer100km: Double = 10.5
    /// Dollars an hour of detour is worth. 0 counts only the fuel burnt getting there.
    public var valuePerHour: Double = 0
    public var brands: [String] = []
    public var excludeBrands: [String] = []
    public var openNow = true
    public var amenities: [Amenity] = []
    /// Victoria's prices are already 24 h behind, so not tighter than 48.
    public var maxAgeHours: Double? = 72
    public var avoid: [Avoid] = []
    public var navApp: NavApp = .waze

    public init() {}

    /// Missing or unreadable fields keep their defaults, so adding a setting
    /// in a later version never throws away the ones a driver already chose.
    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func take<T: Decodable>(_ key: CodingKeys, _ type: T.Type) -> T? {
            (try? c.decodeIfPresent(type, forKey: key)) ?? nil
        }
        fuel = take(.fuel, FuelType.self) ?? fuel
        maxDetourKm = take(.maxDetourKm, Double.self) ?? maxDetourKm
        fillLitres = take(.fillLitres, Double.self) ?? fillLitres
        litresPer100km = take(.litresPer100km, Double.self) ?? litresPer100km
        valuePerHour = take(.valuePerHour, Double.self) ?? valuePerHour
        brands = take(.brands, [String].self) ?? brands
        excludeBrands = take(.excludeBrands, [String].self) ?? excludeBrands
        openNow = take(.openNow, Bool.self) ?? openNow
        amenities = take(.amenities, [Amenity].self) ?? amenities
        maxAgeHours = take(.maxAgeHours, Double.self) ?? maxAgeHours
        avoid = take(.avoid, [Avoid].self) ?? avoid
        navApp = take(.navApp, NavApp.self) ?? navApp
    }
}

public struct FuelStation: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let brand: String?
    public let address: String?
    public let state: String
    public let lat: Double
    public let lon: Double
    public let fuel: String
    /// Cents per litre.
    public let price: Double
    public let available: Bool?
    public let priceUpdatedAt: Int64
    /// nil when the hours are not known.
    public let open: Bool?
    public let hours: String?
    public let amenities: [String]?
    public let offRouteM: Double?
    public let alongKm: Double?
    public let detourKm: Double?
    public let detourMin: Double?
    /// Dollars for the fill plus the detour.
    public let stopCost: Double?
    /// Dollars saved against the typical price along the route, after the detour.
    public let savings: Double?
}

public struct FuelResult: Codable, Sendable {
    public let fuel: String
    public let fuelLabel: String?
    public let medianPrice: Double?
    public let considered: Int?
    public let stations: [FuelStation]
    public let notes: [String]?
    public let attribution: [String]?
    public let geometry: String?
}

public struct FuelBrand: Codable, Identifiable, Sendable {
    public var id: String { brand }
    public let brand: String
    public let stations: Int
}

/// The body of POST /v1/fuel/route.
public struct FuelRouteRequest: Encodable, Sendable {
    public var geometry: String?
    public var avoid: [String]
    public var fuel: String
    public var maxDetourKm: Double
    public var fillLitres: Double
    public var litresPer100km: Double
    public var valuePerHour: Double
    public var withinKm: Double?
    public var brands: [String]
    public var excludeBrands: [String]
    public var openNow: Bool
    public var amenities: [String]
    public var maxAgeHours: Double?
    public var limit = 15

    public init(settings s: FuelSettings, geometry: String?, withinKm: Double? = nil) {
        self.geometry = geometry
        avoid = s.avoid.map(\.rawValue)
        fuel = s.fuel.rawValue
        maxDetourKm = s.maxDetourKm
        fillLitres = s.fillLitres
        litresPer100km = s.litresPer100km
        valuePerHour = s.valuePerHour
        self.withinKm = withinKm
        brands = s.brands
        excludeBrands = s.excludeBrands
        openNow = s.openNow
        amenities = s.amenities.map(\.rawValue)
        maxAgeHours = s.maxAgeHours
    }
}

/// Deep links into the big navigation apps.
///
/// Waze takes one destination and nothing else, so a fuel stop goes to Waze as
/// the destination; the driver carries on from the servo. Google Maps takes
/// the real destination with the servo as a waypoint, so the trip keeps its
/// shape. Both are https universal links: they open the app when it is
/// installed and the website when it is not, with no Info.plist changes.
public enum NavHandoff {
    private static func fmt(_ v: Double) -> String { String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), v) }

    public static func waze(lat: Double, lon: Double) -> URL {
        URL(string: "https://waze.com/ul?ll=\(fmt(lat)),\(fmt(lon))&navigate=yes")!
    }

    /// Apple Maps takes one destination, like Waze.
    public static func appleMaps(lat: Double, lon: Double) -> URL {
        URL(string: "https://maps.apple.com/?daddr=\(fmt(lat)),\(fmt(lon))&dirflg=d")!
    }

    public static func googleMaps(
        stopLat: Double, stopLon: Double,
        destination: (lat: Double, lon: Double)?
    ) -> URL {
        let base = "https://www.google.com/maps/dir/?api=1&travelmode=driving&dir_action=navigate"
        if let destination {
            return URL(string:
                "\(base)&destination=\(fmt(destination.lat)),\(fmt(destination.lon))" +
                "&waypoints=\(fmt(stopLat)),\(fmt(stopLon))"
            )!
        }
        return URL(string: "\(base)&destination=\(fmt(stopLat)),\(fmt(stopLon))")!
    }
}

public enum FuelFormat {
    private static let posix = Locale(identifier: "en_US_POSIX")

    public static func price(_ cents: Double) -> String { String(format: "%.1f", locale: posix, cents) }

    public static func savings(_ dollars: Double) -> String {
        if dollars >= 0.5 { return String(format: "Saves $%.2f", locale: posix, dollars) }
        if dollars <= -0.5 { return String(format: "$%.2f dearer", locale: posix, -dollars) }
        return "About average"
    }

    public static func detour(_ s: FuelStation) -> String {
        let km = s.detourKm ?? 0
        if km <= 0 { return "On route" }
        return String(format: "+%.1f km, %d min", locale: posix, km, max(1, Int(s.detourMin ?? 1)))
    }

    public static func age(updatedAtMs: Int64, nowMs: Int64) -> String {
        let hours = max(0, (nowMs - updatedAtMs) / 3_600_000)
        switch hours {
        case ..<1: return "just now"
        case ..<24: return "\(hours) h ago"
        case ..<48: return "yesterday"
        default: return "\(hours / 24) days ago"
        }
    }
}

extension Polyline {
    /// The inverse of `decode`: how the fuel search sends the route still ahead.
    public static func encode(_ points: [RoutePoint], precision: Int = 6) -> String {
        let factor = pow(10.0, Double(precision))
        var out = String.UnicodeScalarView()
        var prevLat = 0
        var prevLon = 0
        func write(_ delta: Int) {
            var v = delta < 0 ? ~(delta << 1) : delta << 1
            while v >= 0x20 {
                out.append(Unicode.Scalar(UInt8((0x20 | (v & 0x1f)) + 63)))
                v >>= 5
            }
            out.append(Unicode.Scalar(UInt8(v + 63)))
        }
        for p in points {
            let lat = Int((p.lat * factor).rounded())
            let lon = Int((p.lon * factor).rounded())
            write(lat - prevLat)
            write(lon - prevLon)
            prevLat = lat
            prevLon = lon
        }
        return String(out)
    }
}
