import CoreLocation
import RadarKit
import SwiftUI
import UIKit

/// The one screen: the map, with the dashboard floating over it.
struct DriveView: View {
    @Environment(AppModel.self) private var model
    @State private var topHeight: CGFloat = 0
    @State private var bottomHeight: CGFloat = 0

    var body: some View {
        @Bindable var model = model

        ZStack {
            DriveMap(
                scene: scene,
                onSelectThreat: { model.select($0) },
                onSelectStation: { model.select($0) },
                onMovedByHand: { model.mapMovedByHand() },
                onLongPress: { model.previewPin(at: $0) }
            )
            .ignoresSafeArea()

            FlashOverlay(count: model.flashCount)

            VStack(spacing: 0) {
                top
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.size.height
                    } action: { height in
                        topHeight = height
                    }
                Spacer(minLength: 0)
                bottom
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.size.height
                    } action: { height in
                        bottomHeight = height
                    }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 4)
            .frame(maxWidth: 640)
        }
        .animation(.snappy(duration: 0.3), value: model.mode)
        .animation(.snappy(duration: 0.3), value: model.activeAlert?.threat.id)
        .animation(.snappy(duration: 0.3), value: model.toast)
        .sheet(item: $model.sheet) { sheet in
            SheetHost(sheet: sheet)
        }
        .sensoryFeedback(.warning, trigger: model.activeAlert?.threat.id)
    }

    private var scene: MapScene {
        var highlighted = Set<String>()
        if let cheapest = model.cheapestStationId { highlighted.insert(cheapest) }
        if let stop = model.fuelStop { highlighted.insert(stop.id) }
        return MapScene(
            fix: model.fix,
            cameras: model.cameras,
            camerasVersion: model.camerasVersion,
            showCameras: model.prefs.showCamerasOnMap,
            hazards: model.hazards + model.testThreats,
            routes: model.mapRoutes,
            highlightedRouteId: model.highlightedRouteId,
            destination: model.destination,
            stations: model.mapStations,
            highlightedStationIds: highlighted,
            followsCar: model.followsCar,
            navigating: model.mode == .navigating,
            overviewRequest: model.overviewRequest,
            mapKind: model.prefs.mapKind,
            showsTraffic: model.prefs.showsTraffic,
            drivingView3D: model.prefs.drivingView3D,
            topInset: topHeight,
            bottomInset: bottomHeight,
            sheet: sheetCover
        )
    }

    /// The sheets that leave the map showing, and how much of it they hide.
    private var sheetCover: SheetCover {
        switch model.sheet {
        case .fuel?: return .half
        case .station?: return .points(440)
        case .report?: return .points(430)
        case .threat?: return .points(330)
        case .search?, .settings?, nil: return .none
        }
    }

    // MARK: - Top

    private var top: some View {
        VStack(spacing: 8) {
            if model.mode == .navigating, let route = model.route {
                if model.hasArrived {
                    ArrivalCard(place: route.destination) { model.endTrip() }
                } else {
                    ManeuverCard(route: route, progress: model.progress)
                }
            }
            if let alert = model.activeAlert {
                AlertBanner(alert: alert) { model.dismissAlert() }
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            if let faster = model.fasterRoute {
                FasterRouteBanner(
                    savesS: max(model.remainingS - faster.travelTimeS, 60),
                    onTake: { model.takeFasterRoute() },
                    onDismiss: { model.dismissFasterRoute() }
                )
            }
            status
            if let toast = model.toast {
                Toast(text: toast)
            }
        }
        .padding(.top, 4)
    }

    @ViewBuilder
    private var status: some View {
        if model.authorization == .denied || model.authorization == .restricted {
            StatusPill(text: "Location is off. Tap to turn it on.", systemImage: "location.slash.fill",
                       tint: RadarGlass.warning) {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
        } else if model.isLocationAuthorized, model.fix == nil {
            StatusPill(text: "Finding your location…", systemImage: "location.fill", tint: RadarGlass.route)
        } else if !model.hasServer, !model.isDemo, model.mode == .driving {
            StatusPill(text: "Add your Radar AU server for cameras", systemImage: "antenna.radiowaves.left.and.right",
                       tint: RadarGlass.caution) {
                model.sheet = .settings
            }
        } else if model.serverReachable == false {
            StatusPill(text: "Offline. Cameras still work.", systemImage: "wifi.slash", tint: RadarGlass.caution)
        }
    }

    // MARK: - Bottom

    private var bottom: some View {
        VStack(spacing: 10) {
            HStack(alignment: .bottom) {
                Speedometer(speed: model.speed, limit: model.activeAlert?.limit)
                Spacer()
                controls
            }
            switch model.mode {
            case .driving:
                DrivingBar()
            case .preview:
                RoutePreviewPanel()
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            case .navigating:
                TripBar()
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }

    private var controls: some View {
        GlassGroup(spacing: 12) {
            VStack(spacing: 12) {
                if !model.followsCar {
                    GlassCircleButton(systemImage: "location.north.line.fill", label: "Follow the car",
                                      foreground: RadarGlass.route) {
                        model.recenter()
                    }
                }
                if model.mode == .navigating {
                    GlassCircleButton(systemImage: "map.fill", label: "Whole route") {
                        model.showOverview()
                    }
                }
                if model.hasServer {
                    GlassCircleButton(systemImage: "exclamationmark.bubble.fill", label: "Report",
                                      foreground: RadarGlass.caution) {
                        model.sheet = .report
                    }
                }
                GlassCircleButton(
                    systemImage: model.alertSettings.muted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                    label: model.alertSettings.muted ? "Turn voice on" : "Turn voice off",
                    foreground: model.alertSettings.muted ? RadarGlass.warning : .primary
                ) {
                    model.toggleMute()
                }
            }
        }
    }
}

/// Picks the sheet and how tall it sits.
struct SheetHost: View {
    let sheet: ActiveSheet

    var body: some View {
        switch sheet {
        case .search:
            SearchView()
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        case .fuel:
            FuelView()
                .presentationDetents([.medium, .large])
                .presentationBackgroundInteraction(.enabled(upThrough: .medium))
                .presentationDragIndicator(.visible)
        case .report:
            ReportView()
                .presentationDetents([.height(430)])
                .presentationDragIndicator(.visible)
        case .settings:
            SettingsView()
        case .threat(let threat):
            ThreatView(threat: threat)
                .presentationDetents([.height(330)])
                .presentationDragIndicator(.visible)
        case .station(let station):
            StationView(station: station)
                .presentationDetents([.height(440), .large])
                .presentationBackgroundInteraction(.enabled(upThrough: .height(440)))
                .presentationDragIndicator(.visible)
        }
    }
}
