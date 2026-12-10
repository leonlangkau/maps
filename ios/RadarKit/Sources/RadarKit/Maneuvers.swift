import Foundation

/// What kind of turn an instruction describes, so the maneuver card can show
/// an arrow without the routing provider having to supply one.
///
/// Apple's directions come as sentences ("Turn left onto Swanston St"), not as
/// typed maneuvers, so this reads the sentence. Anything unrecognised is
/// `.straight`, which is the right fallback for a glyph: an arrow pointing up
/// never sends anyone the wrong way.
public enum ManeuverKind: String, Sendable, CaseIterable {
    case straight
    case left
    case right
    case slightLeft
    case slightRight
    case uTurn
    case roundabout
    case merge
    case exit
    case arrive

    public static func classify(_ instruction: String) -> ManeuverKind {
        let text = instruction.lowercased()
        if text.contains("u-turn") || text.contains("u turn") { return .uTurn }
        if text.hasPrefix("arrive") || text.contains("destination is")
            || text.contains("your destination") || text.hasPrefix("the destination")
            || text.hasPrefix("you have arrived") || text.hasPrefix("prepare to park") {
            return .arrive
        }
        if text.contains("roundabout") || text.contains("rotary") { return .roundabout }
        if text.contains("merge") { return .merge }
        if text.contains("exit") || text.contains("ramp") {
            if text.contains("left") { return .slightLeft }
            if text.contains("right") { return .slightRight }
            return .exit
        }
        let slight = text.contains("slight") || text.contains("keep") || text.contains("bear")
        if text.contains("left") { return slight ? .slightLeft : .left }
        if text.contains("right") { return slight ? .slightRight : .right }
        return .straight
    }

    /// SF Symbol for the maneuver card.
    public var symbolName: String {
        switch self {
        case .straight: return "arrow.up"
        case .left: return "arrow.turn.up.left"
        case .right: return "arrow.turn.up.right"
        case .slightLeft: return "arrow.up.left"
        case .slightRight: return "arrow.up.right"
        case .uTurn: return "arrow.uturn.down"
        case .roundabout: return "arrow.clockwise.circle"
        case .merge: return "arrow.merge"
        case .exit: return "arrow.up.right"
        case .arrive: return "flag.checkered"
        }
    }
}

/// Turns a provider's steps into the shape `RouteTracker` reads.
///
/// The tracker wants each step to be a stretch of road and the maneuver at its
/// *end*, because that is what gets announced as you approach: "in 300 metres,
/// turn left". Providers disagree about which end of a stretch an instruction
/// belongs to:
///
/// - Apple describes each step by the maneuver you reach after driving its
///   distance. Its first step is the start, with no length.
/// - Mapbox, OSRM and Valhalla describe each step by the maneuver at its
///   *start*, then the distance driven after it. Their last step is the
///   arrival, with no length.
///
/// Which one a list follows shows in the data, by which end carries the empty
/// step, so this reads it rather than trusting a flag.
public enum RouteSteps {
    public struct Maneuver: Sendable, Equatable {
        public let instruction: String
        public let distanceM: Double

        public init(instruction: String, distanceM: Double) {
            self.instruction = instruction
            self.distanceM = distanceM
        }
    }

    public enum Convention: Sendable, Equatable {
        /// Drive the distance, then do the instruction (Apple).
        case distanceBefore
        /// Do the instruction, then drive the distance (Mapbox, OSRM, Valhalla).
        case distanceAfter
    }

    /// A step shorter than this is a marker, not a stretch of road.
    static let emptyM = 1.0

    public static func detectConvention(_ maneuvers: [Maneuver]) -> Convention {
        guard maneuvers.count >= 2, let first = maneuvers.first, let last = maneuvers.last else {
            return .distanceBefore
        }
        if first.distanceM < emptyM { return .distanceBefore }
        if last.distanceM < emptyM { return .distanceAfter }
        return .distanceBefore
    }

    /// Steps in approach form: each one a stretch of road, named by what you do
    /// at the end of it. The last one always ends at the destination.
    public static func approachSteps(
        _ maneuvers: [Maneuver],
        arrival: String = "Arrive at your destination",
        convention: Convention? = nil
    ) -> [RouteStep] {
        guard !maneuvers.isEmpty else { return [] }
        switch convention ?? detectConvention(maneuvers) {
        case .distanceBefore: return fromDistanceBefore(maneuvers, arrival: arrival)
        case .distanceAfter: return fromDistanceAfter(maneuvers, arrival: arrival)
        }
    }

