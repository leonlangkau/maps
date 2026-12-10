import XCTest
@testable import RadarKit

final class GuidanceTests: XCTestCase {

    private let turnLeft = RouteStep(
        instruction: "Turn left onto Swanston St", distanceM: 800, durationS: 0, modifier: "left"
    )
    private let here = RoutePoint(lat: -37.8136, lon: 144.9631)

    private func progress(
        toManeuver: Double,
        offBy: Double = 0,
        remaining: Double = 5_000,
        current: RouteStep? = nil,
        next: RouteStep? = nil
    ) -> RouteProgress {
        RouteProgress(
            snappedLat: 0, snappedLon: 0,
            distanceAlongM: 0, distanceRemainingM: remaining, durationRemainingS: 600,
            offRouteByM: offBy, isOffRoute: offBy > RouteTracker.offRouteThresholdM,
            stepIndex: 0, distanceToManeuverM: toManeuver,
            currentStep: current ?? turnLeft,
            nextStep: next
        )
    }

    // MARK: - Bands

    func testThresholdsScaleWithSpeed() {
        let parked = Guidance.thresholds(speedMps: 0)
        XCTAssertEqual(parked.nowM, 40)
        XCTAssertEqual(parked.prepareM, 250)
        XCTAssertNil(parked.earlyM)

        let town = Guidance.thresholds(speedMps: 13.9)
        XCTAssertEqual(town.nowM, 13.9 * 7, accuracy: 0.001)
        XCTAssertEqual(town.prepareM, 13.9 * 22, accuracy: 0.001)
        XCTAssertNil(town.earlyM)

        let motorway = Guidance.thresholds(speedMps: 30)
        XCTAssertEqual(motorway.nowM, 210, accuracy: 0.001)
        XCTAssertEqual(motorway.prepareM, 660, accuracy: 0.001)
        XCTAssertEqual(motorway.earlyM, 2_000)

        let flatOut = Guidance.thresholds(speedMps: 60)
        XCTAssertEqual(flatOut.nowM, 250)
        XCTAssertEqual(flatOut.prepareM, 1_000)
    }

    func testBandsAtMotorwaySpeed() {
        let t = Guidance.thresholds(speedMps: 30)
        XCTAssertEqual(Guidance.band(distanceM: 150, thresholds: t), .now)
        XCTAssertEqual(Guidance.band(distanceM: 500, thresholds: t), .prepare)
        XCTAssertNil(Guidance.band(distanceM: 800, thresholds: t), "too close to the prepare prompt")
        XCTAssertEqual(Guidance.band(distanceM: 1_500, thresholds: t), .early)
        XCTAssertNil(Guidance.band(distanceM: 2_500, thresholds: t))
    }

    // MARK: - Prompts

    func testEachTurnIsSaidOncePerBand() {
        var memory = GuidanceMemory()
        let speed = 13.9

        XCTAssertNil(
            Guidance.prompt(progress: progress(toManeuver: 500), speedMps: speed, maneuverPoint: here, memory: memory),
            "nothing yet at town speed half a kilometre out"
        )

        let prepare = Guidance.prompt(
            progress: progress(toManeuver: 300), speedMps: speed, maneuverPoint: here, memory: memory
        )
        XCTAssertEqual(prepare, GuidancePrompt(band: .prepare, text: "In 300 metres, turn left onto Swanston St"))
        memory.remember(.prepare, at: here)

        XCTAssertNil(
            Guidance.prompt(progress: progress(toManeuver: 280), speedMps: speed, maneuverPoint: here, memory: memory)
        )

        let now = Guidance.prompt(
            progress: progress(toManeuver: 90), speedMps: speed, maneuverPoint: here, memory: memory
        )
        XCTAssertEqual(now, GuidancePrompt(band: .now, text: "Turn left onto Swanston St"))
        memory.remember(.now, at: here)

        XCTAssertNil(
            Guidance.prompt(progress: progress(toManeuver: 40), speedMps: speed, maneuverPoint: here, memory: memory)
        )
    }

    func testAShortStreetGetsOnlyTheFinalPrompt() {
        let memory = GuidanceMemory()
        let prompt = Guidance.prompt(
            progress: progress(toManeuver: 60), speedMps: 10, maneuverPoint: here, memory: memory
        )
        XCTAssertEqual(prompt?.band, .now)
    }

    func testARefreshedRouteDoesNotRepeatATurn() {
        var memory = GuidanceMemory()
        memory.remember(.now, at: here)

        // The same turn, located twenty metres away by the new route's numbers.
        let nearby = RoutePoint(lat: here.lat + 20 / 111_195.0, lon: here.lon)
        XCTAssertNil(
            Guidance.prompt(progress: progress(toManeuver: 80), speedMps: 10, maneuverPoint: nearby, memory: memory)
        )

        // A different turn two hundred metres on is announced as normal.
        let further = RoutePoint(lat: here.lat + 200 / 111_195.0, lon: here.lon)
        XCTAssertNotNil(
            Guidance.prompt(progress: progress(toManeuver: 80), speedMps: 10, maneuverPoint: further, memory: memory)
        )
    }

