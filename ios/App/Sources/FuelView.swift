import RadarKit
import SwiftUI

/// Cheapest fuel along the route, or near the car when there is no route.
///
/// The list is ranked by what the stop costs in total, the fill plus the fuel
/// and time the detour takes, so the top row is the answer and the rest are
/// there to argue with. Every filter applies at once.
struct FuelView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if model.hasServer {
                    results
                } else {
                    noServer
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                if model.hasServer {
                    ToolbarItem(placement: .primaryAction) {
                        NavigationLink {
                            FuelFiltersView()
                        } label: {
                            Label("Filters", systemImage: "line.3.horizontal.decrease.circle")
                        }
                    }
                }
            }
        }
    }

    private var title: String {
        let name = model.fuelSettings.fuel.spokenLabel
        switch model.mode {
        case .navigating: return "Cheapest \(name) on the way"
        case .preview: return "Cheapest \(name) on this route"
        case .driving: return "Cheapest \(name) nearby"
        }
    }

    // MARK: - Results

    private var results: some View {
        let stations = model.fuelResult?.stations ?? []
        return List {
            Section {
                QuickFuelFilters()
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                    .listRowBackground(Color.clear)
            } footer: {
                if let summary {
                    Text(summary)
                }
            }

            Section {
                if stations.isEmpty {
                    emptyState
                }
                ForEach(Array(stations.enumerated()), id: \.element.id) { index, station in
                    Button {
                        model.select(station)
                    } label: {
                        StationRow(
                            station: station,
                            isBest: index == 0,
                            isStop: station.id == model.fuelStop?.id
                        )
                    }
                    .buttonStyle(.plain)
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button {
                            model.choose(station)
                        } label: {
                            Label(goLabel, systemImage: "arrow.triangle.turn.up.right.diamond.fill")
                        }
                        .tint(RadarGlass.affirm)
                    }
                    .contextMenu {
                        StationGoMenu(station: station)
                    }
                }
            } footer: {
                sources
            }
        }
        .listStyle(.insetGrouped)
        .refreshable { model.refreshFuel() }
        .overlay(alignment: .top) {
            if model.fuelLoading, !stations.isEmpty {
                ProgressView()
                    .padding(8)
                    .radarGlass(in: Circle())
                    .padding(.top, 6)
            }
        }
    }

    private var goLabel: String {
        switch model.fuelSettings.navApp {
        case .inApp: return model.destination == nil ? "Drive" : "Add stop"
        default: return model.fuelSettings.navApp.label
        }
    }

    private var summary: String? {
        guard let result = model.fuelResult else { return nil }
        var bits: [String] = []
        if let median = result.medianPrice {
            bits.append("Typical \(model.fuelSettings.fuel.label) here: \(FuelFormat.price(median)) c/L")
        }
        if let considered = result.considered, considered > 0 {
            bits.append("\(considered) servos checked")
        }
        return bits.isEmpty ? nil : bits.joined(separator: " · ")
    }

    @ViewBuilder
    private var emptyState: some View {
        if model.fuelLoading {
            HStack(spacing: 10) {
                ProgressView()
                Text("Checking prices…")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 60)
        } else if let error = model.fuelError {
            VStack(alignment: .leading, spacing: 8) {
                Text(error)
                    .foregroundStyle(.secondary)
                Button("Try again") { model.refreshFuel() }
                    .buttonStyle(.bordered)
            }
            .padding(.vertical, 6)
        } else if model.fuelResult != nil {
            Text("Nothing matches. Try a longer detour or fewer filters.")
                .foregroundStyle(.secondary)
                .padding(.vertical, 6)
        }
    }

    @ViewBuilder
    private var sources: some View {
        let notes = model.fuelResult?.notes ?? []
        let attribution = model.fuelResult?.attribution ?? []
        if !notes.isEmpty || !attribution.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(notes, id: \.self) { Text($0) }
                if !attribution.isEmpty {
                    Text("Prices: " + attribution.joined(separator: " · "))
                }
            }
        }
    }

    // MARK: - No server

    private var noServer: some View {
        ContentUnavailableView {
            Label("Fuel prices need your server", systemImage: "fuelpump")
        } description: {
            Text("Prices come from the state government fuel feeds through your Radar AU server. Add its address in Settings.")
        } actions: {
            Button("Open Settings") { model.sheet = .settings }
                .buttonStyle(.borderedProminent)
        }
    }
}

