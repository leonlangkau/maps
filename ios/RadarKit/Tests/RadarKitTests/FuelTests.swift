import XCTest
@testable import RadarKit

private final class RecordingTransport: HttpTransport, @unchecked Sendable {
    var requests: [(method: String, url: URL, body: Data?)] = []
    let reply: Data

    init(_ body: String) { reply = Data(body.utf8) }

    func send(method: String, url: URL, headers: [String: String], body: Data?) async throws -> HttpReply {
        requests.append((method, url, body))
        return HttpReply(status: 200, body: reply)
    }
}

final class FuelTests: XCTestCase {
    private let sample = """
    {"fuel":"P95","fuelLabel":"Premium 95","medianPrice":205.9,"considered":4,
     "stations":[{"id":"VIC:1","name":"Shell Kew","brand":"Shell","state":"VIC",
       "lat":-37.8,"lon":145.03,"fuel":"P95","price":199.9,"priceUpdatedAt":1765328400000,
       "open":true,"amenities":["toilets"],"offRouteM":420,"alongKm":12.3,
       "detourKm":1.2,"detourMin":2,"stopCost":100.2,"savings":2.4,"newField":1}],
     "notes":[],"attribution":["Service Victoria Fair Fuel (24 h delayed)"]}
    """

    private func api(_ t: HttpTransport) -> RadarApi {
        RadarApi(baseUrl: "https://radar.example.com", appToken: "tok", deviceId: "dev-12345", transport: t)
    }

    func testFuelOnRoutePostsGeometryAndPreferences() async throws {
        let t = RecordingTransport(sample)
        var s = FuelSettings()
        s.brands = ["Shell"]
        let result = try await api(t).fuelOnRoute(FuelRouteRequest(settings: s, geometry: "abc123"))
        let body = String(data: t.requests[0].body!, encoding: .utf8)!
        XCTAssertEqual(t.requests[0].method, "POST")
        XCTAssertTrue(body.contains("\"geometry\":\"abc123\""))
        XCTAssertTrue(body.contains("\"fuel\":\"P98\""))
        XCTAssertEqual(result.stations.first?.price, 199.9)
    }

    func testRouteCarriesAvoidAndStop() async throws {
        let t = RecordingTransport(#"{"provider":"mapbox","routes":[]}"#)
        _ = try await api(t).route(
            fromLat: -37.8, fromLon: 144.9, toLat: -38.1, toLon: 145.3,
            avoid: [.tolls, .motorways], via: [(lat: -37.9, lon: 145.0)]
        )
        let url = t.requests[0].url.absoluteString
        XCTAssertTrue(url.contains("&avoid=tolls,motorways"))
        XCTAssertTrue(url.contains("&via=145.0,-37.9"))
    }

    func testHandoffLinks() {
        XCTAssertEqual(
            NavHandoff.waze(lat: -37.8, lon: 145.03).absoluteString,
            "https://waze.com/ul?ll=-37.800000,145.030000&navigate=yes"
        )
        let g = NavHandoff.googleMaps(stopLat: -37.8, stopLon: 145.03, destination: (-38.1, 145.3)).absoluteString
        XCTAssertTrue(g.contains("destination=-38.100000,145.300000"))
        XCTAssertTrue(g.contains("waypoints=-37.800000,145.030000"))
    }

    func testPolylineEncodeMatchesReference() {
        let pts = [RoutePoint(lat: 38.5, lon: -120.2), RoutePoint(lat: 40.7, lon: -120.95), RoutePoint(lat: 43.252, lon: -126.453)]
        XCTAssertEqual(Polyline.encode(pts, precision: 5), "_p~iF~ps|U_ulLnnqC_mqNvxq`@")
        XCTAssertEqual(Polyline.decode(Polyline.encode(pts)).count, 3)
    }

    func testAppleMapsLink() {
        XCTAssertEqual(
            NavHandoff.appleMaps(lat: -37.8, lon: 145.03).absoluteString,
            "https://maps.apple.com/?daddr=-37.800000,145.030000&dirflg=d"
        )
    }

    func testSavedFuelSettingsSurviveNewAndBadFields() throws {
        let partial = try JSONDecoder().decode(
            FuelSettings.self,
            from: Data(#"{"fuel":"P95","maxDetourKm":5,"someFutureSetting":true}"#.utf8)
        )
        XCTAssertEqual(partial.fuel, .p95)
        XCTAssertEqual(partial.maxDetourKm, 5)
        XCTAssertEqual(partial.fillLitres, 50, "missing fields keep their defaults")
        XCTAssertEqual(partial.navApp, .waze)

        let bad = try JSONDecoder().decode(FuelSettings.self, from: Data(#"{"fuel":"BOGUS","navApp":"APPLE_MAPS"}"#.utf8))
        XCTAssertEqual(bad.fuel, .p98, "an unknown fuel falls back to the default")
        XCTAssertEqual(bad.navApp, .appleMaps)

        var custom = FuelSettings()
        custom.fuel = .dsl
        custom.amenities = [.toilets, .food]
        custom.avoid = [.tolls]
        let roundTrip = try JSONDecoder().decode(FuelSettings.self, from: JSONEncoder().encode(custom))
        XCTAssertEqual(roundTrip, custom)
    }

    func testFormatting() {
        XCTAssertEqual(FuelFormat.savings(2.4), "Saves $2.40")
        XCTAssertEqual(FuelFormat.savings(-1.1), "$1.10 dearer")
        XCTAssertEqual(FuelFormat.age(updatedAtMs: 0, nowMs: 30 * 3_600_000), "yesterday")
    }
}
