import Foundation

/// Where to point MapKit's camera so the car lands at a chosen height on
/// screen.
///
/// MapKit's camera is an ordinary perspective camera about 29 degrees tall.
/// It looks at a point on the ground from `distanceM` away, tilted `pitchDeg`
/// from straight down. A point lower on the screen is nearer the camera, and
/// how much nearer depends on the tilt, so the distance to look ahead of the
/// car comes from the angle down to the car's spot on the screen.
public enum FollowCamera {
    public static let halfFieldOfViewDeg = 14.5

    public static func lookAhead(distanceM: Double, pitchDeg: Double, carAtY y: Double, viewHeight height: Double) -> Double {
        guard height > 0, distanceM > 0 else { return 0 }
        let half = height / 2
        let offset = max(-0.85, min(0.85, (y - half) / half))
        let pitch = pitchDeg * .pi / 180
        let below = atan(offset * tan(halfFieldOfViewDeg * .pi / 180))
        // Angle below the horizon of the line from the camera to the car.
        let depression = (.pi / 2 - pitch) + below
        guard depression > 0.02 else { return 0 }
        let eyeHeight = distanceM * cos(pitch)
        let eyeBack = distanceM * sin(pitch)
        return eyeBack - eyeHeight / tan(depression)
    }
}
