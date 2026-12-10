import RadarKit
import SwiftUI

// MARK: - Reporting

/// Six large buttons and nothing else. Anything that needs reading does not
/// belong on a screen used at 100 km/h.
struct ReportView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    private struct ReportKind: Identifiable {
        let id: String
        let title: String
    }

    /// The kinds the server accepts from drivers.
    private let kinds = [
        ReportKind(id: "police", title: "Police"),
        ReportKind(id: "mobile_camera", title: "Mobile camera"),
        ReportKind(id: "crash", title: "Crash"),
        ReportKind(id: "hazard", title: "Hazard"),
        ReportKind(id: "object_on_road", title: "Object on road"),
        ReportKind(id: "stopped_vehicle", title: "Stopped vehicle"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("What's on the road?")
                        .font(.title3.weight(.bold))
                    Text("Reported where you are now, for other drivers.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                SheetCloseButton { dismiss() }
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 12) {
                ForEach(kinds) { kind in
                    let style = ThreatStyle(kind: kind.id)
                    Button {
                        model.report(kind.id)
                    } label: {
                        VStack(spacing: 10) {
                            Image(systemName: style.symbol)
                                .font(.title2.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(width: 58, height: 58)
                                .background(Circle().fill(style.swiftUIColor))
                            Text(kind.title)
                                .font(.footnote.weight(.semibold))
                                .multilineTextAlignment(.center)
                                .lineLimit(2, reservesSpace: true)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .fill(Color.secondary.opacity(0.12))
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(20)
    }
}

// MARK: - A warning on the map

struct ThreatView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let threat: Threat

    private var detail: ApiAlert? { model.hazardDetails[threat.id] }
    private var isCommunity: Bool { threat.id.hasPrefix("community:") }
    private var isTest: Bool { threat.id.hasPrefix("test:") || threat.id.hasPrefix("demo:") }

    var body: some View {
        let style = ThreatStyle(threat)
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: style.symbol)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 52, height: 52)
                    .background(Circle().fill(style.swiftUIColor))
                VStack(alignment: .leading, spacing: 3) {
                    Text(AlertEngine.label(threat))
                        .font(.title3.weight(.bold))
                    if !facts.isEmpty {
                        Text(facts)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 4)
                SheetCloseButton { dismiss() }
            }

            if let detail {
                VStack(alignment: .leading, spacing: 4) {
                    if detail.headline != AlertEngine.label(threat), !detail.headline.isEmpty {
                        Text(detail.headline)
                            .font(.body.weight(.semibold))
                    }
                    if let road = detail.road, !road.isEmpty {
                        Text(road)
                    }
                    if let text = detail.detail, !text.isEmpty {
                        Text(text)
                            .foregroundStyle(.secondary)
                            .lineLimit(4)
                    }
                }
            } else {
                Text(explanation)
                    .foregroundStyle(.secondary)
            }

            if isCommunity {
                Text("Is it still there?")
                    .font(.headline)
                HStack(spacing: 12) {
                    WideButton(title: "Still there", systemImage: "hand.thumbsup.fill", tint: RadarGlass.affirm) {
                        model.vote(on: threat, confirm: true)
                    }
                    WideButton(title: "Gone", systemImage: "hand.thumbsdown.fill", tint: RadarGlass.warning) {
                        model.vote(on: threat, confirm: false)
                    }
                }
            } else if isTest {
                WideButton(title: "Remove test warnings", systemImage: "trash", tint: RadarGlass.warning) {
                    model.clearTestThreats()
                    dismiss()
                }
            }
            Spacer(minLength: 0)
        }
        .padding(20)
    }

    private var facts: String {
        var bits: [String] = []
        if let fix = model.fix {
            let metres = Geo.distanceM(fix.lat, fix.lon, threat.lat, threat.lon)
            bits.append("\(TripFormat.tripDistance(metres)) away")
        }
        if let limit = AlertEngine.postedLimit(threat) {
            bits.append("\(limit) km/h")
        }
        if let ms = detail?.updatedAt ?? detail?.startedAt {
            let date = Date(timeIntervalSince1970: Double(ms) / 1000)
            bits.append(Self.relative.localizedString(for: date, relativeTo: Date()))
        }
        return bits.joined(separator: " · ")
    }

    private static let relative: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter
    }()

    private var explanation: String {
        if threat.isCamera {
            switch threat.kind {
            case "red_light", "red_light_speed":
                return "A fixed camera at the lights. Published by the state government."
            case "average_speed_start", "average_speed_end":
                return "Your average speed is measured between cameras along this road."
            case "mobile_zone", "trailer":
                return "A spot where mobile cameras are known to set up. They aren't always there."
            default:
                return "A fixed speed camera. Published by the state government."
            }
        }
        switch threat.kind {
        case "police", "mobile_camera":
            return "Reported by another driver. Reports fade after a while unless someone confirms them."
        default:
            return "Reported by the road authority or another driver."
        }
    }
}

// MARK: - A servo

