import CoreLocation
import Foundation
import Observation
import RadarKit
import SwiftUI
import UIKit

/// Which of the three states the driver is in.
enum TripMode: Equatable {
    /// Just driving: the map follows the car and warnings run.
    case driving
    /// A destination is chosen and the routes are on screen.
    case preview
    /// Following a route with turn-by-turn.
    case navigating
}

/// The one sheet on screen, if any.
enum ActiveSheet: Identifiable, Equatable {
    case search
    case fuel
    case report
    case settings
    case threat(Threat)
    case station(FuelStation)

    var id: String {
        switch self {
        case .search: return "search"
        case .fuel: return "fuel"
        case .report: return "report"
        case .settings: return "settings"
        case .threat(let threat): return "threat:\(threat.id)"
        case .station(let station): return "station:\(station.id)"
        }
    }
}

/// The warning on screen: raised by the engine, then kept current until the
/// car has passed it.
struct ActiveAlert: Equatable {
    let threat: Threat
    let level: AnnouncementLevel
    let relation: Relation
    var distanceM: Double
    var closestM: Double
    let raisedAt: Date

    var title: String { AlertEngine.label(threat) }
    var limit: Int? { AlertEngine.postedLimit(threat) }
}

/// Wires location to the alert engine, the router and the voice, and keeps
/// the screens fed. Everything the screens show comes from here.
@MainActor
@Observable
final class AppModel {

    // MARK: - Location

    private(set) var fix: Fix?
    private(set) var authorization: CLAuthorizationStatus = .notDetermined

    // MARK: - Warnings

    private(set) var cameras: [Threat] = []
    /// Bumped when the camera set changes, so the map rebuilds its pins once
    /// rather than comparing thousands of cameras every second.
    private(set) var camerasVersion = 0
    private(set) var hazards: [Threat] = []
    /// What the road authority or the reporter said about each live hazard.
    private(set) var hazardDetails: [String: ApiAlert] = [:]
    /// Planted from Settings, or by the demo drive.
    private(set) var testThreats: [Threat] = []
    private(set) var activeAlert: ActiveAlert?
    /// Bumped every time a warning wants the screen pulsed.
    private(set) var flashCount = 0
    /// Nil until the first request has been tried.
    private(set) var serverReachable: Bool?
    private(set) var cameraBundleVersion: Int64 = 0
    private(set) var hazardsUpdatedAt: Date?

    // MARK: - Trip

    private(set) var mode: TripMode = .driving
    private(set) var destination: Place?
    private(set) var options: [TripRoute] = []
    private(set) var selectedOption = 0
    private(set) var isRouting = false
    private(set) var routeError: String?
    private(set) var route: TripRoute?
    private(set) var progress: RouteProgress?
    private(set) var fuelStop: FuelStation?
    private(set) var fasterRoute: TripRoute?
    private(set) var hasArrived = false

    // MARK: - Map and screens

    /// The map follows the car until the driver moves it by hand.
    var followsCar = true
    /// Bumped to ask the map to fit the whole route on screen.
    private(set) var overviewRequest = 0
    var sheet: ActiveSheet?
    private(set) var toast: String?

    // MARK: - Fuel

    private(set) var fuelResult: FuelResult?
    private(set) var fuelLoading = false
    private(set) var fuelError: String?
    private(set) var fuelBrands: [FuelBrand] = []

    // MARK: - Settings

    private(set) var alertSettings: AlertSettings
    private(set) var fuelSettings: FuelSettings
    private(set) var prefs: AppPreferences
    private(set) var backend: BackendConfig
    private(set) var places: PlaceBook
    private(set) var hasOnboarded: Bool
    let isDemo: Bool

    let search = PlaceSearch()

    // MARK: - Plumbing

    private let location = LocationService()
    private let speech = SpeechService()
    private let cameraStore = CameraStore()
    @ObservationIgnored private var api: RadarApi?
    @ObservationIgnored private var engineState = EngineState()
    @ObservationIgnored private var guidanceMemory = GuidanceMemory()
    @ObservationIgnored private var rerouteGate = RerouteGate()
    @ObservationIgnored private var hazardTask: Task<Void, Never>?
    @ObservationIgnored private var trafficTask: Task<Void, Never>?
    @ObservationIgnored private var fuelTask: Task<Void, Never>?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var lastHazardCentre: RoutePoint?
    @ObservationIgnored private var routeWhenLocated = false
    @ObservationIgnored private var started = false

