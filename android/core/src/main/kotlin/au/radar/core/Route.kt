package au.radar.core

import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.sqrt

@kotlinx.serialization.Serializable
data class RoutePoint(val lat: Double, val lon: Double)

/**
 * Google's encoded-polyline format, which is what both Mapbox Directions and
 * Valhalla return. Precision 6 is the default here because that is what the
 * Worker asks Mapbox for; precision 5 is the older convention and still turns
 * up in third-party data.
 */
object Polyline {

    fun decode(encoded: String, precision: Int = 6): List<RoutePoint> {
        if (encoded.isEmpty()) return emptyList()

        val factor = Math.pow(10.0, precision.toDouble())
        val points = ArrayList<RoutePoint>(encoded.length / 4)
        var index = 0
        var lat = 0
        var lon = 0

        while (index < encoded.length) {
            val dLat = readVarint(encoded, index) ?: break
            index = dLat.second
            lat += dLat.first

            val dLon = readVarint(encoded, index) ?: break
            index = dLon.second
            lon += dLon.first

            points.add(RoutePoint(lat / factor, lon / factor))
        }
        return points
    }

    /** The inverse of [decode]: how the fuel search sends the route still ahead. */
    fun encode(points: List<RoutePoint>, precision: Int = 6): String {
        val factor = Math.pow(10.0, precision.toDouble())
        val out = StringBuilder(points.size * 8)
        var prevLat = 0L
        var prevLon = 0L
        for (p in points) {
            val lat = Math.round(p.lat * factor)
            val lon = Math.round(p.lon * factor)
            writeVarint(out, lat - prevLat)
            writeVarint(out, lon - prevLon)
            prevLat = lat
            prevLon = lon
        }
        return out.toString()
    }

    private fun writeVarint(out: StringBuilder, delta: Long) {
        var v = if (delta < 0) (delta shl 1).inv() else delta shl 1
        while (v >= 0x20) {
            out.append(((0x20 or (v and 0x1f).toInt()) + 63).toChar())
            v = v shr 5
        }
        out.append((v.toInt() + 63).toChar())
    }

    /** Returns the decoded delta and the next index, or null on a truncated string. */
    private fun readVarint(encoded: String, start: Int): Pair<Int, Int>? {
        var index = start
        var shift = 0
        var result = 0
        var byte: Int

        do {
            if (index >= encoded.length) return null
            byte = encoded[index++].code - 63
            result = result or ((byte and 0x1f) shl shift)
            shift += 5
        } while (byte >= 0x20)

        // The low bit is the sign, inverted for negatives.
        val delta = if (result and 1 != 0) (result shr 1).inv() else result shr 1
        return delta to index
    }
}

/** Where the car is along the route, and whether it is still on it. */
data class RouteProgress(
    /** The position snapped onto the route line. */
    val snappedLat: Double,
    val snappedLon: Double,
    val distanceAlongM: Double,
    val distanceRemainingM: Double,
    val durationRemainingS: Double,
    /** How far the car is from the line. Large values mean a wrong turn. */
    val offRouteByM: Double,
    val isOffRoute: Boolean,
    val stepIndex: Int,
    val distanceToManeuverM: Double,
    val currentStep: RouteStep?,
    val nextStep: RouteStep?,
)

/**
 * Tracks a car against a route.
 *
 * Every tick projects the car onto every segment and takes the nearest. A
 * windowed search around the previous position would be cheaper, but a full
 * scan is a few thousand floating-point operations once a second — nothing on
 * a phone — and it handles the cases a window gets wrong: a U-turn, a route
 * that doubles back on itself, or a GPS fix that jumps after a tunnel.
 */
object RouteTracker {

    /** Beyond this from the line, treat it as a wrong turn rather than GPS noise. */
    const val OFF_ROUTE_THRESHOLD_M = 50.0

    private const val METRES_PER_DEGREE = 111_194.926