struct StationView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let station: FuelStation

    private var isStop: Bool { model.fuelStop?.id == station.id }
    private var inResults: Bool { model.fuelResult?.stations.contains { $0.id == station.id } ?? false }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                price
                facts
                actions
            }
            .padding(20)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "fuelpump.fill")
                .font(.title2)
                .foregroundStyle(.white)
                .frame(width: 52, height: 52)
                .background(Circle().fill(RadarGlass.affirm))
            VStack(alignment: .leading, spacing: 3) {
                Text(Place(station: station).name)
                    .font(.title3.weight(.bold))
                    .lineLimit(2)
                if let address = station.address, !address.isEmpty {
                    Text(address)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 4)
            SheetCloseButton { dismiss() }
        }
    }

    private var price: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(FuelFormat.price(station.price))
                .font(.system(size: 44, weight: .bold, design: .rounded))
                .monospacedDigit()
            VStack(alignment: .leading, spacing: 0) {
                Text("c/L")
                    .font(.headline)
                Text(FuelType(rawValue: station.fuel)?.label ?? station.fuel)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text(FuelFormat.savings(station.savings ?? 0))
                    .font(.headline)
                    .foregroundStyle((station.savings ?? 0) >= 0.5 ? RadarGlass.affirm : .secondary)
                if let cost = station.stopCost, cost > 0 {
                    Text(String(format: "Stop costs $%.2f", cost))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var facts: some View {
        VStack(alignment: .leading, spacing: 10) {
            FactRow(systemImage: "arrow.triangle.branch", text: detourText)
            if let along = station.alongKm, along >= 0.5 {
                FactRow(systemImage: "road.lanes", text: "\(Int(along.rounded())) km along your route")
            }
            FactRow(systemImage: "clock", text: hoursText)
            FactRow(
                systemImage: "arrow.clockwise",
                text: "Price updated \(FuelFormat.age(updatedAtMs: station.priceUpdatedAt, nowMs: Date.nowMs))"
            )
            if station.available == false {
                FactRow(systemImage: "exclamationmark.triangle.fill", text: "Reported as sold out", tint: RadarGlass.warning)
            }
            let amenities = StationFacts.amenities(station)
            if !amenities.isEmpty {
                FactRow(systemImage: "checkmark.seal", text: amenities.map(\.label).joined(separator: ", "))
            }
        }
    }

    private var detourText: String {
        let detour = FuelFormat.detour(station)
        return detour == "On route" ? "On your route" : "Detour \(detour)"
    }

    private var hoursText: String {
        var text: String
        switch station.open {
        case true?: text = "Open now"
        case false?: text = "Closed now"
        case nil: text = "Opening hours unknown"
        }
        if let hours = station.hours, !hours.isEmpty {
            text += " · \(hours)"
        }
        return text
    }

    private var actions: some View {
        VStack(spacing: 10) {
            if isStop {
                WideButton(title: "Remove this stop", systemImage: "xmark", tint: RadarGlass.warning) {
                    model.removeStop()
                    dismiss()
                }
            } else {
                WideButton(title: primaryTitle, systemImage: primaryIcon, tint: RadarGlass.affirm, prominent: true) {
                    model.choose(station)
                }
            }
            HStack(spacing: 10) {
                ForEach(otherApps) { app in
                    WideButton(title: app == .inApp ? inAppTitle : app.label, systemImage: nil, tint: RadarGlass.route) {
                        model.choose(station, with: app)
                    }
                }
            }
            if inResults {
                Button {
                    model.sheet = .fuel
                } label: {
                    Label("Back to the list", systemImage: "list.bullet")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
        }
    }

    private var inAppTitle: String { model.destination == nil ? "Drive here" : "Add as a stop" }

    private var primaryTitle: String {
        let app = model.fuelSettings.navApp
        return app == .inApp ? inAppTitle : "Go with \(app.label)"
    }

    private var primaryIcon: String {
        model.fuelSettings.navApp == .inApp ? "plus.circle.fill" : "arrow.up.forward.app.fill"
    }

    private var otherApps: [NavApp] {
        NavApp.allCases.filter { $0 != model.fuelSettings.navApp }
    }
}

// MARK: - Shared pieces

struct FactRow: View {
    let systemImage: String
    let text: String
    var tint: Color = .secondary

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: systemImage)
                .foregroundStyle(tint)
                .frame(width: 22)
            Text(text)
                .font(.subheadline)
        }
    }
}

/// A big, plain-coloured button that fills its share of a row.
struct WideButton: View {
    let title: String
    let systemImage: String?
    let tint: Color
    var prominent = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let systemImage {
                    Image(systemName: systemImage)
                }
                Text(title)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .font(prominent ? .headline : .subheadline.weight(.semibold))
            .foregroundStyle(prominent ? Color.white : tint)
            .frame(maxWidth: .infinity)
            .frame(height: prominent ? 54 : 46)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(prominent ? tint : tint.opacity(0.15))
            )
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

struct SheetCloseButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.secondary)
                .frame(width: 32, height: 32)
                .background(Circle().fill(Color.secondary.opacity(0.15)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Close")
    }
}