    init() {
        alertSettings = PreferenceStore.loadAlerts()
        fuelSettings = PreferenceStore.loadFuel()
        prefs = PreferenceStore.loadApp()
        backend = Backend.load()
        places = PlaceBook.load()
        let demo = ProcessInfo.processInfo.arguments.contains("-demo")
        isDemo = demo
        hasOnboarded = demo || PreferenceStore.hasOnboarded

        api = Backend.api(backend)
        authorization = location.authorization
        speech.volume = Float(prefs.voiceVolume)
        location.onFix = { [weak self] fix in self?.handle(fix) }
        location.onAuthorization = { [weak self] status in self?.authorization = status }
    }

    // MARK: - Derived

    var allThreats: [Threat] { cameras + hazards + testThreats }

    var selectedRoute: TripRoute? {
        options.indices.contains(selectedOption) ? options[selectedOption] : nil
    }

    var hasServer: Bool { backend.isUsable }

    var isLocationAuthorized: Bool {
        authorization == .authorizedWhenInUse || authorization == .authorizedAlways
    }

    var speed: SpeedReading { fix?.speed ?? SpeedReading(mps: 0, trusted: false) }

    /// The routes the map should draw, and which one is highlighted.
    var mapRoutes: [TripRoute] {
        switch mode {
        case .navigating: return route.map { [$0] } ?? []
        case .preview: return options
        case .driving: return []
        }
    }

    var highlightedRouteId: UUID? {
        mode == .navigating ? route?.id : selectedRoute?.id
    }

    /// Price pins: while choosing fuel, and the servo the trip goes through.
    var mapStations: [FuelStation] {
        var stations: [FuelStation] = []
        switch sheet {
        case .fuel?, .station?:
            stations = fuelResult?.stations ?? []
        default:
            break
        }
        if let fuelStop, !stations.contains(where: { $0.id == fuelStop.id }) {
            stations.append(fuelStop)
        }
        return stations
    }

    var cheapestStationId: String? { fuelResult?.stations.first?.id }

    /// Time and distance left, from the tracker when moving, the route when not.
    var remainingS: Double { progress?.durationRemainingS ?? route?.travelTimeS ?? 0 }
    var remainingM: Double { progress?.distanceRemainingM ?? route?.distanceM ?? 0 }

    private var speaksGuidance: Bool { prefs.voiceGuidance && !alertSettings.muted }

    // MARK: - Lifecycle

    func start() {
        guard !started else { return }
        started = true
        location.start()
        loadCameras()
        startHazardPolling()
        applyIdleTimer()
        if isDemo {
            Task { await runDemo() }
        }
    }

    func finishOnboarding() {
        hasOnboarded = true
        PreferenceStore.hasOnboarded = true
        if authorization == .notDetermined { location.requestPermission() }
    }

    func requestLocationPermission() {
        location.requestPermission()
    }

