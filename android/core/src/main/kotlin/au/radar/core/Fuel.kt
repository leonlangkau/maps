package au.radar.core

import kotlinx.serialization.Serializable

/**
 * Cheapest fuel on the way: the models, the driver's fuel preferences, and the
 * hand-off to Waze or Google Maps.
 *
 * The ranking itself happens on the Worker, against the route the app is
 * already drawing, so this side stays a thin typed wrapper like the rest of
 * the API.
 */

/** Codes the Worker uses for every state. Labels are what the chips show. */
enum class FuelType(val code: String, val label: String) {
    U91("U91", "91"),
    E10("E10", "E10"),
    P95("P95", "95"),
    P98("P98", "98"),
    DSL("DSL", "Diesel"),
    PDSL("PDSL", "Prem diesel"),
    LPG("LPG", "LPG"),
    E85("E85", "E85"),
    ;

    companion object {
        fun fromCode(code: String): FuelType = entries.firstOrNull { it.code == code } ?: P95
    }
}

enum class Amenity(val code: String, val label: String) {
    TOILETS("toilets", "Toilets"),
    SHOP("shop", "Shop"),
    FOOD("food", "Food"),
    CAR_WASH("car_wash", "Car wash"),
    AIR("air", "Air"),
    ATM("atm", "ATM"),
    EV("ev", "EV charging"),
}

enum class Avoid(val code: String, val label: String) {
    TOLLS("tolls", "Tolls"),
    MOTORWAYS("motorways", "Motorways"),
    FERRIES("ferries", "Ferries"),
}

/** Where a chosen servo is handed off to for turn-by-turn. */
enum class NavApp(val label: String) { IN_APP("Radar"), WAZE("Waze"), GOOGLE_MAPS("Google Maps") }

/**
 * The driver's fuel and routing preferences. Defaults suit a 3.0 flat-six on
 * premium: 95, a 50 litre fill, 10.5 L/100 km, no more than 3 km out of the way.
 */
@Serializable
data class FuelSettings(
    val fuel: String = FuelType.P95.code,
    val maxDetourKm: Double = 3.0,
    val fillLitres: Double = 50.0,
    val litresPer100km: Double = 10.5,
    /** Dollars an hour of detour is worth. 0 counts only the fuel burnt getting there. */
    val valuePerHour: Double = 0.0,
    val brands: List<String> = emptyList(),
    val excludeBrands: List<String> = emptyList(),
    val openNow: Boolean = true,
    val amenities: List<String> = emptyList(),
    /** Hide prices older than this. Victoria's are already 24 h behind, so not tighter than 48. */
    val maxAgeHours: Double? = 72.0,
    val avoid: List<String> = emptyList(),
    val navApp: NavApp = NavApp.WAZE,
) {
    val fuelType: FuelType get() = FuelType.fromCode(fuel)
}

@Serializable
data class FuelStation(
    val id: String,
    val name: String,
    val brand: String? = null,
    val address: String? = null,
    val state: String,
    val lat: Double,
    val lon: Double,
    val fuel: String,
    /** Cents per litre. */
    val price: Double,
    val available: Boolean = true,
    val priceUpdatedAt: Long,
    /** Null when the hours are not known. */
    val open: Boolean? = null,
    val hours: String? = null,
    val amenities: List<String> = emptyList(),
    val offRouteM: Double = 0.0,
    val alongKm: Double = 0.0,
    val detourKm: Double = 0.0,
    val detourMin: Double = 0.0,
    /** Dollars for the fill plus the detour. */
    val stopCost: Double = 0.0,
    /** Dollars saved against the typical price along the route, after the detour. */
    val savings: Double = 0.0,
)

@Serializable
data class FuelResult(
    val fuel: String,
    val fuelLabel: String = "",
    val medianPrice: Double? = null,
    val considered: Int = 0,
    val stations: List<FuelStation> = emptyList(),
    val notes: List<String> = emptyList(),
    val attribution: List<String> = emptyList(),
    val geometry: String? = null,
)

@Serializable
data class FuelBrand(val brand: String, val stations: Int)

@Serializable
data class FuelBrands(val brands: List<FuelBrand> = emptyList())

