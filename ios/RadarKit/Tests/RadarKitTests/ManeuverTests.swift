import XCTest
@testable import RadarKit

final class ManeuverTests: XCTestCase {

    func testClassifiesAppleInstructions() {
        let cases: [(String, ManeuverKind)] = [
            ("Turn left onto Swanston St", .left),
            ("Turn right", .right),
            ("Keep left at the fork", .slightLeft),
            ("Take the exit on the left toward Dandenong", .slightLeft),
            ("Take exit 23", .exit),
            ("Merge onto Monash Fwy", .merge),
            ("At the roundabout, take the second exit onto High St", .roundabout),
            ("Make a U-turn", .uTurn),
            ("Arrive at the destination", .arrive),
            ("The destination is on your left", .arrive),
            // Apple ends some trips, airports among them, with this.
            ("Prepare to park your car near Operations Rd", .arrive),
            ("Continue onto Hume Fwy", .straight),
            ("Head north on Collins St", .straight),
        ]
        for (instruction, expected) in cases {
            XCTAssertEqual(ManeuverKind.classify(instruction), expected, instruction)
        }
    }

    func testEveryKindHasAGlyph() {
        for kind in ManeuverKind.allCases {
            XCTAssertFalse(kind.symbolName.isEmpty)
        }
    }

    // MARK: - Step conventions

    func testAppleStepsAreAlreadyInApproachForm() {
        let maneuvers = [
            RouteSteps.Maneuver(instruction: "", distanceM: 0),
            RouteSteps.Maneuver(instruction: "Turn right onto Infinite Loop", distanceM: 75),
            RouteSteps.Maneuver(instruction: "Turn right onto N De Anza Blvd", distanceM: 230),
            RouteSteps.Maneuver(instruction: "Arrive at the destination", distanceM: 410),
        ]
        XCTAssertEqual(RouteSteps.detectConvention(maneuvers), .distanceBefore)

        let steps = RouteSteps.approachSteps(maneuvers)
        XCTAssertEqual(steps.map(\.instruction), [
            "Turn right onto Infinite Loop",
            "Turn right onto N De Anza Blvd",
            "Arrive at the destination",
        ])
        XCTAssertEqual(steps.map(\.distanceM), [75, 230, 410])
        XCTAssertEqual(steps.map(\.modifier), ["right", "right", "arrive"])
    }

    /// A real Apple Maps drive, Richmond to St Kilda, as the probe in
    /// ios/tools printed it. Each turn sits at the end of its step's line,
    /// so every instruction keeps its own distance.
    func testRealAppleDriveKeepsEachTurnWithItsDistance() {
        let maneuvers = [
            RouteSteps.Maneuver(instruction: "", distanceM: 0),
            RouteSteps.Maneuver(instruction: "Turn right onto Swan St", distanceM: 380),
            RouteSteps.Maneuver(instruction: "Turn left onto Punt Rd", distanceM: 1021),
            RouteSteps.Maneuver(instruction: "Turn right onto Barkly St", distanceM: 3716),
            RouteSteps.Maneuver(instruction: "Turn right onto Carlisle St", distanceM: 1051),
            RouteSteps.Maneuver(instruction: "Turn left onto Irwell St", distanceM: 61),
            RouteSteps.Maneuver(instruction: "Turn left onto Acland St", distanceM: 155),
            RouteSteps.Maneuver(instruction: "Arrive at the destination", distanceM: 201),
        ]
        XCTAssertEqual(RouteSteps.detectConvention(maneuvers), .distanceBefore)
        let steps = RouteSteps.approachSteps(maneuvers)
        XCTAssertEqual(steps.count, 7)
        XCTAssertEqual(steps.first?.instruction, "Turn right onto Swan St")
        XCTAssertEqual(steps.first?.distanceM, 380)
        XCTAssertEqual(steps[2].instruction, "Turn right onto Barkly St")
        XCTAssertEqual(steps[2].distanceM, 3716)
        XCTAssertEqual(steps.last?.instruction, "Arrive at the destination")
        XCTAssertEqual(steps.last?.distanceM, 201)
        XCTAssertEqual(steps.map(\.distanceM).reduce(0, +), 6585, accuracy: 0.5)
    }