    private static func fromDistanceBefore(_ maneuvers: [Maneuver], arrival: String) -> [RouteStep] {
        var steps: [RouteStep] = []
        var pending = 0.0
        for maneuver in maneuvers {
            pending += max(maneuver.distanceM, 0)
            let instruction = maneuver.instruction.trimmingCharacters(in: .whitespacesAndNewlines)
            // An unnamed step, or a zero-length one like Apple's "start" step,
            // is not something to announce. Its distance carries forward.
            guard !instruction.isEmpty, pending >= emptyM else { continue }
            steps.append(step(instruction, pending))
            pending = 0
        }
        return finish(steps, trailing: pending, arrival: arrival)
    }

    private static func fromDistanceAfter(_ maneuvers: [Maneuver], arrival: String) -> [RouteStep] {
        var steps: [RouteStep] = []
        var pending = 0.0
        for index in maneuvers.indices {
            pending += max(maneuvers[index].distanceM, 0)
            guard index + 1 < maneuvers.count else { break }
            let next = maneuvers[index + 1].instruction
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !next.isEmpty, pending >= emptyM else { continue }
            steps.append(step(next, pending))
            pending = 0
        }
        return finish(steps, trailing: pending, arrival: arrival)
    }

    /// Whatever distance is left over belongs to the final stretch, and the
    /// final stretch must end in an arrival so the tracker knows the trip ends.
    private static func finish(_ input: [RouteStep], trailing: Double, arrival: String) -> [RouteStep] {
        var steps = input
        if trailing >= emptyM {
            steps.append(step(arrival, trailing))
        } else if trailing > 0, let last = steps.popLast() {
            steps.append(
                RouteStep(
                    instruction: last.instruction,
                    distanceM: last.distanceM + trailing,
                    durationS: last.durationS,
                    modifier: last.modifier
                )
            )
        }
        if let last = steps.last, ManeuverKind.classify(last.instruction) != .arrive {
            // The provider ended on an ordinary turn. Add a zero-length arrival
            // so "you have arrived" has a step to belong to.
            steps.append(step(arrival, 0))
        }
        return steps
    }

    private static func step(_ instruction: String, _ distance: Double) -> RouteStep {
        RouteStep(
            instruction: instruction,
            distanceM: distance,
            durationS: 0,
            modifier: ManeuverKind.classify(instruction).rawValue
        )
    }

    /// Scale step lengths so they add up to the length of the drawn line.
    ///
    /// The tracker measures progress along the geometry and finds the current
    /// step by adding up step lengths, so the two must agree. Providers round
    /// their step distances, and over a few hundred kilometres the rounding
    /// adds up to a turn announced in the wrong place.
    public static func fitted(_ steps: [RouteStep], toLengthM length: Double) -> [RouteStep] {
        let total = steps.reduce(0) { $0 + $1.distanceM }
        guard total > 0, length > 0 else { return steps }
        let scale = length / total
        return steps.map {
            RouteStep(
                instruction: $0.instruction,
                distanceM: $0.distanceM * scale,
                durationS: $0.durationS,
                modifier: $0.modifier,
                name: $0.name
            )
        }
    }
}

/// Measuring along a route line.
public enum RouteGeometry {
    public static func cumulativeDistances(_ points: [RoutePoint]) -> [Double] {
        guard !points.isEmpty else { return [] }
        var out = [Double](repeating: 0, count: points.count)
        for i in 1..<points.count {
            let a = points[i - 1]
            let b = points[i]
            out[i] = out[i - 1] + Geo.distanceM(a.lat, a.lon, b.lat, b.lon)
        }
        return out
    }

    public static func length(_ points: [RoutePoint]) -> Double {
        cumulativeDistances(points).last ?? 0
    }

