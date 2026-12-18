import CoreLocation
import Foundation
import MapKit
import RadarKit

/// A drivable route, from Apple's directions, in the shape the rest of the
/// app reads: a line, steps in approach form, and where each turn is.
struct TripRoute: Identifiable {
    let id = UUID()
    var name: String
    var distanceM: Double
    var travelTimeS: Double
    var points: [RoutePoint]
    var steps: [RouteStep]
    var maneuverPoints: [RoutePoint]
    var hasTolls: Bool
    var hasHighways: Bool
    var advisories: [String]
    var destination: Place
    /// A servo the route goes through on the way.
    var stop: FuelStation?
    /// How far along the line the servo is.
    var stopAlongM: Double?
    /// Cameras and hazards on this line, for comparing alternatives.
    var cameraCount = 0
    var hazardCount = 0

    var coordinates: [CLLocationCoordinate2D] {
        points.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
    }

    var lengthM: Double { RouteGeometry.length(points) }

    var threatSummary: String? {
        var parts: [String] = []
        if cameraCount > 0 { parts.append(cameraCount == 1 ? "1 camera" : "\(cameraCount) cameras") }
        if hazardCount > 0 { parts.append(hazardCount == 1 ? "1 hazard" : "\(hazardCount) hazards") }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}

extension TripRoute {
    init(route: MKRoute, destination: Place) {
        let points = route.polyline.routePoints
        let length = RouteGeometry.length(points)

        // Measure each step by its own line rather than trusting the rounded
        // distance, then fit the lot to the route line so the turn positions
        // land where the turns are.
        let maneuvers = route.steps.map { step -> RouteSteps.Maneuver in
            let measured = RouteGeometry.length(step.polyline.routePoints)
            return RouteSteps.Maneuver(
                instruction: step.instructions,
                distanceM: measured > 0 ? measured : step.distance
            )
        }
        let steps = RouteSteps.fitted(
            RouteSteps.approachSteps(maneuvers, arrival: "Arrive at \(destination.name)"),
            toLengthM: length
        )

        self.init(
            name: route.name,
            distanceM: route.distance,
            travelTimeS: route.expectedTravelTime,
            points: points,
            steps: steps,
            maneuverPoints: RouteGeometry.maneuverPoints(steps: steps, geometry: points),
            hasTolls: route.hasTolls,
            hasHighways: route.hasHighways,
            advisories: route.advisoryNotices,
            destination: destination
        )
    }

    /// The trip with a servo in the middle: the leg to the servo, then the leg
    /// on to the destination, as one line the tracker can follow.
    static func joined(_ first: TripRoute, _ second: TripRoute, through station: FuelStation) -> TripRoute {
        var firstSteps = first.steps
        if let last = firstSteps.popLast() {
            firstSteps.append(
                RouteStep(
                    instruction: "Arrive at \(Place(station: station).name)",
                    distanceM: last.distanceM,
                    durationS: 0,
                    modifier: ManeuverKind.arrive.rawValue
                )
            )
        }
        let points = RouteJoin.points(first.points, second.points)
        let steps = RouteSteps.fitted(firstSteps + second.steps, toLengthM: RouteGeometry.length(points))
        var advisories = first.advisories
        for notice in second.advisories where !advisories.contains(notice) {
            advisories.append(notice)
        }

        return TripRoute(
            name: second.name.isEmpty ? first.name : second.name,
            distanceM: first.distanceM + second.distanceM,
            travelTimeS: first.travelTimeS + second.travelTimeS,
            points: points,
            steps: steps,
            maneuverPoints: RouteGeometry.maneuverPoints(steps: steps, geometry: points),
            hasTolls: first.hasTolls || second.hasTolls,
            hasHighways: first.hasHighways || second.hasHighways,
            advisories: advisories,
            destination: second.destination,
            stop: station,
            stopAlongM: first.lengthM
        )
    }
}

enum DirectionsError: LocalizedError {
    case noRoute

    var errorDescription: String? {
        switch self {
        case .noRoute: return "No driving route found."
        }
    }
}

/// Apple's directions, with live traffic in the travel times.
enum Directions {
    static func routes(
        from origin: CLLocationCoordinate2D,
        to destination: Place,
        avoid: [Avoid],
        alternatives: Bool = true
    ) async throws -> [TripRoute] {
        let request = MKDirections.Request()
        request.source = mapItem(origin, name: nil)
        request.destination = mapItem(destination.coordinate, name: destination.name)
        request.transportType = .automobile
        request.requestsAlternateRoutes = alternatives
        request.departureDate = Date()
        request.tollPreference = avoid.contains(.tolls) ? .avoid : .any
        request.highwayPreference = avoid.contains(.motorways) ? .avoid : .any

        let response = try await MKDirections(request: request).calculate()
        let routes = response.routes.map { TripRoute(route: $0, destination: destination) }
            .filter { $0.points.count >= 2 }
        guard !routes.isEmpty else { throw DirectionsError.noRoute }
        return routes
    }

    /// Through a servo. With no destination, the servo is the trip.
    static func route(
        from origin: CLLocationCoordinate2D,
        via station: FuelStation,
        to destination: Place?,
        avoid: [Avoid]
    ) async throws -> TripRoute {
        let servo = Place(station: station)
        var first = try await routes(from: origin, to: servo, avoid: avoid, alternatives: false)[0]
        guard let destination else {
            first.stop = station
            first.stopAlongM = first.lengthM
            return first
        }
        let second = try await routes(from: servo.coordinate, to: destination, avoid: avoid, alternatives: false)[0]
        return TripRoute.joined(first, second, through: station)
    }

    static func mapItem(_ coordinate: CLLocationCoordinate2D, name: String?) -> MKMapItem {
        let item = MKMapItem(placemark: MKPlacemark(coordinate: coordinate))
        item.name = name
        return item
    }
}

extension MKMultiPoint {
    var routePoints: [RoutePoint] {
        let count = pointCount
        guard count > 0 else { return [] }
        var coordinates = [CLLocationCoordinate2D](repeating: kCLLocationCoordinate2DInvalid, count: count)
        getCoordinates(&coordinates, range: NSRange(location: 0, length: count))
        return coordinates.map { RoutePoint(lat: $0.latitude, lon: $0.longitude) }
    }
}