    fun progress(
        geometry: List<RoutePoint>,
        steps: List<RouteStep>,
        lat: Double,
        lon: Double,
        totalDurationS: Double = 0.0,
    ): RouteProgress? {
        if (geometry.size < 2) return null

        // Cumulative distance to each vertex, measured the same way the route's
        // own distances are: great-circle between consecutive points.
        val cumulative = DoubleArray(geometry.size)
        for (i in 1 until geometry.size) {
            val a = geometry[i - 1]
            val b = geometry[i]
            cumulative[i] = cumulative[i - 1] + Geo.distanceM(a.lat, a.lon, b.lat, b.lon)
        }
        val total = cumulative[geometry.size - 1]

        var bestDistance = Double.MAX_VALUE
        var bestAlong = 0.0
        var bestLat = geometry[0].lat
        var bestLon = geometry[0].lon

        for (i in 0 until geometry.size - 1) {
            val a = geometry[i]
            val b = geometry[i + 1]
            val projection = projectOntoSegment(lat, lon, a, b)

            if (projection.distanceM < bestDistance) {
                bestDistance = projection.distanceM
                bestLat = projection.lat
                bestLon = projection.lon
                bestAlong = cumulative[i] +
                    projection.t * (cumulative[i + 1] - cumulative[i])
            }
        }

        val along = bestAlong.coerceIn(0.0, total)
        val remaining = (total - along).coerceAtLeast(0.0)

        // Walk the step distances to find which one we are inside.
        var stepIndex = 0
        var stepEnd = 0.0
        for ((i, step) in steps.withIndex()) {
            stepEnd += step.distanceM
            stepIndex = i
            if (along < stepEnd) break
        }
        val toManeuver = (stepEnd - along).coerceAtLeast(0.0)

        return RouteProgress(
            snappedLat = bestLat,
            snappedLon = bestLon,
            distanceAlongM = along,
            distanceRemainingM = remaining,
            // Assume an even pace across the route: good enough for an ETA that
            // is refreshed every time the route is refetched.
            durationRemainingS = if (total > 0) totalDurationS * (remaining / total) else 0.0,
            offRouteByM = bestDistance,
            isOffRoute = bestDistance > OFF_ROUTE_THRESHOLD_M,
            stepIndex = stepIndex,
            distanceToManeuverM = toManeuver,
            currentStep = steps.getOrNull(stepIndex),
            nextStep = steps.getOrNull(stepIndex + 1),
        )
    }

    /** Where a point sits relative to a polyline. */
    data class OnLine(
        /** Distance from the start of the line to the projected point. */
        val alongM: Double,
        /** Perpendicular distance from the line. */
        val offM: Double,
    )

    /**
     * Project any point onto a polyline. Used by the alert engine to ask how
     * far ahead a threat is *along the road*, which is the only measure that
     * stays right around a bend.
     */
    fun locate(geometry: List<RoutePoint>, lat: Double, lon: Double): OnLine? {
        if (geometry.size < 2) return null

        var cumulative = 0.0
        var bestOff = Double.MAX_VALUE
        var bestAlong = 0.0

        for (i in 0 until geometry.size - 1) {
            val a = geometry[i]
            val b = geometry[i + 1]
            val segment = Geo.distanceM(a.lat, a.lon, b.lat, b.lon)
            val projection = projectOntoSegment(lat, lon, a, b)

            if (projection.distanceM < bestOff) {
                bestOff = projection.distanceM
                bestAlong = cumulative + projection.t * segment
            }
            cumulative += segment
        }
        return OnLine(alongM = bestAlong, offM = bestOff)
    }

