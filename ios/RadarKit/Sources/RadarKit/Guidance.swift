import Foundation

/// How urgent a turn announcement is. Later bands outrank earlier ones.
public enum GuidanceBand: Int, Comparable, Sendable, CaseIterable {
    /// A heads-up a couple of kilometres out, on fast roads only.
    case early = 0
    /// "In 300 metres, turn left."
    case prepare = 1
    /// "Turn left." Said as the turn arrives.
    case now = 2

    public static func < (lhs: GuidanceBand, rhs: GuidanceBand) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

public struct GuidancePrompt: Equatable, Sendable {
    public let band: GuidanceBand
    public let text: String
}

/// Which turns have been announced, remembered by where they are rather than
/// by step number.
///
/// A route refreshed for traffic, or rebuilt after a wrong turn, numbers its
/// steps from zero again. Remembering positions means the turn you are about
/// to make is not announced a second time just because the list changed.
public struct GuidanceMemory: Sendable {
    private struct Entry: Sendable {
        let lat: Double
        let lon: Double
        let band: GuidanceBand
    }

    private var entries: [Entry] = []

    /// Two maneuvers closer than this are treated as the same one.
    public static let sameManeuverM = 40.0

    public init() {}

    public func highestBand(near point: RoutePoint) -> GuidanceBand? {
        entries
            .filter { Geo.distanceM($0.lat, $0.lon, point.lat, point.lon) <= Self.sameManeuverM }
            .map(\.band)
            .max()
    }

    public mutating func remember(_ band: GuidanceBand, at point: RoutePoint) {
        entries.append(Entry(lat: point.lat, lon: point.lon, band: band))
        if entries.count > 64 { entries.removeFirst(entries.count - 64) }
    }

    public mutating func reset() {
        entries.removeAll()
    }
}

/// When to say each turn, and what to say.
///
/// The bands are lead *times* turned into distances at the current speed, the
/// same idea as the alert engine: twenty seconds of warning is three hundred
/// metres in town and six hundred on a motorway. Each turn is said at most
/// once per band, and reaching a later band silences the earlier ones, so a
/// short street gets one "turn left" rather than three overlapping prompts.
public enum Guidance {

    public struct Thresholds: Equatable, Sendable {
        public let earlyM: Double?
        public let prepareM: Double
        public let nowM: Double
    }

    public static func thresholds(speedMps: Double) -> Thresholds {
        let v = max(speedMps, 0)
        let now = min(max(v * 7, 40), 250)
        let prepare = min(max(v * 22, 250), 1_000)
        // Around 70 km/h and up, an extra heads-up a couple of kilometres out,
        // which is how far ahead you need to know about a motorway exit.
        let early: Double? = v >= 19 ? 2_000 : nil
        return Thresholds(earlyM: early, prepareM: prepare, nowM: now)
    }

    public static func band(distanceM: Double, thresholds t: Thresholds) -> GuidanceBand? {
        if distanceM <= t.nowM { return .now }
        if distanceM <= t.prepareM { return .prepare }
        // The early prompt only makes sense well clear of the prepare one;
        // otherwise the two run into each other.
        if let early = t.earlyM, distanceM <= early, distanceM > t.prepareM + 300 { return .early }
        return nil
    }

    /// The prompt due now for the maneuver ahead, or nil for silence.
    public static func prompt(
        progress: RouteProgress,
        speedMps: Double,
        maneuverPoint: RoutePoint,
        memory: GuidanceMemory
    ) -> GuidancePrompt? {
        guard let step = progress.currentStep else { return nil }
        let instruction = step.instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !instruction.isEmpty else { return nil }

        guard let band = band(
            distanceM: progress.distanceToManeuverM,
            thresholds: thresholds(speedMps: speedMps)
        ) else { return nil }

        if let spoken = memory.highestBand(near: maneuverPoint), spoken >= band { return nil }

        return GuidancePrompt(
            band: band,
            text: text(
                band: band,
                instruction: instruction,
                distanceM: progress.distanceToManeuverM,
                next: progress.nextStep
            )
        )
    }