/** The body of POST /v1/fuel/route. */
@Serializable
data class FuelRouteRequest(
    val geometry: String? = null,
    val from: String? = null,
    val to: String? = null,
    val avoid: List<String> = emptyList(),
    val fuel: String,
    val maxDetourKm: Double,
    val fillLitres: Double,
    val litresPer100km: Double,
    val valuePerHour: Double,
    val withinKm: Double? = null,
    val brands: List<String>,
    val excludeBrands: List<String>,
    val openNow: Boolean,
    val amenities: List<String>,
    val maxAgeHours: Double?,
    val limit: Int = 15,
) {
    companion object {
        fun from(
            settings: FuelSettings,
            geometry: String?,
            withinKm: Double? = null,
        ) = FuelRouteRequest(
            geometry = geometry,
            avoid = settings.avoid,
            fuel = settings.fuel,
            maxDetourKm = settings.maxDetourKm,
            fillLitres = settings.fillLitres,
            litresPer100km = settings.litresPer100km,
            valuePerHour = settings.valuePerHour,
            withinKm = withinKm,
            brands = settings.brands,
            excludeBrands = settings.excludeBrands,
            openNow = settings.openNow,
            amenities = settings.amenities,
            maxAgeHours = settings.maxAgeHours,
        )
    }
}

/**
 * Deep links into the big navigation apps.
 *
 * Waze takes one destination and nothing else, so a fuel stop goes to Waze as
 * the destination itself; the driver carries on from the servo. Google Maps
 * takes the real destination with the servo as a waypoint, so the trip keeps
 * its shape. On Android the google.navigation intent also carries avoid flags;
 * the web URL form (used on iOS) has no avoid parameter, so Google's own
 * route options apply there.
 */
object NavHandoff {
    data class Point(val lat: Double, val lon: Double)

    private fun fmt(v: Double): String = "%.6f".format(java.util.Locale.ROOT, v)

    fun waze(stop: Point): String =
        "https://waze.com/ul?ll=${fmt(stop.lat)},${fmt(stop.lon)}&navigate=yes"

    /** Works on both platforms: opens the app when installed, the web otherwise. */
    fun googleMapsUrl(stop: Point, destination: Point?): String {
        val base = "https://www.google.com/maps/dir/?api=1&travelmode=driving&dir_action=navigate"
        return if (destination == null) {
            "$base&destination=${fmt(stop.lat)},${fmt(stop.lon)}"
        } else {
            "$base&destination=${fmt(destination.lat)},${fmt(destination.lon)}" +
                "&waypoints=${fmt(stop.lat)},${fmt(stop.lon)}"
        }
    }

    /**
     * Android's turn-by-turn intent. It has no waypoints, so it goes to the stop,
     * but it does honour avoid: t tolls, h highways, f ferries.
     */
    fun googleNavigationIntent(stop: Point, avoid: List<Avoid>): String {
        val flags = avoid.joinToString("") {
            when (it) {
                Avoid.TOLLS -> "t"
                Avoid.MOTORWAYS -> "h"
                Avoid.FERRIES -> "f"
            }
        }
        val avoidParam = if (flags.isEmpty()) "" else "&avoid=$flags"
        return "google.navigation:q=${fmt(stop.lat)},${fmt(stop.lon)}&mode=d$avoidParam"
    }
}

/** "$1.23 saved" style text, shared by both platforms' list rows. */
object FuelFormat {
    fun price(cents: Double): String = "%.1f".format(java.util.Locale.ROOT, cents)

    fun savings(dollars: Double): String = when {
        dollars >= 0.5 -> "Saves $%.2f".format(java.util.Locale.ROOT, dollars)
        dollars <= -0.5 -> "$%.2f dearer".format(java.util.Locale.ROOT, -dollars)
        else -> "About average"
    }

    fun detour(station: FuelStation): String = when {
        station.detourKm <= 0.0 -> "On route"
        else -> "+%.1f km, %d min".format(
            java.util.Locale.ROOT,
            station.detourKm,
            station.detourMin.toInt().coerceAtLeast(1),
        )
    }

    /** "2 h ago", "yesterday": a VIC price is always a day old and should look it. */
    fun age(updatedAt: Long, now: Long): String {
        val hours = ((now - updatedAt) / 3_600_000L).coerceAtLeast(0)
        return when {
            hours < 1 -> "just now"
            hours < 24 -> "$hours h ago"
            hours < 48 -> "yesterday"
            else -> "${hours / 24} days ago"
        }
    }
}