    /**
     * The next [lengthM] of route starting from the car's position on it.
     *
     * The first point is the car snapped onto the line, so distances measured
     * against the result are distances from the car, and anything with a
     * positive along-value is genuinely in front.
     */
    fun aheadSlice(
        geometry: List<RoutePoint>,
        lat: Double,
        lon: Double,
        lengthM: Double = 6_000.0,
    ): List<RoutePoint> {
        if (geometry.size < 2) return emptyList()

        var bestOff = Double.MAX_VALUE
        var bestIndex = 0
        var bestPoint = geometry[0]

        for (i in 0 until geometry.size - 1) {
            val projection = projectOntoSegment(lat, lon, geometry[i], geometry[i + 1])
            if (projection.distanceM < bestOff) {
                bestOff = projection.distanceM
                bestIndex = i
                bestPoint = RoutePoint(projection.lat, projection.lon)
            }
        }

        val slice = ArrayList<RoutePoint>()
        slice.add(bestPoint)
        var travelled = 0.0
        var previous = bestPoint

        for (i in bestIndex + 1 until geometry.size) {
            val point = geometry[i]
            travelled += Geo.distanceM(previous.lat, previous.lon, point.lat, point.lon)
            slice.add(point)
            previous = point
            if (travelled >= lengthM) break
        }
        return if (slice.size >= 2) slice else emptyList()
    }

    private data class Projection(val lat: Double, val lon: Double, val t: Double, val distanceM: Double)

    /**
     * Projects a point onto one segment using a local flat-earth approximation.
     *
     * Over a segment of a few hundred metres the curvature error is far below
     * GPS accuracy, and it turns the projection into simple two-dimensional
     * vector arithmetic instead of spherical trigonometry.
     */
    private fun projectOntoSegment(
        lat: Double,
        lon: Double,
        a: RoutePoint,
        b: RoutePoint,
    ): Projection {
        val cosLat = cos(Math.toRadians(a.lat))

        val ax = 0.0
        val ay = 0.0
        val bx = (b.lon - a.lon) * METRES_PER_DEGREE * cosLat
        val by = (b.lat - a.lat) * METRES_PER_DEGREE
        val px = (lon - a.lon) * METRES_PER_DEGREE * cosLat
        val py = (lat - a.lat) * METRES_PER_DEGREE

        val dx = bx - ax
        val dy = by - ay
        val lengthSquared = dx * dx + dy * dy

        // A zero-length segment (duplicate vertices) degenerates to its endpoint.
        val t = if (lengthSquared < 1e-9) {
            0.0
        } else {
            (((px - ax) * dx + (py - ay) * dy) / lengthSquared).coerceIn(0.0, 1.0)
        }

        val closestX = ax + t * dx
        val closestY = ay + t * dy
        val distance = sqrt((px - closestX) * (px - closestX) + (py - closestY) * (py - closestY))

        return Projection(
            lat = a.lat + (closestY / METRES_PER_DEGREE),
            lon = a.lon + (closestX / (METRES_PER_DEGREE * cosLat)),
            t = t,
            distanceM = distance,
        )
    }

    /**
     * Which of these threats sit on this route.
     *
     * This is what lets the route picker say something Google Maps will not:
     * "four minutes longer, two fewer cameras". Comparing alternatives on
     * duration alone throws away the one axis this app knows about.
     *
     * A bounding-box pass runs first, because the country-wide camera bundle is
     * thousands of points and all but a handful are nowhere near any given
     * route. Only the survivors are projected onto the line.
     */
    fun threatsOn(
        geometry: List<RoutePoint>,
        threats: List<Threat>,
        corridorM: Double = AlertEngine.ROUTE_CORRIDOR_M,
    ): List<Threat> {
        if (geometry.size < 2 || threats.isEmpty()) return emptyList()

        var minLat = Double.MAX_VALUE
        var maxLat = -Double.MAX_VALUE
        var minLon = Double.MAX_VALUE
        var maxLon = -Double.MAX_VALUE
        for (point in geometry) {
            if (point.lat < minLat) minLat = point.lat
            if (point.lat > maxLat) maxLat = point.lat
            if (point.lon < minLon) minLon = point.lon
            if (point.lon > maxLon) maxLon = point.lon
        }

        // Pad the box by the corridor so a threat just outside the extreme
        // vertices is not discarded before it can be measured properly.
        val padLat = corridorM / 111_194.926
        val padLon = padLat / cos(Math.toRadians((minLat + maxLat) / 2)).coerceAtLeast(0.01)

        return threats.filter { threat ->
            threat.lat in (minLat - padLat)..(maxLat + padLat) &&
                threat.lon in (minLon - padLon)..(maxLon + padLon)
        }.filter { threat ->
            val found = locate(geometry, threat.lat, threat.lon)
            found != null && found.offM <= corridorM
        }
    }

