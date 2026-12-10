import RadarKit
import SwiftUI

/// Cheapest fuel along the route, or near the car when there is no route.
///
/// Every filter is one tap and applies at once: there is no "apply" button to
/// find while stopped at a light. The list is ranked by what the stop costs in
/// total, so the top row is the answer and the rest are there to argue with.
struct FuelSheet: View {
    @ObservedObject var model: DriveModel
    @Environment(\.openURL) private var openURL

    private var s: FuelSettings { model.fuelSettings }

    private func set(_ change: (inout FuelSettings) -> Void) {
        var next = model.fuelSettings
        change(&next)
        model.update(fuelSettings: next)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            chips
            list
        }
        .padding(20)
        .foregroundStyle(.white)
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.route != nil
                     ? "Cheapest \(s.fuel.label) on the way"
                     : "Cheapest \(s.fuel.label) near you")
                    .font(.title3.weight(.semibold))
                if let median = model.fuelResult?.medianPrice {
                    Text("Typical here: \(FuelFormat.price(median)) c/L")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if model.fuelLoading { ProgressView() }
        }
    }

    private var chips: some View {
        VStack(alignment: .leading, spacing: 8) {
            ChipRow {
                ForEach(FuelType.allCases) { type in
                    Chip(type.label, selected: s.fuel == type) { set { $0.fuel = type } }
                }
            }
            ChipRow {
                Chip("Open now", selected: s.openNow) { set { $0.openNow.toggle() } }
                Chip("Detour ≤ \(Int(s.maxDetourKm)) km", selected: true) {
                    let steps: [Double] = [1, 3, 5, 10]
                    set { $0.maxDetourKm = steps.first { $0 > s.maxDetourKm } ?? steps[0] }
                }
                ForEach(Amenity.allCases) { a in
                    Chip(a.label, selected: s.amenities.contains(a)) { set { $0.amenities.toggle(a) } }
                }
            }
            if !model.fuelBrands.isEmpty {
                // Tap cycles: any -> only this brand -> never this brand -> any.
                ChipRow {
                    ForEach(model.fuelBrands.prefix(10)) { b in
                        let only = s.brands.contains(b.brand)
                        let never = s.excludeBrands.contains(b.brand)
                        Chip(only ? "Only \(b.brand)" : never ? "No \(b.brand)" : b.brand,
                             selected: only, warn: never) {
                            set {
                                if only {
                                    $0.brands.removeAll { $0 == b.brand }
                                    $0.excludeBrands.append(b.brand)
                                } else if never {
                                    $0.excludeBrands.removeAll { $0 == b.brand }
                                } else {
                                    $0.brands.append(b.brand)
                                }
                            }
                        }
                    }
                }
            }
            ChipRow {
                ForEach(Avoid.allCases) { a in
                    Chip("Avoid \(a.label.lowercased())", selected: s.avoid.contains(a)) {
                        set { $0.avoid.toggle(a) }
                    }
                }
                Text("Go with").font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 4)
                ForEach(NavApp.allCases) { app in
                    Chip(app.label, selected: s.navApp == app) { set { $0.navApp = app } }
                }
            }
        }
    }

    private var list: some View {
        let stations = model.fuelResult?.stations ?? []
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if stations.isEmpty && !model.fuelLoading {
                    Text(model.fuelResult == nil
                         ? "Fuel prices unavailable"
                         : "Nothing matches. Try a longer detour or fewer filters.")
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 12)
                }
                ForEach(stations) { station in
                    StationRow(station: station, best: station.id == stations.first?.id) {
                        if let url = model.goTo(station) { openURL(url) }
                    }
                    .contextMenu {
                        ForEach(NavApp.allCases) { app in
                            Button("Go with \(app.label)") {
                                if let url = model.goTo(station, with: app) { openURL(url) }
                            }
                        }
                    }
                    Divider().opacity(0.2)
                }
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(model.fuelResult?.notes ?? [], id: \.self) { Text($0) }
                    if let attribution = model.fuelResult?.attribution, !attribution.isEmpty {
                        Text("Data: " + attribution.joined(separator: " · "))
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.top, 10)
            }
        }
    }
}

private struct StationRow: View {
    let station: FuelStation
    let best: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(FuelFormat.price(station.price))
                        .font(.title2.weight(.bold).monospacedDigit())
                        .foregroundStyle(best ? .green : .white)
                    Text(FuelFormat.age(
                        updatedAtMs: station.priceUpdatedAt,
                        nowMs: Int64(Date().timeIntervalSince1970 * 1000)
                    ))
                    .font(.caption2).foregroundStyle(.secondary)
                }
                .frame(width: 78, alignment: .leading)

                VStack(alignment: .leading, spacing: 2) {
                    Text(station.name).font(.body.weight(.medium)).lineLimit(1)
                    Text(detail).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                    if let a = station.amenities, !a.isEmpty {
                        Text(a.compactMap { Amenity(rawValue: $0)?.label }.joined(separator: ", "))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                Text(FuelFormat.savings(station.savings ?? 0))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle((station.savings ?? 0) >= 0.5 ? .green : .secondary)
            }
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var detail: String {
        var bits = [FuelFormat.detour(station)]
        if let along = station.alongKm, along > 0 { bits.append("in \(Int(along.rounded())) km") }
        switch station.open {
        case true?: bits.append("Open")
        case false?: bits.append("Closed")
        case nil: break
        }
        return bits.joined(separator: " · ")
    }
}

private struct ChipRow<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) { content }
        }
    }
}

private struct Chip: View {
    let text: String
    let selected: Bool
    var warn = false
    let action: () -> Void

    init(_ text: String, selected: Bool, warn: Bool = false, action: @escaping () -> Void) {
        self.text = text
        self.selected = selected
        self.warn = warn
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(text)
                .font(.subheadline)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(
                    Capsule().fill(warn ? Color.red.opacity(0.35)
                                   : selected ? RadarGlass.route.opacity(0.4)
                                   : Color.white.opacity(0.08))
                )
                .overlay(Capsule().stroke(.white.opacity(selected ? 0.4 : 0.15)))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
    }
}

private extension Array where Element: Equatable {
    mutating func toggle(_ e: Element) {
        if let i = firstIndex(of: e) { remove(at: i) } else { append(e) }
    }
}