    /// The point a given distance along the line, clamped to its ends.
    public static func point(
        atDistance distance: Double, in points: [RoutePoint], cumulative: [Double]
    ) -> RoutePoint? {
        guard let first = points.first, let last = points.last,
              cumulative.count == points.count else { return nil }
        if distance <= 0 { return first }
        guard let total = cumulative.last, distance < total else { return last }

        // Binary search for the segment that contains the distance.
        var low = 0
        var high = cumulative.count - 1
        while high - low > 1 {
            let mid = (low + high) / 2
            if cumulative[mid] <= distance { low = mid } else { high = mid }
        }
        let a = points[low]
        let b = points[high]
        let span = cumulative[high] - cumulative[low]
        let t = span > 0 ? (distance - cumulative[low]) / span : 0
        return RoutePoint(lat: a.lat + (b.lat - a.lat) * t, lon: a.lon + (b.lon - a.lon) * t)
    }

    /// Where each step's maneuver happens: at the end of the step.
    public static func maneuverPoints(steps: [RouteStep], geometry: [RoutePoint]) -> [RoutePoint] {
        let cumulative = cumulativeDistances(geometry)
        var along = 0.0
        return steps.compactMap { step in
            along += step.distanceM
            return point(atDistance: along, in: geometry, cumulative: cumulative)
        }
    }
}

/// Joining two routes end to end, for a fuel stop in the middle of a trip.
public enum RouteJoin {
    /// The second route starts where the first ends, so its first point is
    /// dropped when it duplicates the junction.
    public static func points(_ first: [RoutePoint], _ second: [RoutePoint]) -> [RoutePoint] {
        guard let last = first.last, let head = second.first else { return first + second }
        if Geo.distanceM(last.lat, last.lon, head.lat, head.lon) < 1 {
            return first + second.dropFirst()
        }
        return first + second
    }
}

/// Text for the maneuver card and the ETA bar.
public enum TripFormat {
    private static let posix = Locale(identifier: "en_US_POSIX")

    /// "7:42 pm" in the phone's own locale and time zone.
    public static func arrival(after seconds: Double, from now: Date = Date(), locale: Locale = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        return formatter.string(from: now.addingTimeInterval(seconds))
    }

    /// Distance to the next turn. Finer than the trip distance, because the
    /// last hundred metres before a turn are when it matters most.
    public static func maneuverDistance(_ metres: Double) -> String {
        let m = max(metres, 0)
        if m < 100 { return "\(Int((m / 10).rounded()) * 10) m" }
        if m < 1_000 { return "\(Int((m / 50).rounded()) * 50) m" }
        let km = m / 1_000
        if km < 10 { return String(format: "%.1f km", locale: posix, km) }
        return "\(Int(km.rounded())) km"
    }

    /// Distance left in the trip.
    public static func tripDistance(_ metres: Double) -> String {
        let m = max(metres, 0)
        if m < 1_000 { return "\(Int((m / 50).rounded()) * 50) m" }
        let km = m / 1_000
        if km < 100 { return String(format: "%.1f km", locale: posix, km) }
        return "\(Int(km.rounded())) km"
    }

    /// "18 min", "1 hr 5 min".
    public static func duration(_ seconds: Double) -> String {
        let minutes = max(Int((seconds / 60).rounded()), 1)
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60
        let rest = minutes % 60
        return rest == 0 ? "\(hours) hr" : "\(hours) hr \(rest) min"
    }
}

/// Drives a pretend car along a line, for the demo drive and for testing the
/// app without leaving the house.
public struct DriveSimulator: Sendable {
    public let points: [RoutePoint]
    private let cumulative: [Double]
    public let lengthM: Double

    public init(points: [RoutePoint]) {
        self.points = points
        cumulative = RouteGeometry.cumulativeDistances(points)
        lengthM = cumulative.last ?? 0
    }

    public struct Sample: Sendable, Equatable {
        public let lat: Double
        public let lon: Double
        public let courseDeg: Double
    }

    /// Where the car is after `distance` metres, and which way it points.
    public func sample(atDistance distance: Double) -> Sample? {
        guard points.count >= 2,
              let here = RouteGeometry.point(atDistance: distance, in: points, cumulative: cumulative)
        else { return nil }
        // Course from a point a little behind to a little ahead, so a vertex
        // does not snap the heading round.
        let behind = RouteGeometry.point(atDistance: max(distance - 15, 0), in: points, cumulative: cumulative) ?? here
        let ahead = RouteGeometry.point(atDistance: min(distance + 15, lengthM), in: points, cumulative: cumulative) ?? here
        let course = Geo.bearingDeg(behind.lat, behind.lon, ahead.lat, ahead.lon)
        return Sample(lat: here.lat, lon: here.lon, courseDeg: course)
    }
}