// MARK: - Rows

struct StationRow: View {
    let station: FuelStation
    let isBest: Bool
    let isStop: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(FuelFormat.price(station.price))
                    .font(.title2.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(isBest ? RadarGlass.affirm : .primary)
                Text(FuelFormat.age(updatedAtMs: station.priceUpdatedAt, nowMs: Date.nowMs))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .frame(width: 76, alignment: .leading)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(Place(station: station).name)
                        .font(.body.weight(.semibold))
                        .lineLimit(1)
                    if isStop {
                        Image(systemName: "mappin.circle.fill")
                            .foregroundStyle(RadarGlass.route)
                            .accessibilityLabel("Your stop")
                    }
                }
                Text(StationFacts.line(station))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                let amenities = StationFacts.amenities(station)
                if !amenities.isEmpty {
                    Text(amenities.map(\.label).joined(separator: ", "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 4) {
                if isBest {
                    Text("Best")
                        .font(.caption2.weight(.heavy))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(RadarGlass.affirm))
                }
                Text(FuelFormat.savings(station.savings ?? 0))
                    .font(.footnote.weight(.semibold))
                    .multilineTextAlignment(.trailing)
                    .foregroundStyle((station.savings ?? 0) >= 0.5 ? RadarGlass.affirm : .secondary)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// Short descriptions of a servo shared by the list and the detail sheet.
enum StationFacts {
    static func line(_ station: FuelStation) -> String {
        var bits = [FuelFormat.detour(station)]
        if let along = station.alongKm, along >= 0.5 {
            bits.append("in \(Int(along.rounded())) km")
        }
        switch station.open {
        case true?: bits.append("Open")
        case false?: bits.append("Closed")
        case nil: break
        }
        return bits.joined(separator: " · ")
    }

    static func amenities(_ station: FuelStation) -> [Amenity] {
        (station.amenities ?? []).compactMap(Amenity.init(rawValue:))
    }
}

/// The ways to go to a servo, for menus.
struct StationGoMenu: View {
    @Environment(AppModel.self) private var model
    let station: FuelStation

    var body: some View {
        Button {
            model.choose(station, with: .inApp)
        } label: {
            Label(model.destination == nil ? "Drive here" : "Add as a stop", systemImage: "mappin.and.ellipse")
        }
        Button {
            model.choose(station, with: .waze)
        } label: {
            Label("Open in Waze", systemImage: "arrow.up.forward.app")
        }
        Button {
            model.choose(station, with: .googleMaps)
        } label: {
            Label("Open in Google Maps", systemImage: "arrow.up.forward.app")
        }
        Button {
            model.choose(station, with: .appleMaps)
        } label: {
            Label("Open in Apple Maps", systemImage: "arrow.up.forward.app")
        }
    }
}

// MARK: - Quick filters

/// The filters people change most, one tap each, above the list.
private struct QuickFuelFilters: View {
    @Environment(AppModel.self) private var model

    private var s: FuelSettings { model.fuelSettings }

    private func change(_ edit: (inout FuelSettings) -> Void) {
        var next = model.fuelSettings
        edit(&next)
        model.update(fuel: next)
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Menu {
                    Picker("Fuel", selection: Binding(
                        get: { s.fuel },
                        set: { type in change { $0.fuel = type } }
                    )) {
                        ForEach(FuelType.allCases) { type in
                            Text(type.label).tag(type)
                        }
                    }
                } label: {
                    FilterChip(text: s.fuel.label, systemImage: "fuelpump.fill", selected: true, menu: true)
                }

                Button {
                    change { $0.openNow.toggle() }
                } label: {
                    FilterChip(text: "Open now", systemImage: "clock", selected: s.openNow)
                }

                Menu {
                    Picker("Longest detour", selection: Binding(
                        get: { s.maxDetourKm },
                        set: { km in change { $0.maxDetourKm = km } }
                    )) {
                        ForEach(FuelChoices.detours(including: s.maxDetourKm), id: \.self) { km in
                            Text(FuelChoices.detourLabel(km)).tag(km)
                        }
                    }
                } label: {
                    FilterChip(text: "Detour \(FuelChoices.detourLabel(s.maxDetourKm))",
                               systemImage: "arrow.triangle.branch", selected: true, menu: true)
                }

                ForEach([Amenity.toilets, .food, .shop, .carWash, .air]) { amenity in
                    Button {
                        change { settings in
                            if let index = settings.amenities.firstIndex(of: amenity) {
                                settings.amenities.remove(at: index)
                            } else {
                                settings.amenities.append(amenity)
                            }
                        }
                    } label: {
                        FilterChip(text: amenity.label, systemImage: nil, selected: s.amenities.contains(amenity))
                    }
                }
            }
            .padding(.horizontal, 16)
            .buttonStyle(.plain)
        }
    }
}

struct FilterChip: View {
    let text: String
    let systemImage: String?
    let selected: Bool
    var menu = false