    func scenePhaseChanged(_ phase: ScenePhase) {
        if phase == .active {
            applyIdleTimer()
        } else {
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    private func applyIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = prefs.keepScreenOn
    }

    // MARK: - The tick

    private func handle(_ fix: Fix) {
        self.fix = fix
        if routeWhenLocated, mode == .preview {
            routeWhenLocated = false
            computeOptions()
        }
        if mode == .navigating { advance(fix) }
        checkAlerts(fix)
    }

    /// Turn-by-turn: progress, arrival, wrong turns, and the next prompt.
    private func advance(_ fix: Fix) {
        guard let route, !hasArrived else { return }
        guard let current = RouteTracker.progress(
            geometry: route.points,
            steps: route.steps,
            lat: fix.lat,
            lon: fix.lon,
            totalDurationS: route.travelTimeS
        ) else { return }
        progress = current

        if fuelStop != nil, let stopAlong = route.stopAlongM,
           current.distanceAlongM >= stopAlong - 60, !current.isOffRoute {
            // At the servo: the stop is done, the trip carries on.
            fuelStop = nil
        }

        if Guidance.hasArrived(current) {
            arrive(route)
            return
        }

        let nowMs = Int64(fix.timestamp.timeIntervalSince1970 * 1000)
        if rerouteGate.shouldReroute(
            progress: current, accuracyM: fix.accuracyM, speedMps: fix.speedMps, nowMs: nowMs
        ) {
            reroute(from: fix, announce: true)
            return
        }

        guard speaksGuidance, current.stepIndex < route.maneuverPoints.count else { return }
        let point = route.maneuverPoints[current.stepIndex]
        if let prompt = Guidance.prompt(
            progress: current, speedMps: fix.speedMps, maneuverPoint: point, memory: guidanceMemory
        ) {
            guidanceMemory.remember(prompt.band, at: point)
            speech.speak(prompt.text, urgent: prompt.band == .now)
        }
    }

    private func checkAlerts(_ fix: Fix) {
        let car = fix.carState
        let threats = allThreats
        engineState = AlertEngine.retirePassed(engineState, car: car, threats: threats)
        updateActiveAlert(fix)

        // Hand the engine the next few kilometres of route, so distances to
        // what is on it are measured along the road.
        var context: RouteContext?
        if mode == .navigating, let points = route?.points {
            let slice = RouteTracker.aheadSlice(geometry: points, lat: fix.lat, lon: fix.lon)
            if slice.count >= 2 { context = RouteContext(aheadGeometry: slice) }
        }

        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        guard let announcement = AlertEngine.evaluate(
            now: nowMs, car: car, threats: threats, state: engineState,
            settings: alertSettings, route: context
        ), let threat = threats.first(where: { $0.id == announcement.threatId })
        else { return }

        engineState = AlertEngine.record(engineState, announcement: announcement, now: nowMs)
        activeAlert = ActiveAlert(
            threat: threat,
            level: announcement.level,
            relation: announcement.relation,
            distanceM: announcement.distanceM,
            closestM: announcement.distanceM,
            raisedAt: Date()
        )
        if announcement.flash { flashCount += 1 }

        // Muting silences the voice, not the screen.
        guard !alertSettings.muted else { return }
        switch announcement.level {
        case .speak: speech.speak(announcement.spokenText)
        case .chime: speech.chime()
        }
    }

    /// Keep the banner's distance current, and drop it once the car is past.
    private func updateActiveAlert(_ fix: Fix) {
        guard var alert = activeAlert else { return }
        let distance = Geo.distanceM(fix.lat, fix.lon, alert.threat.lat, alert.threat.lon)
        let passed = engineState.retired.contains(alert.threat.id)
        let receding = distance > alert.closestM + 60
        let stale = Date().timeIntervalSince(alert.raisedAt) > 150
        if passed || receding || stale {
            activeAlert = nil
            return
        }
        alert.distanceM = distance
        alert.closestM = min(alert.closestM, distance)
        activeAlert = alert
    }

    func dismissAlert() {
        activeAlert = nil
    }

    // MARK: - Search and routes

    func openSearch() {
        search.setNear(fix?.coordinate)
        search.clear()
        sheet = .search
    }

    func choose(_ suggestion: SearchSuggestion) async {
        if let place = await search.resolve(suggestion) {
            preview(place)
        }
    }

    /// Show the ways to get somewhere.
    func preview(_ place: Place) {
        sheet = nil
        destination = place
        places.noteVisit(place)
        places.save()
        fuelStop = nil
        fasterRoute = nil
        route = nil
        progress = nil
        mode = .preview
        computeOptions()
    }

    /// Drop a pin by holding on the map.
    func previewPin(at coordinate: CLLocationCoordinate2D) {
        preview(
            Place(
                name: "Dropped pin",
                subtitle: String(format: "%.5f, %.5f", coordinate.latitude, coordinate.longitude),
                lat: coordinate.latitude,
                lon: coordinate.longitude
            )
        )
    }

    func computeOptions() {
        guard let destination else { return }
        guard let origin = fix?.coordinate else {
            options = []
            routeError = "Waiting for your location…"
            routeWhenLocated = true
            return
        }
        isRouting = true
        routeError = nil
        let stop = fuelStop
        let avoid = fuelSettings.avoid
        let threats = cameras + hazards + testThreats

        Task { [weak self] in
            do {
                var found: [TripRoute]
                if let stop {
                    found = [try await Directions.route(from: origin, via: stop, to: destination, avoid: avoid)]
                } else {
                    found = try await Directions.routes(from: origin, to: destination, avoid: avoid)
                }
                found = await AppModel.countThreats(on: found, threats: threats)
                guard let self, self.destination == destination, self.mode == .preview else { return }
                self.options = found
                self.selectedOption = 0
                self.isRouting = false
                self.followsCar = false
                self.overviewRequest += 1
            } catch {
                guard let self, self.destination == destination else { return }
                self.options = []
                self.isRouting = false
                self.routeError = "Couldn't find a route. Check your signal and try again."
            }
        }
    }

    /// What each route drives past. This is the comparison a general
    /// navigation app cannot make: four minutes longer, two fewer cameras.
    nonisolated private static func countThreats(on routes: [TripRoute], threats: [Threat]) async -> [TripRoute] {
        routes.map { route in
            var counted = route
            let on = RouteTracker.threatsOn(geometry: route.points, threats: threats)
            counted.cameraCount = on.filter(\.isCamera).count
            counted.hazardCount = on.count - counted.cameraCount
            return counted
        }
    }

    func selectOption(_ index: Int) {
        guard options.indices.contains(index) else { return }
        selectedOption = index
    }

    func setAvoid(_ avoid: Avoid, _ on: Bool) {
        var next = fuelSettings
        next.avoid.removeAll { $0 == avoid }
        if on { next.avoid.append(avoid) }
        update(fuel: next)
    }

    /// Set off: in this app, or handed to another one.
    func go(with app: NavApp = .inApp) {
        guard let option = selectedRoute, let destination else { return }
        if app == .inApp {
            startNavigation(option)
        } else {
            handOff(to: app, destination: destination)
        }
    }

    private func startNavigation(_ option: TripRoute) {
        route = option
        options = []
        mode = .navigating
        progress = nil
        hasArrived = false
        fasterRoute = nil
        guidanceMemory.reset()
        rerouteGate = RerouteGate()
        followsCar = true
        if speaksGuidance {
            speech.speak("Starting route to \(option.destination.name)")
        }
        startTrafficRefresh()
        if let fix { advance(fix) }
    }

    /// Open Waze, Google Maps or Apple Maps. Warnings carry on here, in the
    /// background, while the other app drives.
    private func handOff(to app: NavApp, destination: Place) {
        let stop = fuelStop
        let url: URL
        switch app {
        case .waze:
            let target = stop.map { Place(station: $0) } ?? destination
            url = NavHandoff.waze(lat: target.lat, lon: target.lon)
        case .googleMaps:
            if let stop {
                url = NavHandoff.googleMaps(
                    stopLat: stop.lat, stopLon: stop.lon,
                    destination: (lat: destination.lat, lon: destination.lon)
                )
            } else {
                url = NavHandoff.googleMaps(stopLat: destination.lat, stopLon: destination.lon, destination: nil)
            }
        case .appleMaps:
            let target = stop.map { Place(station: $0) } ?? destination
            url = NavHandoff.appleMaps(lat: target.lat, lon: target.lon)
        case .inApp:
            return
        }
        endTrip()
        UIApplication.shared.open(url)
        showToast("Warnings keep running in the background")
    }

    func endTrip() {
        trafficTask?.cancel()
        trafficTask = nil
        mode = .driving
        destination = nil
        options = []
        selectedOption = 0
        route = nil
        progress = nil
        fuelStop = nil
        fasterRoute = nil
        hasArrived = false
        routeError = nil
        isRouting = false
        routeWhenLocated = false
        followsCar = true
    }

    private func arrive(_ route: TripRoute) {
        hasArrived = true
        trafficTask?.cancel()
        if speaksGuidance, let last = route.maneuverPoints.last,
           guidanceMemory.highestBand(near: last) != .now {
            speech.speak("You have arrived at \(route.destination.name)")
        }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 12_000_000_000)
            guard let self, self.hasArrived else { return }
            self.endTrip()
        }
    }

    private func reroute(from fix: Fix, announce: Bool) {
        guard let destination, !isRouting else { return }
        isRouting = true
        fasterRoute = nil
        if announce, speaksGuidance { speech.speak("Rerouting") }
        let stop = fuelStop
        let avoid = fuelSettings.avoid
        Task { [weak self] in
            do {
                let fresh = try await AppModel.computeRoute(
                    from: fix.coordinate, to: destination, via: stop, avoid: avoid
                )
                guard let self, self.mode == .navigating else { return }
                self.adopt(fresh)
            } catch {
                self?.showToast("Couldn't reroute. Check your signal.")
            }
            self?.isRouting = false
        }
    }

    nonisolated private static func computeRoute(
        from origin: CLLocationCoordinate2D,
        to destination: Place,
        via stop: FuelStation?,
        avoid: [Avoid]
    ) async throws -> TripRoute {
        if let stop {
            return try await Directions.route(from: origin, via: stop, to: destination, avoid: avoid)
        }
        return try await Directions.routes(from: origin, to: destination, avoid: avoid, alternatives: false)[0]
    }

    private func adopt(_ fresh: TripRoute) {
        route = fresh
        rerouteGate.reset()
        if let fix { advance(fix) }
    }

    /// Re-ask for the route every few minutes so the ETA follows traffic, and
    /// offer a different road when it would save real time.
    private func startTrafficRefresh() {
        trafficTask?.cancel()
        trafficTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 240_000_000_000)
                guard !Task.isCancelled else { return }
                await self?.refreshForTraffic()
            }
        }
    }

    private func refreshForTraffic() async {
        guard mode == .navigating, !isRouting, !hasArrived,
              let destination, let fix, let progress, let current = route
        else { return }
        guard let fresh = try? await AppModel.computeRoute(
            from: fix.coordinate, to: destination, via: fuelStop, avoid: fuelSettings.avoid
        ) else { return }
        guard mode == .navigating, route?.id == current.id else { return }

        let remainingM = progress.distanceRemainingM
        let remainingS = progress.durationRemainingS
        let sameRoads = abs(fresh.distanceM - remainingM) <= max(1_000, remainingM * 0.04)
        if sameRoads {
            adopt(fresh)
        } else if fresh.travelTimeS < remainingS - 240 {
            fasterRoute = fresh
            if speaksGuidance {
                speech.speak("There's a faster route. It saves \(TripFormat.duration(remainingS - fresh.travelTimeS)).")
            }
        }
    }

    func takeFasterRoute() {
        guard let faster = fasterRoute else { return }
        fasterRoute = nil
        adopt(faster)
        showToast("Switched to the faster route")
    }

    func dismissFasterRoute() {
        fasterRoute = nil
    }

    // MARK: - Map

    func recenter() {
        followsCar = true
    }

    func showOverview() {
        followsCar = false
        overviewRequest += 1
    }

    func mapMovedByHand() {
        if followsCar { followsCar = false }
    }

    func select(_ threat: Threat) {
        sheet = .threat(threat)
    }

    func select(_ station: FuelStation) {
        sheet = .station(station)
    }

    // MARK: - Hazards and cameras

    private func loadCameras() {
        Task { [weak self] in
            guard let self else { return }
            await self.cameraStore.loadFromDisk()
            await self.applyCameras()
            if let api = self.api {
                await self.cameraStore.syncIfNeeded(api: api)
                await self.applyCameras()
            }
        }
    }

    private func applyCameras() async {
        let loaded = await cameraStore.cameras
        let version = await cameraStore.currentVersion
        guard version != cameraBundleVersion || loaded.count != cameras.count else { return }
        cameras = loaded
        cameraBundleVersion = version
        camerasVersion += 1
    }

    func syncCamerasNow() {
        guard let api else { return }
        Task { [weak self] in
            guard let self else { return }
            await self.cameraStore.syncIfNeeded(api: api)
            await self.applyCameras()
            self.showToast("\(self.cameras.count) cameras on the phone")
        }
    }

    private func startHazardPolling() {
        hazardTask?.cancel()
        hazardTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshHazards(force: false)
                try? await Task.sleep(nanoseconds: 30_000_000_000)
            }
        }
    }

    /// Live hazards in a box about 25 km across. Refetched as the car moves,
    /// and every minute and a half when it does not.
    func refreshHazards(force: Bool) async {
        guard let api, let fix else { return }
        if !force, let centre = lastHazardCentre, let updated = hazardsUpdatedAt {
            let moved = Geo.distanceM(centre.lat, centre.lon, fix.lat, fix.lon)
            if moved < 2_000, Date().timeIntervalSince(updated) < 90 { return }
        }
        let pad = 0.12
        do {
            let collection = try await api.alerts(
                minLon: fix.lon - pad, minLat: fix.lat - pad,
                maxLon: fix.lon + pad, maxLat: fix.lat + pad
            )
            hazards = ThreatMapper.fromAlerts(collection)
            hazardDetails = Dictionary(
                collection.features.map { ($0.properties.id, $0.properties) },
                uniquingKeysWith: { first, _ in first }
            )
            lastHazardCentre = fix.point
            hazardsUpdatedAt = Date()
            serverReachable = true
        } catch {
            // Keep the hazards already here: they carry their own expiry, so
            // an outage degrades to cameras only rather than to nothing.
            serverReachable = false
        }
    }

    // MARK: - Fuel

    func openFuel() {
        sheet = .fuel
        refreshFuel()
        loadBrandsIfNeeded()
    }

    /// The line the fuel search runs along: what is left of the trip, or the
    /// route being previewed. Nil means search around the car instead.
    private func fuelLine() -> [RoutePoint]? {
        if mode == .navigating, let route {
            guard let fix else { return route.points }
            let ahead = RouteTracker.aheadSlice(
                geometry: route.points, lat: fix.lat, lon: fix.lon, lengthM: .greatestFiniteMagnitude
            )
            return ahead.count >= 2 ? ahead : route.points
        }
        if mode == .preview, let selected = selectedRoute { return selected.points }
        return nil
    }

    func refreshFuel() {
        fuelTask?.cancel()
        guard let api else {
            fuelResult = nil
            fuelLoading = false
            fuelError = nil
            return
        }
        let settings = fuelSettings
        let line = fuelLine()
        let here = fix
        fuelLoading = true
        fuelError = nil

        fuelTask = Task { [weak self] in
            do {
                let result: FuelResult
                if let line, line.count >= 2 {
                    let geometry = Polyline.encode(AppModel.thinned(line))
                    result = try await api.fuelOnRoute(FuelRouteRequest(settings: settings, geometry: geometry))
                } else if let here {
                    result = try await api.fuelNear(lat: here.lat, lon: here.lon, radiusKm: 10, settings: settings)
                } else {
                    self?.fuelLoading = false
                    self?.fuelError = "Waiting for your location…"
                    return
                }
                guard !Task.isCancelled else { return }
                self?.fuelResult = result
                self?.fuelLoading = false
                self?.serverReachable = true
            } catch {
                guard !Task.isCancelled else { return }
                self?.fuelLoading = false
                self?.fuelError = "Fuel prices are unavailable right now."
            }
        }
    }

    /// Keep points at least this far apart: the server thins to 150 m anyway,
    /// and a cross-country line would otherwise be a large upload.
    nonisolated static func thinned(_ points: [RoutePoint], minGapM: Double = 60) -> [RoutePoint] {
        guard points.count > 2, let first = points.first, let last = points.last else { return points }
        var out = [first]
        for point in points.dropFirst().dropLast() {
            let previous = out[out.count - 1]
            if Geo.distanceM(previous.lat, previous.lon, point.lat, point.lon) >= minGapM {
                out.append(point)
            }
        }
        out.append(last)
        return out
    }

    func loadBrandsIfNeeded() {
        guard fuelBrands.isEmpty, let api else { return }
        Task { [weak self] in
            if let brands = try? await api.fuelBrands() {
                self?.fuelBrands = brands
            }
        }
    }

    /// Go to a servo: as a stop on this trip, or in another app.
    func choose(_ station: FuelStation, with app: NavApp? = nil) {
        sheet = nil
        let choice = app ?? fuelSettings.navApp
        switch choice {
        case .inApp:
            addStop(station)
        case .waze:
            endTrip()
            UIApplication.shared.open(NavHandoff.waze(lat: station.lat, lon: station.lon))
        case .googleMaps:
            let trip = destination
            endTrip()
            UIApplication.shared.open(
                NavHandoff.googleMaps(
                    stopLat: station.lat, stopLon: station.lon,
                    destination: trip.map { (lat: $0.lat, lon: $0.lon) }
                )
            )
        case .appleMaps:
            endTrip()
            UIApplication.shared.open(NavHandoff.appleMaps(lat: station.lat, lon: station.lon))
        }
    }

    private func addStop(_ station: FuelStation) {
        guard destination != nil else {
            // No trip yet: the servo is the trip.
            preview(Place(station: station))
            return
        }
        fuelStop = station
        switch mode {
        case .navigating:
            if let fix {
                showToast("Adding \(Place(station: station).name)")
                reroute(from: fix, announce: false)
            }
        case .preview, .driving:
            mode = .preview
            computeOptions()
        }
    }

    func removeStop() {
        fuelStop = nil
        switch mode {
        case .preview: computeOptions()
        case .navigating: if let fix { reroute(from: fix, announce: false) }
        case .driving: break
        }
    }

    // MARK: - Reports

    func report(_ kind: String) {
        sheet = nil
        guard let api else {
            showToast("Reports need the Radar AU server. Add it in Settings.")
            return
        }
        guard let fix else {
            showToast("Waiting for your location…")
            return
        }
        let request = ReportRequest(kind: kind, lat: fix.lat, lon: fix.lon, bearing: fix.courseDeg)
        Task { [weak self] in
            do {
                _ = try await api.report(request)
                self?.showToast("Thanks, reported")
                await self?.refreshHazards(force: true)
            } catch {
                self?.showToast("Couldn't send that report")
            }
        }
    }

    /// Confirm or deny somebody else's report. Only driver reports can be voted on.
    func vote(on threat: Threat, confirm: Bool) {
        sheet = nil
        let prefix = "community:"
        guard let api, threat.id.hasPrefix(prefix) else { return }
        let reportId = String(threat.id.dropFirst(prefix.count))
        Task { [weak self] in
            do {
                try await api.vote(reportId: reportId, confirm: confirm)
                self?.showToast(confirm ? "Thanks, confirmed" : "Thanks, marked as gone")
                await self?.refreshHazards(force: true)
            } catch {
                self?.showToast("Couldn't send that")
            }
        }
    }

    // MARK: - Settings

    func update(alerts: AlertSettings) {
        alertSettings = alerts
        PreferenceStore.saveAlerts(alerts)
        if alerts.muted { speech.stopAll() }
    }

    func toggleMute() {
        var next = alertSettings
        next.muted.toggle()
        update(alerts: next)
        showToast(next.muted ? "Voice off" : "Voice on")
    }

    func update(fuel: FuelSettings) {
        let avoidChanged = fuel.avoid != fuelSettings.avoid
        fuelSettings = fuel
        PreferenceStore.saveFuel(fuel)
        if sheet == .fuel { refreshFuel() }
        if avoidChanged, mode == .preview { computeOptions() }
    }

    func update(prefs next: AppPreferences) {
        prefs = next
        PreferenceStore.saveApp(next)
        speech.volume = Float(next.voiceVolume)
        applyIdleTimer()
    }

    func update(backend next: BackendConfig) {
        backend = next
        Backend.save(next)
        api = Backend.api(next)
        hazards = []
        hazardDetails = [:]
        fuelBrands = []
        fuelResult = nil
        serverReachable = nil
        lastHazardCentre = nil
        hazardsUpdatedAt = nil
        guard api != nil else { return }
        loadCameras()
        Task { [weak self] in await self?.refreshHazards(force: true) }
    }

    func toggleSaved(_ place: Place) {
        places.toggleSaved(place)
        places.save()
    }

    func removeRecent(_ place: Place) {
        places.removeRecent(place)
        places.save()
    }

    func clearRecents() {
        places.recents = []
        places.save()
    }

    func testVoice() {
        speech.speak("Speed camera, 400 metres")
    }

    // MARK: - Trying it without driving

    /// A pretend speed camera 600 m ahead. Everything downstream is real.
    func plantTestCamera() {
        guard let fix else {
            showToast("Waiting for your location…")
            return
        }
        let ahead = Geo.destination(lat: fix.lat, lon: fix.lon, bearingDeg: fix.courseDeg ?? 0, distanceM: 600)
        testThreats = [
            Threat(
                id: "test:camera:\(Int(Date().timeIntervalSince1970))",
                kind: "fixed_speed",
                lat: ahead.lat,
                lon: ahead.lon,
                severity: 2,
                confidence: 1,
                isCamera: true,
                speedLimit: 60
            ),
        ]
        showToast("Test camera placed 600 m ahead")
    }

    func clearTestThreats() {
        testThreats = []
        showToast("Test cameras removed")
    }

    /// Drive the current route, or a demo route, with a pretend car.
    func simulateDrive() {
        sheet = nil
        if mode == .preview, let option = selectedRoute {
            go(with: .inApp)
            testThreats = demoThreats(along: option.points)
            location.simulate(along: option.points, speedKmh: 70) { [weak self] in
                self?.showToast("Simulated drive finished")
            }
        } else if mode == .navigating, let route {
            testThreats = demoThreats(along: route.points)
            location.simulate(along: route.points, speedKmh: 70) { [weak self] in
                self?.showToast("Simulated drive finished")
            }
        } else {
            Task { await runDemo() }
        }
    }

    var isSimulating: Bool { location.isSimulating }

    func stopSimulation() {
        location.stopSimulation()
        showToast("Back to real GPS")
    }

    private func demoThreats(along line: [RoutePoint]) -> [Threat] {
        let cumulative = RouteGeometry.cumulativeDistances(line)
        func at(_ distance: Double) -> RoutePoint? {
            guard let total = cumulative.last, distance < total else { return nil }
            return RouteGeometry.point(atDistance: distance, in: line, cumulative: cumulative)
        }
        var threats: [Threat] = []
        if let p = at(700) {
            threats.append(Threat(id: "demo:camera", kind: "fixed_speed", lat: p.lat, lon: p.lon,
                                  severity: 2, confidence: 1, isCamera: true, speedLimit: 80))
        }
        if let p = at(3_500) {
            threats.append(Threat(id: "demo:police", kind: "police", lat: p.lat, lon: p.lon,
                                  severity: 2, confidence: 0.9))
        }
        if let p = at(6_500) {
            threats.append(Threat(id: "demo:roadwork", kind: "roadwork", lat: p.lat, lon: p.lon,
                                  severity: 1, confidence: 1))
        }
        return threats
    }

    /// A drive from the middle of Melbourne to the airport. With `-demo` on
    /// the command line this runs at launch; `-demoStage` picks the screen.
    private func runDemo() async {
        let start = CLLocationCoordinate2D(latitude: -37.8183, longitude: 144.9671)
        let airport = Place(name: "Melbourne Airport", subtitle: "Melbourne Airport VIC 3045", lat: -37.6690, lon: 144.8410)
        let stage = UserDefaults.standard.string(forKey: "demoStage") ?? "navigate"

        let found = (try? await Directions.routes(from: start, to: airport, avoid: [], alternatives: true)) ?? []
        let line = found.first?.points
            ?? [RoutePoint(lat: start.latitude, lon: start.longitude), airport.point]
        testThreats = demoThreats(along: line)

        switch stage {
        case "preview":
            location.simulate(along: line, speedKmh: 0)
            destination = airport
            options = await AppModel.countThreats(on: found, threats: allThreats)
            selectedOption = 0
            mode = .preview
            followsCar = false
            overviewRequest += 1
        case "fuel":
            location.simulate(along: line, speedKmh: 0)
            openFuel()
        case "search":
            location.simulate(along: line, speedKmh: 0)
            openSearch()
            search.update(query: "Lygon St")
        case "settings":
            location.simulate(along: line, speedKmh: 0)
            sheet = .settings
        default:
            location.simulate(along: line, speedKmh: 80) { [weak self] in
                self?.showToast("Demo drive finished")
            }
            if let first = found.first {
                destination = airport
                startNavigation(first)
            }
        }
    }

    // MARK: - Toasts

    func showToast(_ text: String) {
        toast = text
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_800_000_000)
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }
}