    func testAppleStartStepWithWordsIsStillSkipped() {
        let maneuvers = [
            RouteSteps.Maneuver(instruction: "Start on Foo St", distanceM: 0),
            RouteSteps.Maneuver(instruction: "Turn left onto Bar Rd", distanceM: 120),
            RouteSteps.Maneuver(instruction: "Arrive at the destination", distanceM: 300),
        ]
        let steps = RouteSteps.approachSteps(maneuvers)
        XCTAssertEqual(steps.map(\.instruction), ["Turn left onto Bar Rd", "Arrive at the destination"])
        XCTAssertEqual(steps.map(\.distanceM), [120, 300])
    }

    func testMapboxStepsMoveEachInstructionToTheEndOfTheStretchBeforeIt() {
        let maneuvers = [
            RouteSteps.Maneuver(instruction: "Head north on Collins St", distanceM: 300),
            RouteSteps.Maneuver(instruction: "Turn left onto Swanston St", distanceM: 1_200),
            RouteSteps.Maneuver(instruction: "Turn right onto Flinders St", distanceM: 400),
            RouteSteps.Maneuver(instruction: "You have arrived", distanceM: 0),
        ]
        XCTAssertEqual(RouteSteps.detectConvention(maneuvers), .distanceAfter)

        let steps = RouteSteps.approachSteps(maneuvers)
        XCTAssertEqual(steps.map(\.instruction), [
            "Turn left onto Swanston St",
            "Turn right onto Flinders St",
            "You have arrived",
        ])
        XCTAssertEqual(steps.map(\.distanceM), [300, 1_200, 400])
    }

    func testLeftoverDistanceBecomesTheArrival() {
        let maneuvers = [
            RouteSteps.Maneuver(instruction: "", distanceM: 0),
            RouteSteps.Maneuver(instruction: "Turn left", distanceM: 100),
            RouteSteps.Maneuver(instruction: "", distanceM: 50),
        ]
        let steps = RouteSteps.approachSteps(maneuvers, arrival: "Arrive at Home")
        XCTAssertEqual(steps.map(\.instruction), ["Turn left", "Arrive at Home"])
        XCTAssertEqual(steps.map(\.distanceM), [100, 50])
    }

    func testARouteEndingOnATurnStillEndsInAnArrival() {
        let maneuvers = [
            RouteSteps.Maneuver(instruction: "", distanceM: 0),
            RouteSteps.Maneuver(instruction: "Turn left", distanceM: 100),
        ]
        let steps = RouteSteps.approachSteps(maneuvers, arrival: "Arrive at Home")
        XCTAssertEqual(steps.map(\.instruction), ["Turn left", "Arrive at Home"])
        XCTAssertEqual(steps.map(\.distanceM), [100, 0])
    }

    func testStepsAreFittedToTheDrawnLine() {
        let steps = [
            RouteStep(instruction: "Turn left", distanceM: 100, durationS: 0),
            RouteStep(instruction: "Arrive", distanceM: 300, durationS: 0),
        ]
        XCTAssertEqual(RouteSteps.fitted(steps, toLengthM: 800).map(\.distanceM), [200, 600])
        XCTAssertEqual(RouteSteps.fitted(steps, toLengthM: 0).map(\.distanceM), [100, 300])
    }

    // MARK: - Geometry

    /// 0.01 degrees of latitude, straight north.
    private let line = [
        RoutePoint(lat: -37.80, lon: 145.0),
        RoutePoint(lat: -37.795, lon: 145.0),
        RoutePoint(lat: -37.79, lon: 145.0),
    ]
    private let metresPerDegree = 6_371_008.8 * Double.pi / 180