    /// The sentence for a band. A second turn hard on the heels of the first
    /// is chained on, the way a passenger reading the map would say it.
    public static func text(
        band: GuidanceBand,
        instruction: String,
        distanceM: Double,
        next: RouteStep?
    ) -> String {
        var sentence: String
        switch band {
        case .now:
            sentence = instruction
        case .prepare, .early:
            sentence = "In \(spokenDistance(distanceM)), \(lowerFirst(instruction))"
        }

        if band != .early, let next, next.distanceM < 150 {
            let nextInstruction = next.instruction.trimmingCharacters(in: .whitespacesAndNewlines)
            if !nextInstruction.isEmpty, ManeuverKind.classify(nextInstruction) != .straight {
                sentence += ", then \(lowerFirst(nextInstruction))"
            }
        }
        return sentence
    }

    /// Distances the way a person says them before a turn.
    public static func spokenDistance(_ metres: Double) -> String {
        let m = max(metres, 0)
        if m < 100 { return "\(max(Int((m / 10).rounded()) * 10, 10)) metres" }
        if m < 300 { return "\(Int((m / 50).rounded()) * 50) metres" }
        if m < 950 { return "\(Int((m / 100).rounded()) * 100) metres" }
        let km = (m / 500).rounded() / 2
        if km == 1 { return "1 kilometre" }
        if km == km.rounded() { return "\(Int(km)) kilometres" }
        return String(format: "%.1f kilometres", locale: Locale(identifier: "en_US_POSIX"), km)
    }

    /// The trip is over once the car is this close to the end of the line.
    public static let arrivalM = 35.0

    public static func hasArrived(_ progress: RouteProgress) -> Bool {
        progress.distanceRemainingM <= arrivalM
    }

    static func lowerFirst(_ text: String) -> String {
        guard let first = text.first else { return text }
        // Leave acronyms and road numbers alone: "M1 ..." stays "M1".
        let second = text.dropFirst().first
        if let second, second.isUppercase || second.isNumber { return text }
        return first.lowercased() + text.dropFirst()
    }
}

/// Decides when a wrong turn is real enough to ask for a new route.
///
/// One bad fix should never trigger it: GPS wanders under bridges and between
/// tall buildings. So it takes several off-route fixes in a row, each one
/// accurate enough to believe, while actually moving, and then a cooldown so a
/// car park does not become a request a second.
public struct RerouteGate: Sendable {
    public var requiredFixes = 3
    public var maxAccuracyM = 35.0
    public var minSpeedMps = 1.5
    public var cooldownMs: Int64 = 15_000
    /// Before the car has been on the line at all (leaving a driveway or a car
    /// park), be much more patient.
    public var notJoinedThresholdM = 200.0

    private var offRouteFixes = 0
    private var lastRerouteMs: Int64?
    public private(set) var joined = false

    public init() {}

    public mutating func shouldReroute(
        progress: RouteProgress,
        accuracyM: Double,
        speedMps: Double,
        nowMs: Int64
    ) -> Bool {
        let threshold = joined
            ? max(RouteTracker.offRouteThresholdM, accuracyM * 1.5)
            : notJoinedThresholdM
        let off = progress.offRouteByM > threshold

        if !off {
            if progress.offRouteByM <= RouteTracker.offRouteThresholdM { joined = true }
            offRouteFixes = 0
            return false
        }
        guard accuracyM <= maxAccuracyM, speedMps >= minSpeedMps else { return false }

        offRouteFixes += 1
        guard offRouteFixes >= requiredFixes else { return false }
        if let last = lastRerouteMs, nowMs - last < cooldownMs { return false }

        lastRerouteMs = nowMs
        offRouteFixes = 0
        joined = false
        return true
    }

    /// A new route has been adopted: start counting afresh.
    public mutating func reset() {
        offRouteFixes = 0
        joined = false
    }
}
