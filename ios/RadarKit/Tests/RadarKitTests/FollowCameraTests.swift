import XCTest
@testable import RadarKit

final class FollowCameraTests: XCTestCase {
    private let height = 874.0

    func testCarInTheMiddleMeansLookingAtTheCar() {
        for pitch in [0.0, 48, 60] {
            XCTAssertEqual(
                FollowCamera.lookAhead(distanceM: 1_000, pitchDeg: pitch, carAtY: height / 2, viewHeight: height),
                0, accuracy: 0.001
            )
        }
    }

    func testFlatMapMovesByTheVisibleHeight() {
        // Straight down, the screen is a plain map: halfway to the bottom
        // edge is half of the half-height on the ground.
        let ahead = FollowCamera.lookAhead(distanceM: 1_000, pitchDeg: 0, carAtY: height * 0.75, viewHeight: height)
        let expected = 1_000 * 0.5 * tan(FollowCamera.halfFieldOfViewDeg * .pi / 180)
        XCTAssertEqual(ahead, expected, accuracy: 0.01)
    }

    func testTiltedCameraLooksFurtherAheadThanFlat() {
        let flat = FollowCamera.lookAhead(distanceM: 1_000, pitchDeg: 0, carAtY: height * 0.75, viewHeight: height)
        let tilted = FollowCamera.lookAhead(distanceM: 1_000, pitchDeg: 60, carAtY: height * 0.75, viewHeight: height)
        XCTAssertGreaterThan(tilted, flat)
        // Measured in the simulator: a fifth of the eye distance put the car
        // about three quarters of the way down at 60 degrees.
        XCTAssertEqual(tilted / 1_000, 0.2, accuracy: 0.04)
    }

    func testCarAboveTheMiddleLooksBehindIt() {
        // A sheet covering the bottom half pushes the car up the screen.
        let ahead = FollowCamera.lookAhead(distanceM: 450, pitchDeg: 48, carAtY: height * 0.4, viewHeight: height)
        XCTAssertLessThan(ahead, 0)
    }

    func testDegenerateInputsStayFinite() {
        XCTAssertEqual(FollowCamera.lookAhead(distanceM: 1_000, pitchDeg: 60, carAtY: 100, viewHeight: 0), 0)
        let extreme = FollowCamera.lookAhead(distanceM: 1_000, pitchDeg: 85, carAtY: 0, viewHeight: height)
        XCTAssertTrue(extreme.isFinite)
    }
}