    func testABackToBackTurnIsChainedOn() {
        let then = RouteStep(instruction: "Turn right onto Flinders St", distanceM: 80, durationS: 0)
        let text = Guidance.text(band: .now, instruction: "Turn left onto Swanston St", distanceM: 50, next: then)
        XCTAssertEqual(text, "Turn left onto Swanston St, then turn right onto Flinders St")

        let straightOn = RouteStep(instruction: "Continue onto Flinders St", distanceM: 80, durationS: 0)
        XCTAssertEqual(
            Guidance.text(band: .now, instruction: "Turn left", distanceM: 50, next: straightOn),
            "Turn left"
        )

        let farAway = RouteStep(instruction: "Turn right onto Flinders St", distanceM: 900, durationS: 0)
        XCTAssertEqual(
            Guidance.text(band: .prepare, instruction: "Turn left", distanceM: 300, next: farAway),
            "In 300 metres, turn left"
        )
    }

    func testSpokenDistances() {
        XCTAssertEqual(Guidance.spokenDistance(4), "10 metres")
        XCTAssertEqual(Guidance.spokenDistance(47), "50 metres")
        XCTAssertEqual(Guidance.spokenDistance(180), "200 metres")
        XCTAssertEqual(Guidance.spokenDistance(640), "600 metres")
        XCTAssertEqual(Guidance.spokenDistance(960), "1 kilometre")
        XCTAssertEqual(Guidance.spokenDistance(1_600), "1.5 kilometres")
        XCTAssertEqual(Guidance.spokenDistance(2_100), "2 kilometres")
    }

    func testLowercasingLeavesRoadNumbersAlone() {
        XCTAssertEqual(Guidance.lowerFirst("Turn left"), "turn left")
        XCTAssertEqual(Guidance.lowerFirst("M1 north"), "M1 north")
        XCTAssertEqual(Guidance.lowerFirst(""), "")
    }

    func testArrival() {
        XCTAssertTrue(Guidance.hasArrived(progress(toManeuver: 30, remaining: 30)))
        XCTAssertFalse(Guidance.hasArrived(progress(toManeuver: 50, remaining: 50)))
    }

    // MARK: - Rerouting

    func testRerouteNeedsSeveralBelievableFixes() {
        var gate = RerouteGate()

        // Leaving a car park 100 m from the line is not a wrong turn.
        XCTAssertFalse(gate.shouldReroute(progress: progress(toManeuver: 500, offBy: 100), accuracyM: 10, speedMps: 8, nowMs: 0))
        XCTAssertFalse(gate.joined)

        // On the line.
        XCTAssertFalse(gate.shouldReroute(progress: progress(toManeuver: 500, offBy: 5), accuracyM: 10, speedMps: 8, nowMs: 1_000))
        XCTAssertTrue(gate.joined)

        // Three off-route fixes in a row.
        XCTAssertFalse(gate.shouldReroute(progress: progress(toManeuver: 500, offBy: 80), accuracyM: 10, speedMps: 8, nowMs: 2_000))
        XCTAssertFalse(gate.shouldReroute(progress: progress(toManeuver: 500, offBy: 80), accuracyM: 10, speedMps: 8, nowMs: 3_000))
        XCTAssertTrue(gate.shouldReroute(progress: progress(toManeuver: 500, offBy: 80), accuracyM: 10, speedMps: 8, nowMs: 4_000))

        // Still lost, but inside the cooldown.
        for t in [5_000, 6_000, 7_000] as [Int64] {
            XCTAssertFalse(gate.shouldReroute(progress: progress(toManeuver: 500, offBy: 300), accuracyM: 10, speedMps: 8, nowMs: t))
        }
        XCTAssertTrue(gate.shouldReroute(progress: progress(toManeuver: 500, offBy: 300), accuracyM: 10, speedMps: 8, nowMs: 20_000))
    }

    func testPoorFixesAndParkedCarsNeverReroute() {
        var gate = RerouteGate()
        _ = gate.shouldReroute(progress: progress(toManeuver: 500, offBy: 5), accuracyM: 10, speedMps: 8, nowMs: 0)

        for t in 1...10 {
            XCTAssertFalse(gate.shouldReroute(progress: progress(toManeuver: 500, offBy: 90), accuracyM: 60, speedMps: 8, nowMs: Int64(t) * 1_000))
        }
        for t in 11...20 {
            XCTAssertFalse(gate.shouldReroute(progress: progress(toManeuver: 500, offBy: 90), accuracyM: 10, speedMps: 0.5, nowMs: Int64(t) * 1_000))
        }
    }
}