    var body: some View {
        HStack(spacing: 5) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.caption.weight(.bold))
            }
            Text(text)
                .font(.subheadline.weight(.semibold))
            if menu {
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.bold))
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 9)
        .foregroundStyle(selected ? RadarGlass.route : .secondary)
        .background(
            Capsule().fill(selected ? RadarGlass.route.opacity(0.16) : Color.secondary.opacity(0.12))
        )
        .overlay(
            Capsule().strokeBorder(selected ? RadarGlass.route.opacity(0.5) : .clear, lineWidth: 1)
        )
        .contentShape(Capsule())
    }
}

// MARK: - All the filters

/// Everything about how servos are chosen. Shown from the fuel sheet and from
/// Settings.
struct FuelFiltersView: View {
    @Environment(AppModel.self) private var model

    private enum BrandRule: String, CaseIterable, Identifiable {
        case any, only, never
        var id: String { rawValue }
        var label: String {
            switch self {
            case .any: return "Any"
            case .only: return "Only these"
            case .never: return "Never"
            }
        }
    }

    private func binding<T>(_ path: WritableKeyPath<FuelSettings, T>) -> Binding<T> {
        Binding(
            get: { model.fuelSettings[keyPath: path] },
            set: { value in
                var next = model.fuelSettings
                next[keyPath: path] = value
                model.update(fuel: next)
            }
        )
    }

    private func amenity(_ amenity: Amenity) -> Binding<Bool> {
        Binding(
            get: { model.fuelSettings.amenities.contains(amenity) },
            set: { on in
                var next = model.fuelSettings
                next.amenities.removeAll { $0 == amenity }
                if on { next.amenities.append(amenity) }
                model.update(fuel: next)
            }
        )
    }

    private func avoid(_ avoid: Avoid) -> Binding<Bool> {
        Binding(
            get: { model.fuelSettings.avoid.contains(avoid) },
            set: { model.setAvoid(avoid, $0) }
        )
    }

    private func rule(_ brand: String) -> Binding<BrandRule> {
        Binding(
            get: {
                if model.fuelSettings.brands.contains(brand) { return .only }
                if model.fuelSettings.excludeBrands.contains(brand) { return .never }
                return .any
            },
            set: { rule in
                var next = model.fuelSettings
                next.brands.removeAll { $0 == brand }
                next.excludeBrands.removeAll { $0 == brand }
                switch rule {
                case .only: next.brands.append(brand)
                case .never: next.excludeBrands.append(brand)
                case .any: break
                }
                model.update(fuel: next)
            }
        )
    }

