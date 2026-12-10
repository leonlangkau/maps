import RadarKit
import SwiftUI
import UIKit

// MARK: - Speed

struct Speedometer: View {
    let speed: SpeedReading
    let limit: Int?

    private var over: Bool {
        guard let limit else { return false }
        return speed.kmh > Double(limit) + 2
    }

    var body: some View {
        VStack(spacing: -3) {
            Text("\(speed.displayKmh)")
                .font(.system(size: 34, weight: .bold, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText())
                .minimumScaleFactor(0.6)
            Text("km/h")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .foregroundStyle(over ? Color.red : Color.primary)
        .frame(width: 84, height: 84)
        .radarGlass(in: Circle(), tint: over ? RadarGlass.warning : nil)
        .overlay(alignment: .topTrailing) {
            if let limit {
                LimitSign(limit: limit, size: 42)
                    .offset(x: 16, y: -10)
            }
        }
        .opacity(speed.trusted ? 1 : 0.65)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Speed \(speed.displayKmh) kilometres an hour")
    }
}

/// The round Australian speed sign.
struct LimitSign: View {
    let limit: Int
    var size: CGFloat = 48

    var body: some View {
        Text("\(limit)")
            .font(.system(size: size * 0.4, weight: .heavy, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(.black)
            .frame(width: size, height: size)
            .background(Circle().fill(.white))
            .overlay(Circle().strokeBorder(Color.red, lineWidth: size * 0.11))
            .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
            .accessibilityLabel("Limit \(limit)")
    }
}

// MARK: - Warnings

struct AlertBanner: View {
    let alert: ActiveAlert
    let onDismiss: () -> Void

    private var placement: String {
        switch alert.relation {
        case .onRoute: return "on your route"
        case .sameRoad, .ahead: return "ahead"
        case .nearby: return "nearby"
        }
    }

    var body: some View {
        let style = ThreatStyle(alert.threat)
        HStack(spacing: 14) {
            Image(systemName: style.symbol)
                .font(.system(size: 24, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 52, height: 52)
                .background(Circle().fill(style.swiftUIColor))
            VStack(alignment: .leading, spacing: 2) {
                Text(alert.title)
                    .font(.headline)
                    .lineLimit(1)
                Text("\(TripFormat.maneuverDistance(alert.distanceM)) \(placement)")
                    .font(.subheadline.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 6)
            if let limit = alert.limit {
                LimitSign(limit: limit)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .radarGlassPanel(cornerRadius: 26, tint: style.swiftUIColor)
        .contentShape(Rectangle())
        .onTapGesture(perform: onDismiss)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Tap to dismiss")
    }
}

/// Pulses a red frame round the screen for the warnings worth not missing.
struct FlashOverlay: View {
    let count: Int
    @State private var opacity = 0.0

    var body: some View {
        Rectangle()
            .strokeBorder(Color.red, lineWidth: 16)
            .opacity(opacity)
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .onChange(of: count) { _, _ in pulse() }
    }

    private func pulse() {
        Task { @MainActor in
            for _ in 0..<2 {
                withAnimation(.easeOut(duration: 0.15)) { opacity = 0.85 }
                try? await Task.sleep(nanoseconds: 180_000_000)
                withAnimation(.easeIn(duration: 0.4)) { opacity = 0 }
                try? await Task.sleep(nanoseconds: 420_000_000)
            }
        }
    }
}

// MARK: - Turn-by-turn

struct ManeuverCard: View {
    let route: TripRoute
    let progress: RouteProgress?

    var body: some View {
        let step = progress?.currentStep ?? route.steps.first
        let instruction = step?.instruction ?? "Follow the route"
        let kind = ManeuverKind.classify(instruction)
        let distance = progress?.distanceToManeuverM ?? step?.distanceM ?? 0

        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 14) {
                Image(systemName: kind.symbolName)
                    .font(.system(size: 38, weight: .bold))
                    .frame(width: 54, height: 54)
                VStack(alignment: .leading, spacing: 0) {
                    Text(TripFormat.maneuverDistance(distance))
                        .font(.system(size: 30, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                    Text(instruction)
                        .font(.title3.weight(.semibold))
                        .lineLimit(2)
                        .minimumScaleFactor(0.75)
                }
                Spacer(minLength: 0)
            }
            if let next = progress?.nextStep, next.distanceM < 400,
               !next.instruction.trimmingCharacters(in: .whitespaces).isEmpty {
                HStack(spacing: 8) {
                    Text("Then")
                        .foregroundStyle(.secondary)
                    Image(systemName: ManeuverKind.classify(next.instruction).symbolName)
                    Text(next.instruction)
                        .lineLimit(1)
                }
                .font(.subheadline.weight(.semibold))
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .radarGlassPanel(cornerRadius: 26, tint: RadarGlass.route)
        .accessibilityElement(children: .combine)
    }
}

struct ArrivalCard: View {
    let place: Place
    let onDone: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "flag.checkered")
                .font(.system(size: 30, weight: .bold))
                .frame(width: 54, height: 54)
            VStack(alignment: .leading, spacing: 2) {
                Text("You've arrived")
                    .font(.title3.weight(.bold))
                Text(place.name)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Button("Done", action: onDone)
                .buttonStyle(.borderedProminent)
                .tint(RadarGlass.affirm)
        }
        .padding(16)
        .radarGlassPanel(cornerRadius: 26, tint: RadarGlass.affirm)
    }
}

struct FasterRouteBanner: View {
    let savesS: Double
    let onTake: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.triangle.branch")
                .font(.title3)
            VStack(alignment: .leading, spacing: 1) {
                Text("Faster route")
                    .font(.headline)
                Text("Saves \(TripFormat.duration(savesS))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Take it", action: onTake)
                .buttonStyle(.borderedProminent)
                .tint(RadarGlass.affirm)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.headline)
                    .frame(width: 36, height: 36)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Keep this route")
        }
        .padding(14)
        .radarGlassPanel(cornerRadius: 24, tint: RadarGlass.affirm)
    }
}

struct TripBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(TripFormat.arrival(after: model.remainingS))
                    .font(.title2.weight(.bold))
                    .monospacedDigit()
                Text("\(TripFormat.duration(model.remainingS)) · \(TripFormat.tripDistance(model.remainingM))")
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                if let stop = model.fuelStop {
                    Label("Via \(Place(station: stop).name)", systemImage: "fuelpump.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(RadarGlass.affirm)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            GlassCircleButton(systemImage: "fuelpump.fill", label: "Cheapest fuel on the way", size: 48,
                              foreground: RadarGlass.affirm) {
                model.openFuel()
            }
            Button {
                model.endTrip()
            } label: {
                Text("End")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(width: 64, height: 48)
                    .background(Capsule().fill(RadarGlass.warning))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("End route")
        }
        .padding(.leading, 18)
        .padding(.trailing, 10)
        .padding(.vertical, 10)
        .radarGlassPanel(cornerRadius: 30)
    }
}

// MARK: - Just driving

struct DrivingBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 10) {
            Button {
                model.openSearch()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .font(.headline)
                    Text("Where to?")
                        .font(.headline)
                    Spacer()
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 20)
                .frame(height: 56)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .radarGlassCapsule()

            GlassCircleButton(systemImage: "fuelpump.fill", label: "Cheapest fuel nearby",
                              foreground: RadarGlass.affirm) {
                model.openFuel()
            }
            GlassCircleButton(systemImage: "gearshape.fill", label: "Settings") {
                model.sheet = .settings
            }
        }
    }
}

// MARK: - Small things

struct StatusPill: View {
    let text: String
    let systemImage: String
    var tint: Color = RadarGlass.caution
    var action: (() -> Void)?

    var body: some View {
        Button {
            action?()
        } label: {
            Label(text, systemImage: systemImage)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.primary)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
        }
        .buttonStyle(.plain)
        .radarGlassCapsule(tint: tint)
        .disabled(action == nil)
    }
}

struct Toast: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.subheadline.weight(.semibold))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 18)
            .padding(.vertical, 11)
            .radarGlassCapsule(interactive: false)
            .transition(.move(edge: .top).combined(with: .opacity))
    }
}
