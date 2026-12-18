// Asks Apple Maps for a few real drives and prints how it describes each
// step, to check the convention RouteSteps relies on: whether an
// instruction happens at the start of its step's line or at the end of it.
//
//     swift ios/tools/directions-probe.swift
//
// Needs a Mac with network access. In December 2026 it found 14 of 24 turns
// at the end of their step's line and 5 at the start: Apple gives the
// distance to drive before each instruction, which is what RouteSteps
// expects from a route whose first step is empty.
import Foundation
import MapKit

func distance(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
    CLLocation(latitude: a.latitude, longitude: a.longitude)
        .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
}

func bearing(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
    let p1 = a.latitude * .pi / 180
    let p2 = b.latitude * .pi / 180
    let dl = (b.longitude - a.longitude) * .pi / 180
    let y = sin(dl) * cos(p2)
    let x = cos(p1) * sin(p2) - sin(p1) * cos(p2) * cos(dl)
    return (atan2(y, x) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
}

/// Signed turn from one heading to another: positive is to the right.
func turn(from a: Double, to b: Double) -> Double {
    var d = b - a
    while d > 180 { d -= 360 }
    while d < -180 { d += 360 }
    return d
}

func coordinates(_ line: MKPolyline) -> [CLLocationCoordinate2D] {
    var out = [CLLocationCoordinate2D](repeating: kCLLocationCoordinate2DInvalid, count: line.pointCount)
    line.getCoordinates(&out, range: NSRange(location: 0, length: line.pointCount))
    return out
}

/// Heading leaving the start of a line, and arriving at its end, ignoring
/// the first and last few metres where points bunch up.
func headingOut(_ points: [CLLocationCoordinate2D]) -> Double? {
    guard let first = points.first else { return nil }
    for p in points.dropFirst() where distance(first, p) > 12 { return bearing(first, p) }
    return nil
}

func headingIn(_ points: [CLLocationCoordinate2D]) -> Double? {
    guard let last = points.last else { return nil }
    for p in points.dropLast().reversed() where distance(p, last) > 12 { return bearing(p, last) }
    return nil
}

func side(_ instruction: String) -> Double? {
    let text = instruction.lowercased()
    if text.contains("u-turn") || text.contains("roundabout") { return nil }
    if text.contains("left") && !text.contains("right") { return -1 }
    if text.contains("right") && !text.contains("left") { return 1 }
    return nil
}

let trips: [(String, CLLocationCoordinate2D, CLLocationCoordinate2D)] = [
    ("Melbourne CBD to the airport",
     CLLocationCoordinate2D(latitude: -37.8183, longitude: 144.9671),
     CLLocationCoordinate2D(latitude: -37.6690, longitude: 144.8410)),
    ("Richmond to St Kilda",
     CLLocationCoordinate2D(latitude: -37.8230, longitude: 145.0000),
     CLLocationCoordinate2D(latitude: -37.8676, longitude: 144.9809)),
    ("Parramatta to Bondi",
     CLLocationCoordinate2D(latitude: -33.8150, longitude: 151.0011),
     CLLocationCoordinate2D(latitude: -33.8915, longitude: 151.2767)),
]

var atStart = 0
var atEnd = 0
var judged = 0

func run(_ index: Int) {
    guard index < trips.count else {
        print("")
        print("Turns judged: \(judged). Turn found at the END of the step's line: \(atEnd). At the START: \(atStart).")
        print(atEnd > atStart ? "CONVENTION: distance before (drive the step, then do the instruction)"
                              : "CONVENTION: distance after (do the instruction, then drive the step)")
        exit(0)
    }
    let (name, from, to) = trips[index]
    let request = MKDirections.Request()
    request.source = MKMapItem(placemark: MKPlacemark(coordinate: from))
    request.destination = MKMapItem(placemark: MKPlacemark(coordinate: to))
    request.transportType = .automobile
    MKDirections(request: request).calculate { response, error in
        print("")
        print("== \(name)")
        if let error { print("error: \(error)") }
        guard let route = response?.routes.first else {
            run(index + 1)
            return
        }
        print(String(format: "route %@: %.0f m, %.0f s, %d steps", route.name, route.distance,
                     route.expectedTravelTime, route.steps.count))
        let lines = route.steps.map { coordinates($0.polyline) }
        for (i, step) in route.steps.enumerated() {
            let line = lines[i]
            var startTurn: Double?
            var endTurn: Double?
            if i > 0, let inbound = headingIn(lines[i - 1]), let outbound = headingOut(line) {
                startTurn = turn(from: inbound, to: outbound)
            }
            if i + 1 < lines.count, let inbound = headingIn(line), let outbound = headingOut(lines[i + 1]) {
                endTurn = turn(from: inbound, to: outbound)
            }
            func show(_ value: Double?) -> String { value.map { String(format: "%+.0f", $0) } ?? "-" }
            print(String(format: "%2d %7.0f m  pts=%3d  turn@start=%5@  turn@end=%5@  %@%@",
                         i, step.distance, line.count, show(startTurn), show(endTurn),
                         step.instructions, step.notice.map { "  [notice: \($0)]" } ?? ""))
            if let want = side(step.instructions) {
                if let s = startTurn, abs(s) >= 25, (s > 0) == (want > 0) { atStart += 1 }
                if let e = endTurn, abs(e) >= 25, (e > 0) == (want > 0) { atEnd += 1 }
                judged += 1
            }
        }
        run(index + 1)
    }
}

DispatchQueue.main.async { run(0) }
DispatchQueue.main.asyncAfter(deadline: .now() + 90) {
    print("timed out")
    exit(1)
}
RunLoop.main.run()
