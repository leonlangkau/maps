package au.radar.app.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import au.radar.core.Amenity
import au.radar.core.Avoid
import au.radar.core.FuelBrand
import au.radar.core.FuelFormat
import au.radar.core.FuelResult
import au.radar.core.FuelSettings
import au.radar.core.FuelStation
import au.radar.core.FuelType
import au.radar.core.NavApp

private val Accent = Color(0xFF4AA8FF)
private val Good = Color(0xFF3DDC84)
private val Dim = Color.White.copy(alpha = 0.55f)

/**
 * Cheapest fuel along the route, or near the car when there is no route.
 *
 * Every filter is one tap and applies at once: there is no "apply" button to
 * find while stopped at a light. The list is ranked by what the stop costs in
 * total, so the top row is the answer and the rest are there to argue with.
 */
@Composable
fun FuelSheet(
    settings: FuelSettings,
    result: FuelResult?,
    loading: Boolean,
    brands: List<FuelBrand>,
    hasRoute: Boolean,
    onChange: (FuelSettings) -> Unit,
    onPick: (FuelStation, NavApp) -> Unit,
    onDismiss: () -> Unit,
) {
    GlassSheet(onDismiss = onDismiss) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            SheetTitle(
                if (hasRoute) "Cheapest ${settings.fuelType.label} on the way"
                else "Cheapest ${settings.fuelType.label} near you",
            )
            Spacer(Modifier.weight(1f))
            if (loading) {
                CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp, color = Color.White)
            }
        }
        result?.medianPrice?.let {
            Text("Typical here: ${FuelFormat.price(it)} c/L", color = Dim, fontSize = 13.sp)
        }

        Spacer(Modifier.height(12.dp))
        ChipRow {
            FuelType.entries.forEach { type ->
                Chip(type.label, selected = settings.fuel == type.code) {
                    onChange(settings.copy(fuel = type.code))
                }
            }
        }

        Spacer(Modifier.height(8.dp))
        ChipRow {
            Chip("Open now", selected = settings.openNow) { onChange(settings.copy(openNow = !settings.openNow)) }
            val detours = listOf(1.0, 3.0, 5.0, 10.0)
            Chip("Detour ≤ ${settings.maxDetourKm.toInt()} km", selected = true) {
                val next = detours.firstOrNull { it > settings.maxDetourKm } ?: detours.first()
                onChange(settings.copy(maxDetourKm = next))
            }
            Amenity.entries.forEach { a ->
                Chip(a.label, selected = a.code in settings.amenities) {
                    onChange(settings.copy(amenities = settings.amenities.toggle(a.code)))
                }
            }
        }

        if (brands.isNotEmpty()) {
            Spacer(Modifier.height(8.dp))
            // Tap cycles: any -> only this brand -> never this brand -> any.
            ChipRow {
                brands.take(10).forEach { b ->
                    val only = b.brand in settings.brands
                    val never = b.brand in settings.excludeBrands
                    Chip(
                        text = when {
                            only -> "Only ${b.brand}"
                            never -> "No ${b.brand}"
                            else -> b.brand
                        },
                        selected = only,
                        warn = never,
                    ) {
                        onChange(
                            when {
                                only -> settings.copy(
                                    brands = settings.brands - b.brand,
                                    excludeBrands = settings.excludeBrands + b.brand,
                                )
                                never -> settings.copy(excludeBrands = settings.excludeBrands - b.brand)
                                else -> settings.copy(brands = settings.brands + b.brand)
                            },
                        )
                    }
                }
            }
        }

        Spacer(Modifier.height(8.dp))
        ChipRow {
            Avoid.entries.forEach { a ->
                Chip("Avoid ${a.label.lowercase()}", selected = a.code in settings.avoid) {
                    onChange(settings.copy(avoid = settings.avoid.toggle(a.code)))
                }
            }
            Text("Go with", color = Dim, fontSize = 13.sp, modifier = Modifier.padding(horizontal = 6.dp))
            NavApp.entries.forEach { app ->
                Chip(app.label, selected = settings.navApp == app) { onChange(settings.copy(navApp = app)) }
            }
        }

        Spacer(Modifier.height(12.dp))

        val stations = result?.stations.orEmpty()
        if (stations.isEmpty() && !loading) {
            Text(
                if (result == null) "Fuel prices unavailable" else "Nothing matches. Try a longer detour or fewer filters.",
                color = Dim,
                fontSize = 15.sp,
            )
        }

        LazyColumn(Modifier.heightIn(max = 360.dp)) {
            items(stations, key = { it.id }) { station ->
                StationRow(station, best = station == stations.first()) { onPick(station, settings.navApp) }
            }
            item {
                Spacer(Modifier.height(10.dp))
                result?.notes?.forEach { Text(it, color = Dim, fontSize = 12.sp) }
                result?.attribution?.takeIf { it.isNotEmpty() }?.let {
                    Text("Data: " + it.joinToString(" · "), color = Dim, fontSize = 11.sp)
                }
            }
        }
    }
}

@Composable
private fun StationRow(station: FuelStation, best: Boolean, onClick: () -> Unit) {
    val now = System.currentTimeMillis()
    Row(
        Modifier
            .fillMaxWidth()
            .clickable(onClick = onClick)
            .padding(vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.width(78.dp)) {
            Text(
                FuelFormat.price(station.price),
                color = if (best) Good else Color.White,
                fontSize = 24.sp,
                fontWeight = FontWeight.Bold,
            )
            Text(FuelFormat.age(station.priceUpdatedAt, now), color = Dim, fontSize = 11.sp)
        }
        Column(Modifier.weight(1f)) {
            Text(station.name, color = Color.White, fontSize = 16.sp, fontWeight = FontWeight.Medium, maxLines = 1)
            val bits = buildList {
                add(FuelFormat.detour(station))
                if (station.alongKm > 0.0) add("in ${"%.0f".format(station.alongKm)} km")
                when (station.open) {
                    true -> add("Open")
                    false -> add("Closed")
                    null -> {}
                }
            }
            Text(bits.joinToString(" · "), color = Dim, fontSize = 13.sp, maxLines = 1)
            if (station.amenities.isNotEmpty()) {
                Text(
                    station.amenities.mapNotNull { code -> Amenity.entries.firstOrNull { it.code == code }?.label }
                        .joinToString(", "),
                    color = Dim,
                    fontSize = 12.sp,
                    maxLines = 1,
                )
            }
        }
        Text(
            FuelFormat.savings(station.savings),
            color = if (station.savings >= 0.5) Good else Dim,
            fontSize = 13.sp,
            fontWeight = FontWeight.SemiBold,
        )
    }
}

@Composable
private fun ChipRow(content: @Composable () -> Unit) {
    Row(
        Modifier.horizontalScroll(rememberScrollState()),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) { content() }
}

@Composable
private fun Chip(text: String, selected: Boolean, warn: Boolean = false, onClick: () -> Unit) {
    val shape = RoundedCornerShape(18.dp)
    val fill = when {
        warn -> Color(0x55E5484D)
        selected -> Accent.copy(alpha = 0.35f)
        else -> Color.White.copy(alpha = 0.08f)
    }
    Text(
        text,
        color = Color.White,
        fontSize = 14.sp,
        modifier = Modifier
            .background(fill, shape)
            .border(1.dp, Color.White.copy(alpha = if (selected) 0.4f else 0.15f), shape)
            .clickable(onClick = onClick)
            // 40dp tall with the text: big enough to hit at a red light.
            .padding(horizontal = 14.dp, vertical = 10.dp),
    )
}

private fun List<String>.toggle(code: String): List<String> = if (code in this) this - code else this + code