    var body: some View {
        let s = model.fuelSettings
        Form {
            Section {
                Picker("Fuel", selection: binding(\.fuel)) {
                    ForEach(FuelType.allCases) { type in
                        Text(type.label).tag(type)
                    }
                }
                Picker("Longest detour", selection: binding(\.maxDetourKm)) {
                    ForEach(FuelChoices.detours(including: s.maxDetourKm), id: \.self) { km in
                        Text(FuelChoices.detourLabel(km)).tag(km)
                    }
                }
                Toggle("Open now", isOn: binding(\.openNow))
                Picker("Prices no older than", selection: binding(\.maxAgeHours)) {
                    Text("1 day").tag(Double?.some(24))
                    Text("3 days").tag(Double?.some(72))
                    Text("1 week").tag(Double?.some(168))
                    Text("Any age").tag(Double?.none)
                }
            } header: {
                Text("Servos")
            } footer: {
                Text("Victorian prices in the public feed are up to a day old. The other states are close to live.")
            }

            Section {
                Stepper(value: binding(\.fillLitres), in: 10...120, step: 5) {
                    LabeledContent("Fill", value: "\(Int(s.fillLitres)) L")
                }
                Stepper(value: binding(\.litresPer100km), in: 4...25, step: 0.5) {
                    LabeledContent("Uses", value: String(format: "%.1f L/100 km", s.litresPer100km))
                }
                Stepper(value: binding(\.valuePerHour), in: 0...150, step: 5) {
                    LabeledContent("My time", value: s.valuePerHour <= 0 ? "Free" : "$\(Int(s.valuePerHour)) an hour")
                }
            } header: {
                Text("What a stop costs")
            } footer: {
                Text("Servos are ranked by the whole cost of the stop: the fill, plus the fuel and time the detour takes. A cheap servo 5 km off the road can cost more than a dearer one on it.")
            }

            Section("Must have") {
                ForEach(Amenity.allCases) { item in
                    Toggle(item.label, isOn: amenity(item))
                }
            }

            Section {
                if model.fuelBrands.isEmpty {
                    HStack {
                        Text("Loading brands…")
                            .foregroundStyle(.secondary)
                        Spacer()
                        ProgressView()
                    }
                } else {
                    if !s.brands.isEmpty || !s.excludeBrands.isEmpty {
                        Button("Clear brand choices") {
                            var next = model.fuelSettings
                            next.brands = []
                            next.excludeBrands = []
                            model.update(fuel: next)
                        }
                    }
                    ForEach(model.fuelBrands) { brand in
                        Picker(selection: rule(brand.brand)) {
                            ForEach(BrandRule.allCases) { rule in
                                Text(rule.label).tag(rule)
                            }
                        } label: {
                            Text(brand.brand)
                        }
                        .pickerStyle(.menu)
                    }
                }
            } header: {
                Text("Brands")
            } footer: {
                Text("\"Only these\" shows just the brands you pick. \"Never\" hides a brand everywhere, say one your card doesn't work at.")
            }

            Section {
                Toggle("Avoid tolls", isOn: avoid(.tolls))
                Toggle("Avoid motorways", isOn: avoid(.motorways))
            } header: {
                Text("Routes")
            }

            Section {
                Picker("Go to servos with", selection: binding(\.navApp)) {
                    ForEach(NavApp.allCases) { app in
                        Text(app.label).tag(app)
                    }
                }
            } footer: {
                Text("Radar AU adds the servo as a stop on your trip. The other apps open with the servo as the destination, and warnings keep running here in the background.")
            }
        }
        .navigationTitle("Fuel")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { model.loadBrandsIfNeeded() }
    }
}

enum FuelChoices {
    static func detours(including current: Double) -> [Double] {
        var values: [Double] = [1, 2, 3, 5, 10, 20]
        if !values.contains(current) {
            values.append(current)
            values.sort()
        }
        return values
    }

    static func detourLabel(_ km: Double) -> String {
        km == km.rounded() ? "\(Int(km)) km" : String(format: "%.1f km", km)
    }
}

extension FuelType {
    /// The name in a sentence: "98" and "E10" stay as they are, diesel is a word.
    var spokenLabel: String {
        switch self {
        case .dsl, .pdsl: return label.lowercased()
        default: return label
        }
    }
}

extension Date {
    static var nowMs: Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
}
