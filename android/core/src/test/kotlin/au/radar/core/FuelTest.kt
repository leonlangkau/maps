package au.radar.core

import kotlin.test.Test
import kotlin.test.assertContains
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue
import kotlinx.coroutines.runBlocking

private class RecordingTransport(private val body: String) : HttpTransport {
    val requests = mutableListOf<Triple<String, String, String?>>()

    override suspend fun get(url: String, headers: Map<String, String>): HttpReply {
        requests += Triple("GET", url, null)
        return HttpReply(200, body)
    }

    override suspend fun send(
        method: String,
        url: String,
        headers: Map<String, String>,
        body: String?,
    ): HttpReply {
        requests += Triple(method, url, body)
        return HttpReply(200, this.body)
    }
}

class FuelTest {
    private val sample = """
        {"fuel":"P95","fuelLabel":"Premium 95","medianPrice":205.9,"considered":4,
         "stations":[{"id":"VIC:1","name":"Shell Kew","brand":"Shell","state":"VIC",
           "lat":-37.8,"lon":145.03,"fuel":"P95","price":199.9,"priceUpdatedAt":1765328400000,
           "open":true,"amenities":["toilets"],"offRouteM":420,"alongKm":12.3,
           "detourKm":1.2,"detourMin":2,"stopCost":100.2,"savings":2.4,"newField":1}],
         "notes":["Victorian prices are published 24 hours after the servo reports them."],
         "attribution":["Service Victoria Fair Fuel (24 h delayed)"]}
    """.trimIndent()

    private fun api(t: HttpTransport) = RadarApi("https://radar.example.com", "tok", "dev-12345", t)

    @Test
    fun `fuel on route posts the geometry and preferences`() = runBlocking {
        val t = RecordingTransport(sample)
        val settings = FuelSettings(brands = listOf("Shell"), avoid = listOf("tolls"))
        val result = api(t).fuelOnRoute(FuelRouteRequest.from(settings, "abc123"))

        val (method, url, body) = t.requests.single()
        assertEquals("POST", method)
        assertContains(url, "/v1/fuel/route")
        assertContains(body!!, "\"geometry\":\"abc123\"")
        assertContains(body, "\"fuel\":\"P98\"")
        assertContains(body, "\"brands\":[\"Shell\"]")
        assertEquals(199.9, result.stations.single().price)
        assertEquals(true, result.stations.single().open)
    }

    @Test
    fun `fuel near carries filters in the query`() = runBlocking {
        val t = RecordingTransport(sample)
        api(t).fuelNear(-37.8, 145.0, 5.0, FuelSettings(amenities = listOf("toilets", "air")))
        val url = t.requests.single().second
        assertContains(url, "/v1/fuel/near?lat=-37.8&lon=145.0&radiusKm=5.0&fuel=P98")
        assertContains(url, "amenities=toilets,air")
    }

    @Test
    fun `route carries avoid and a fuel stop`() = runBlocking {
        val t = RecordingTransport("""{"provider":"mapbox","routes":[]}""")
        api(t).route(-37.8, 144.9, -38.1, 145.3, avoid = listOf("tolls", "motorways"), via = listOf(-37.9 to 145.0))
        val url = t.requests.single().second
        assertContains(url, "&avoid=tolls,motorways")
        assertContains(url, "&via=145.0,-37.9")
    }

    @Test
    fun `waze gets the servo as its destination`() {
        assertEquals(
            "https://waze.com/ul?ll=-37.800000,145.030000&navigate=yes",
            NavHandoff.waze(NavHandoff.Point(-37.8, 145.03)),
        )
    }

    @Test
    fun `google maps keeps the trip and adds the servo as a waypoint`() {
        val url = NavHandoff.googleMapsUrl(
            NavHandoff.Point(-37.8, 145.03),
            NavHandoff.Point(-38.1, 145.3),
        )
        assertContains(url, "destination=-38.100000,145.300000")
        assertContains(url, "waypoints=-37.800000,145.030000")
        assertFalse(NavHandoff.googleMapsUrl(NavHandoff.Point(-37.8, 145.03), null).contains("waypoints"))
    }

    @Test
    fun `android google intent carries avoid flags`() {
        val url = NavHandoff.googleNavigationIntent(NavHandoff.Point(-37.8, 145.0), listOf(Avoid.TOLLS, Avoid.MOTORWAYS))
        assertTrue(url.startsWith("google.navigation:q=-37.800000,145.000000"))
        assertContains(url, "&avoid=th")
    }

    @Test
    fun `defaults suit a premium flat six`() {
        val s = FuelSettings()
        assertEquals(FuelType.P98, s.fuelType)
        assertEquals(FuelType.P98, FuelType.fromCode("nonsense"))
    }

    @Test
    fun `formatting`() {
        assertEquals("Saves $2.40", FuelFormat.savings(2.4))
        assertEquals("$1.10 dearer", FuelFormat.savings(-1.1))
        assertEquals("About average", FuelFormat.savings(0.2))
        assertEquals("yesterday", FuelFormat.age(0, 30 * 3_600_000L))
    }
}

class PolylineEncodeTest {
    @Test
    fun `encode round-trips through decode`() {
        val pts = listOf(RoutePoint(-37.8136, 144.9631), RoutePoint(-37.9, 145.1), RoutePoint(-38.123456, 145.654321))
        val back = Polyline.decode(Polyline.encode(pts))
        assertEquals(pts.size, back.size)
        pts.zip(back).forEach { (a, b) ->
            assertEquals(a.lat, b.lat, 1e-6)
            assertEquals(a.lon, b.lon, 1e-6)
        }
    }

    @Test
    fun `encode matches the reference string`() {
        // Google's documented example, at precision 5.
        val pts = listOf(RoutePoint(38.5, -120.2), RoutePoint(40.7, -120.95), RoutePoint(43.252, -126.453))
        assertEquals("_p~iF~ps|U_ulLnnqC_mqNvxq`@", Polyline.encode(pts, precision = 5))
    }
}
