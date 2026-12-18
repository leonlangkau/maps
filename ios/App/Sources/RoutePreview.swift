import RadarKit
import SwiftUI

/// The ways to get there, what each one drives past, and how to set off.
struct RoutePreviewPanel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            routes
            fuelRow
            avoidRow
            goRow
        }
        .padding(16)
        .radarGlassPanel(cornerRadius: 30)
    }

    // MARK: - Pieces

    private var header: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.destination?.name ?? "Route")
                    .font(.title3.weight(.bold))
                    .lineLimit(1)
                if let subtitle = model.destination?.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if let destination = model.destination {
                let saved = model.places.isSaved(destination)
                Button {
                    model.toggleSaved(destination)
                } label: {
                    Image(systemName: saved ? "star.fill" : "star")
                        .font(.title3)
                        .foregroundStyle(saved ? RadarGlass.caution : .secondary)
                        .frame(width: 40, height: 40)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(saved ? "Remove from saved places" : "Save this place")
            }
            Button {
                model.endTrip()
            } label: {
                Image(systemName: "xmark")
                    .font(.headline)
                    .foregroundStyle(.secondary)
                    .frame(width: 40, height: 40)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
        }
    }

    @ViewBuilder
    private var routes: some View {
        if model.isRouting {
            HStack(spacing: 10) {
                ProgressView()
                Text("Finding routes…")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 92)
        } else if let error = model.routeError {
            VStack(alignment: .leading, spacing: 8) {
                Text(error)
                    .foregroundStyle(.secondary)
                Button("Try again") { model.computeOptions() }
                    .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity, minHeight: 92, alignment: .leading)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(Array(model.options.enumerated()), id: \.element.id) { index, option in
                        RouteOptionCard(
                            option: option,
                            fastest: option.travelTimeS == model.options.map(\.travelTimeS).min(),
                            selected: index == model.selectedOption
                        ) {
                            model.selectOption(index)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var fuelRow: some View {
        if let stop = model.fuelStop {
            HStack(spacing: 10) {
                Image(systemName: "fuelpump.fill")
                    .foregroundStyle(RadarGlass.affirm)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Via \(Place(station: stop).name)")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text("\(FuelFormat.price(stop.price)) c/L \(stop.fuel)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    model.removeStop()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove the fuel stop")
            }
        } else {
            Button {
                model.openFuel()
            } label: {
                Label("Add the cheapest \(model.fuelSettings.fuel.label) on the way", systemImage: "fuelpump")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(RadarGlass.affirm)
            }
            .buttonStyle(.plain)
        }
    }

    private var avoidRow: some View {
        HStack(spacing: 8) {
            ToggleChip(title: "No tolls", isOn: model.fuelSettings.avoid.contains(.tolls)) {
                model.setAvoid(.tolls, !model.fuelSettings.avoid.contains(.tolls))
            }
            ToggleChip(title: "No motorways", isOn: model.fuelSettings.avoid.contains(.motorways)) {
                model.setAvoid(.motorways, !model.fuelSettings.avoid.contains(.motorways))
            }
            Spacer(minLength: 0)
        }
    }

    private var goRow: some View {
        HStack(spacing: 10) {
            Button {
                model.go()
            } label: {
                Label("Go", systemImage: "location.north.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .tint(RadarGlass.affirm)
            .disabled(model.selectedRoute == nil)

            Menu {
                ForEach([NavApp.waze, .googleMaps, .appleMaps]) { app in
                    Button("Open in \(app.label)") { model.go(with: app) }
                }
            } label: {
                Label("Open in", systemImage: "arrow.up.forward.app")
                    .font(.headline)
                    .labelStyle(.iconOnly)
                    .frame(width: 54, height: 50)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .disabled(model.selectedRoute == nil)
            .accessibilityLabel("Open in another app")
        }
    }
}

struct RouteOptionCard: View {
    let option: TripRoute
    let fastest: Bool
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(TripFormat.duration(option.travelTimeS))
                        .font(.title3.weight(.bold))
                        .monospacedDigit()
                    if fastest {
                        Text("Fastest")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(RadarGlass.affirm.opacity(0.25)))
                    }
                }
                Text("\(TripFormat.tripDistance(option.distanceM)) · arrive \(TripFormat.arrival(after: option.travelTimeS))")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Text(option.name.isEmpty ? "Suggested route" : "via \(option.name)")
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    if option.cameraCount > 0 {
                        Badge(text: "\(option.cameraCount)", systemImage: "camera.fill", color: RadarGlass.warning)
                    } else {
                        Badge(text: "No cameras", systemImage: "camera", color: RadarGlass.affirm)
                    }
                    if option.hazardCount > 0 {
                        Badge(text: "\(option.hazardCount)", systemImage: "exclamationmark.triangle.fill",
                              color: RadarGlass.caution)
                    }
                    if option.hasTolls {
                        Badge(text: "Tolls", systemImage: "dollarsign.circle.fill", color: RadarGlass.caution)
                    }
                }
                .padding(.top, 2)
            }
            .padding(12)
            .frame(width: 200, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(selected ? RadarGlass.route.opacity(0.22) : Color.primary.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(selected ? RadarGlass.route : Color.clear, lineWidth: 2)
            )
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct Badge: View {
    let text: String
    let systemImage: String
    let color: Color

    var body: some View {
        Label(text, systemImage: systemImage)
            .font(.caption2.weight(.bold))
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(color.opacity(0.16)))
    }
}

struct ToggleChip: View {
    let title: String
    let isOn: Bool
    var tint: Color = RadarGlass.route
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if isOn { Image(systemName: "checkmark") }
                Text(title)
            }
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Capsule().fill(isOn ? tint.opacity(0.25) : Color.primary.opacity(0.07)))
            .overlay(Capsule().strokeBorder(isOn ? tint : Color.primary.opacity(0.12), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