    func testManeuverPointsSitAtTheEndOfEachStep() {
        let length = RouteGeometry.length(line)
        XCTAssertEqual(length, 0.01 * metresPerDegree, accuracy: 0.01)

        let steps = [
            RouteStep(instruction: "Turn left", distanceM: 500, durationS: 0),
            RouteStep(instruction: "Arrive", distanceM: length - 500, durationS: 0),
        ]
        let points = RouteGeometry.maneuverPoints(steps: steps, geometry: line)
        XCTAssertEqual(points.count, 2)
        XCTAssertEqual(points[0].lat, -37.80 + 500 / metresPerDegree, accuracy: 1e-7)
        XCTAssertEqual(points[0].lon, 145.0, accuracy: 1e-9)
        XCTAssertEqual(points[1].lat, -37.79, accuracy: 1e-7)
    }

    func testPointAlongTheLineClampsToItsEnds() {
        let cumulative = RouteGeometry.cumulativeDistances(line)
        XCTAssertEqual(RouteGeometry.point(atDistance: -5, in: line, cumulative: cumulative), line[0])
        XCTAssertEqual(RouteGeometry.point(atDistance: 99_999, in: line, cumulative: cumulative), line[2])
        XCTAssertNil(RouteGeometry.point(atDistance: 10, in: [], cumulative: []))
    }

    func testJoiningDropsTheDuplicatedJunction() {
        let a = RoutePoint(lat: -37.80, lon: 145.0)
        let b = RoutePoint(lat: -37.79, lon: 145.0)
        let c = RoutePoint(lat: -37.78, lon: 145.0)
        let far = RoutePoint(lat: -37.70, lon: 145.0)
        XCTAssertEqual(RouteJoin.points([a, b], [b, c]), [a, b, c])
        XCTAssertEqual(RouteJoin.points([a, b], [far, c]), [a, b, far, c])
        XCTAssertEqual(RouteJoin.points([], [b, c]), [b, c])
    }

    func testSimulatorFollowsTheLineNorth() {
        let simulator = DriveSimulator(points: line)
        XCTAssertEqual(simulator.lengthM, 0.01 * metresPerDegree, accuracy: 0.01)

        let start = simulator.sample(atDistance: 0)
        XCTAssertEqual(start?.lat ?? 0, -37.80, accuracy: 1e-9)
        XCTAssertEqual(start?.courseDeg ?? -1, 0, accuracy: 0.01)

        let middle = simulator.sample(atDistance: 500)
        XCTAssertEqual(middle?.lat ?? 0, -37.80 + 500 / metresPerDegree, accuracy: 1e-7)
        XCTAssertEqual(middle?.courseDeg ?? -1, 0, accuracy: 0.01)

        XCTAssertNil(DriveSimulator(points: [line[0]]).sample(atDistance: 0))
    }

    // MARK: - Formatting

    func testTripFormatting() {
        XCTAssertEqual(TripFormat.maneuverDistance(37), "40 m")
        XCTAssertEqual(TripFormat.maneuverDistance(149), "150 m")
        XCTAssertEqual(TripFormat.maneuverDistance(1_234), "1.2 km")
        XCTAssertEqual(TripFormat.maneuverDistance(15_600), "16 km")

        XCTAssertEqual(TripFormat.tripDistance(940), "950 m")
        XCTAssertEqual(TripFormat.tripDistance(12_340), "12.3 km")
        XCTAssertEqual(TripFormat.tripDistance(250_400), "250 km")

        XCTAssertEqual(TripFormat.duration(30), "1 min")
        XCTAssertEqual(TripFormat.duration(18 * 60), "18 min")
        XCTAssertEqual(TripFormat.duration(65 * 60), "1 hr 5 min")
        XCTAssertEqual(TripFormat.duration(120 * 60), "2 hr")
    }

    func testArrivalTimeUsesTheGivenClock() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 19, minute: 0))!
        let text = TripFormat.arrival(after: 42 * 60, from: now, locale: Locale(identifier: "en_AU"))
        XCTAssertTrue(text.contains("7:42"), text)
    }
}
