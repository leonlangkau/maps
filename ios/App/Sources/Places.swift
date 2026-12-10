import CoreLocation
import Foundation
import MapKit
import RadarKit

/// Somewhere to drive to.
struct Place: Codable, Hashable, Identifiable {
    var name: String
    var subtitle: String?
    var lat: Double
    var lon: Double

    var id: String { String(format: "%.5f,%.5f|", lat, lon) + name }
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }
    var point: RoutePoint { RoutePoint(lat: lat, lon: lon) }

    /// Within a stone's throw: the same place for recents and favourites.
    func isNear(_ other: Place) -> Bool {
        Geo.distanceM(lat, lon, other.lat, other.lon) < 60
    }

    init(name: String, subtitle: String? = nil, lat: Double, lon: Double) {
        self.name = name
        self.subtitle = subtitle
        self.lat = lat
        self.lon = lon
    }

    init(station: FuelStation) {
        let brand = station.brand ?? ""
        let name = brand.isEmpty || station.name.localizedCaseInsensitiveContains(brand)
            ? station.name
            : "\(brand) \(station.name)"
        self.init(name: name, subtitle: station.address, lat: station.lat, lon: station.lon)
    }

    init(item: MKMapItem, fallbackName: String, subtitle: String?) {
        let coordinate = item.placemark.coordinate
        self.init(
            name: item.name ?? fallbackName,
            subtitle: subtitle ?? item.placemark.title,
            lat: coordinate.latitude,
            lon: coordinate.longitude
        )
    }
}

/// Recent destinations and saved places, kept on the phone.
struct PlaceBook: Codable, Equatable {
    var recents: [Place] = []
    var saved: [Place] = []

    private static let key = "au.radar.places"
    private static let maxRecents = 12

    mutating func noteVisit(_ place: Place) {
        recents.removeAll { $0.isNear(place) }
        recents.insert(place, at: 0)
        if recents.count > Self.maxRecents {
            recents.removeLast(recents.count - Self.maxRecents)
        }
    }

    func isSaved(_ place: Place) -> Bool {
        saved.contains { $0.isNear(place) }
    }

    mutating func toggleSaved(_ place: Place) {
        if isSaved(place) {
            saved.removeAll { $0.isNear(place) }
        } else {
            saved.append(place)
        }
    }

    mutating func removeRecent(_ place: Place) {
        recents.removeAll { $0.id == place.id }
    }

    static func load() -> PlaceBook {
        guard let data = UserDefaults.standard.data(forKey: key),
              let book = try? JSONDecoder().decode(PlaceBook.self, from: data)
        else { return PlaceBook() }
        return book
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        UserDefaults.standard.set(data, forKey: Self.key)
    }
}