    /** A run of route with one traffic level, ready to draw as one line. */
    data class CongestionSpan(val points: List<RoutePoint>, val level: String)

    /**
     * Split a route into runs of equal traffic level.
     *
     * Consecutive spans share their boundary point, so the drawn line has no
     * gaps where the colour changes. A provider with no live traffic sends an
     * empty array, which yields one unknown span covering the whole route — the
     * apps then draw a single flat colour rather than nothing.
     */
    fun congestionSpans(
        geometry: List<RoutePoint>,
        congestion: List<String>,
    ): List<CongestionSpan> {
        if (geometry.size < 2) return emptyList()

        // The contract is one entry per segment. Anything else is a provider
        // mismatch we cannot interpret, so fall back rather than guess.
        if (congestion.size != geometry.size - 1) {
            return listOf(CongestionSpan(geometry, "unknown"))
        }

        val spans = ArrayList<CongestionSpan>()
        var runStart = 0
        for (i in congestion.indices) {
            val isLast = i == congestion.size - 1
            if (isLast || congestion[i + 1] != congestion[i]) {
                spans.add(
                    CongestionSpan(
                        points = geometry.subList(runStart, i + 2).toList(),
                        level = congestion[i],
                    ),
                )
                runStart = i + 1
            }
        }
        return spans
    }

    /** Seconds traffic is currently adding to a route, floored at zero. */
    fun trafficDelayS(option: RouteOption): Double =
        (option.durationS - option.durationFreeFlowS).coerceAtLeast(0.0)

    /**
     * How much traffic is costing, in the words a driver would use. Null when
     * the delay is small enough not to be worth mentioning.
     */
    fun describeTraffic(option: RouteOption): String? {
        val delay = trafficDelayS(option)
        if (delay < 60) return null
        return "${formatDuration(delay)} of traffic"
    }

    /** A one-line summary of what a route will put in front of you. */
    fun describeThreats(threats: List<Threat>): String? {
        val cameras = threats.count { it.isCamera }
        val hazards = threats.size - cameras
        val parts = buildList {
            if (cameras > 0) add(if (cameras == 1) "1 camera" else "$cameras cameras")
            if (hazards > 0) add(if (hazards == 1) "1 hazard" else "$hazards hazards")
        }
        return parts.joinToString(", ").ifEmpty { null }
    }

    /** "In 400 metres, turn left" — the phrasing a person expects to hear. */
    fun maneuverPrompt(progress: RouteProgress): String? {
        val step = progress.currentStep ?: return null
        val instruction = step.instruction.ifBlank { return null }
        val distance = progress.distanceToManeuverM
        return when {
            distance < 30 -> instruction
            else -> "In ${AlertEngine.spokenDistance(distance)}, ${instruction.replaceFirstChar { it.lowercase() }}"
        }
    }

    /** Formats a remaining duration the way an ETA strip reads. */
    fun formatDuration(seconds: Double): String {
        val totalMinutes = (seconds / 60).toInt()
        if (totalMinutes < 60) return "$totalMinutes min"
        val hours = totalMinutes / 60
        val minutes = totalMinutes % 60
        return if (minutes == 0) "$hours hr" else "$hours hr $minutes min"
    }

    /** Formats a remaining distance for the ETA strip. */
    fun formatDistance(metres: Double): String {
        if (metres < 1_000) return "${(metres / 100).toInt() * 100} m"
        val km = metres / 1_000
        return if (km < 10) String.format("%.1f km", km) else "${km.toInt()} km"
    }
}
