import CoreLocation
import Foundation
import MapKit
import Observation

/// Takes MKLocalSearchCompleter's delegate calls so the search model can stay
/// on the main actor.
private final class CompleterProxy: NSObject, MKLocalSearchCompleterDelegate {
    var onResults: (([MKLocalSearchCompletion]) -> Void)?
    var onError: (() -> Void)?

    func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        onResults?(completer.results)
    }

    func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        onError?()
    }
}

/// One row in the search results.
struct SearchSuggestion: Identifiable, Hashable {
    let id: Int
    let title: String
    let subtitle: String
    fileprivate let completion: MKLocalSearchCompletion
}

/// Address and place search, as you type, from Apple.
@MainActor
@Observable
final class PlaceSearch {
    private(set) var query = ""
    private(set) var suggestions: [SearchSuggestion] = []
    private(set) var categoryTitle: String?
    private(set) var categoryResults: [Place] = []
    private(set) var isBusy = false
    private(set) var failed = false

    private let completer = MKLocalSearchCompleter()
    private let proxy = CompleterProxy()
    @ObservationIgnored private var near: CLLocationCoordinate2D?

    init() {
        completer.resultTypes = [.address, .pointOfInterest]
        completer.delegate = proxy
        proxy.onResults = { [weak self] results in
            Task { @MainActor in self?.apply(results) }
        }
        proxy.onError = { [weak self] in
            Task { @MainActor in
                self?.failed = true
                self?.isBusy = false
            }
        }
    }

    /// Bias results towards where the car is.
    func setNear(_ coordinate: CLLocationCoordinate2D?) {
        near = coordinate
        guard let coordinate else { return }
        completer.region = MKCoordinateRegion(
            center: coordinate, latitudinalMeters: 100_000, longitudinalMeters: 100_000
        )
    }

    func update(query text: String) {
        query = text
        categoryTitle = nil
        categoryResults = []
        failed = false
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            completer.cancel()
            suggestions = []
            isBusy = false
        } else {
            isBusy = true
            completer.queryFragment = trimmed
        }
    }

    func clear() {
        update(query: "")
    }

    private func apply(_ results: [MKLocalSearchCompletion]) {
        isBusy = false
        suggestions = results.prefix(20).enumerated().map { index, completion in
            SearchSuggestion(id: index, title: completion.title, subtitle: completion.subtitle, completion: completion)
        }
    }

    /// Turn a suggestion into somewhere to drive to.
    func resolve(_ suggestion: SearchSuggestion) async -> Place? {
        isBusy = true
        defer { isBusy = false }
        let request = MKLocalSearch.Request(completion: suggestion.completion)
        guard let response = try? await MKLocalSearch(request: request).start(),
              let item = response.mapItems.first
        else {
            failed = true
            return nil
        }
        return Place(
            item: item,
            fallbackName: suggestion.title,
            subtitle: suggestion.subtitle.isEmpty ? nil : suggestion.subtitle
        )
    }

    /// "Coffee", "Parking": the nearest few, closest first.
    func searchCategory(_ title: String, query: String) async {
        categoryTitle = title
        categoryResults = []
        isBusy = true
        defer { isBusy = false }

        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        request.resultTypes = .pointOfInterest
        if let near {
            request.region = MKCoordinateRegion(center: near, latitudinalMeters: 20_000, longitudinalMeters: 20_000)
        }
        guard let response = try? await MKLocalSearch(request: request).start() else {
            failed = true
            return
        }
        guard categoryTitle == title else { return }

        var places = response.mapItems.map { Place(item: $0, fallbackName: title, subtitle: nil) }
        if let near {
            places.sort {
                distance($0.coordinate, near) < distance($1.coordinate, near)
            }
        }
        categoryResults = Array(places.prefix(25))
    }

    private func distance(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        CLLocation(latitude: a.latitude, longitude: a.longitude)
            .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
    }
}
