import MapKit
import RadarKit
import SwiftUI
import UIKit

/// Everything the map draws, as plain values. SwiftUI hands the map a fresh
/// copy whenever any of it changes, and the coordinator works out what moved.
struct MapScene {
    var fix: Fix?
    var cameras: [Threat]
    var camerasVersion: Int
    var showCameras: Bool
    var hazards: [Threat]
    var routes: [TripRoute]
    var highlightedRouteId: UUID?
    var destination: Place?
    var stations: [FuelStation]
    var highlightedStationIds: Set<String>
    var followsCar: Bool
    var navigating: Bool
    var overviewRequest: Int
    var mapKind: MapKind
    var showsTraffic: Bool
    var drivingView3D: Bool
    var topInset: CGFloat
    var bottomInset: CGFloat
    var sheet: SheetCover
}

/// How much of the map a sheet hides from the bottom, so the car and the
/// route stay in the part that can be seen.
enum SheetCover: Equatable {
    case none
    /// The medium detent: about half the screen.
    case half
    case points(CGFloat)
}

/// Apple Maps under the dashboard.
///
/// MKMapView rather than SwiftUI's Map: a few thousand cameras need real
/// clustering and view reuse, and a driving camera that follows the GPS
/// course (not the compass, which a car's steel and speakers throw off) needs
/// per-fix control of the camera.
struct DriveMap: UIViewRepresentable {
    var scene: MapScene
    var onSelectThreat: (Threat) -> Void
    var onSelectStation: (FuelStation) -> Void
    var onMovedByHand: () -> Void
    var onLongPress: (CLLocationCoordinate2D) -> Void

    func makeCoordinator() -> MapCoordinator {
        MapCoordinator()
    }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView(frame: .zero)
        context.coordinator.attach(to: map)
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        context.coordinator.callbacks = MapCoordinator.Callbacks(
            threat: onSelectThreat,
            station: onSelectStation,
            moved: onMovedByHand,
            longPress: onLongPress
        )
        context.coordinator.apply(scene, to: map)
    }
}

@MainActor
final class MapCoordinator: NSObject, MKMapViewDelegate, UIGestureRecognizerDelegate {
    struct Callbacks {
        var threat: (Threat) -> Void = { _ in }
        var station: (FuelStation) -> Void = { _ in }
        var moved: () -> Void = {}
        var longPress: (CLLocationCoordinate2D) -> Void = { _ in }
    }

    var callbacks = Callbacks()

    private var cameraPins: [ThreatAnnotation] = []
    private var camerasVersion = -1
    private var camerasShown = true
    private var hazardPins: [String: ThreatAnnotation] = [:]
    private var stationPins: [String: StationAnnotation] = [:]
    private var destinationPin: DestinationAnnotation?
    private var routeKey = ""
    private var configurationKey = ""
    private let puck = PuckAnnotation()
    private var puckShown = false
    private var lastPuckFix: Date?
    private var lastCameraFix: Date?
    private var course = 0.0
    private var followsCar = true
    private var overviewRequest = 0
    private var drivingView3D = true
    private var navigating = false
    private var placedInitially = false
    /// The whole route is on screen and should stay framed while the panels
    /// around it change size.
    private var overviewActive = false
    private var overviewFrame: UIEdgeInsets = .zero
    private var overviewTask: Task<Void, Never>?
    private var latestScene: MapScene?
    private var cameraLayoutKey = ""

    func attach(to map: MKMapView) {
        map.delegate = self
        map.showsUserLocation = false
        map.showsCompass = true
        map.showsScale = false
        map.isPitchEnabled = true
        map.isRotateEnabled = true
        map.register(ThreatAnnotationView.self, forAnnotationViewWithReuseIdentifier: ThreatAnnotationView.reuseId)
        map.register(CameraClusterView.self,
                     forAnnotationViewWithReuseIdentifier: MKMapViewDefaultClusterAnnotationViewReuseIdentifier)
        map.register(StationAnnotationView.self, forAnnotationViewWithReuseIdentifier: StationAnnotationView.reuseId)
        map.register(PuckView.self, forAnnotationViewWithReuseIdentifier: PuckView.reuseId)
        map.register(MKMarkerAnnotationView.self, forAnnotationViewWithReuseIdentifier: "destination")

        // Our own recognisers sit alongside the map's, purely to notice that
        // a person moved the map, which is when following should stop.
        let pan = UIPanGestureRecognizer(target: self, action: #selector(movedByHand(_:)))
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(movedByHand(_:)))
        let rotate = UIRotationGestureRecognizer(target: self, action: #selector(movedByHand(_:)))
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(held(_:)))
        hold.minimumPressDuration = 0.6
        for recognizer in [pan, pinch, rotate, hold] as [UIGestureRecognizer] {
            recognizer.delegate = self
            map.addGestureRecognizer(recognizer)
        }

        // Somewhere sensible until the first fix: the whole country.
        map.setRegion(
            MKCoordinateRegion(
                center: CLLocationCoordinate2D(latitude: -28.5, longitude: 134.5),
                span: MKCoordinateSpan(latitudeDelta: 38, longitudeDelta: 38)
            ),
            animated: false
        )
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }

    @objc private func movedByHand(_ recognizer: UIGestureRecognizer) {
        guard recognizer.state == .began else { return }
        followsCar = false
        overviewActive = false
        callbacks.moved()
    }

    @objc private func held(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began, let map = recognizer.view as? MKMapView else { return }
        let point = recognizer.location(in: map)
        callbacks.longPress(map.convert(point, toCoordinateFrom: map))
    }

    // MARK: - Applying the scene

    func apply(_ scene: MapScene, to map: MKMapView) {
        latestScene = scene
        map.layoutMargins = UIEdgeInsets(top: scene.topInset, left: 8, bottom: scene.bottomInset, right: 8)
        applyConfiguration(scene, map)
        applyCameras(scene, map)
        applyHazards(scene, map)
        applyStations(scene, map)
        applyRoutes(scene, map)
        applyDestination(scene, map)
        applyPuck(scene, map)
        applyCamera(scene, map)
    }

    private func applyConfiguration(_ scene: MapScene, _ map: MKMapView) {
        let key = "\(scene.mapKind.rawValue)|\(scene.showsTraffic)"
        guard key != configurationKey else { return }
        configurationKey = key
        let interesting = MKPointOfInterestFilter(including: [.gasStation, .evCharger, .parking, .restroom])
        switch scene.mapKind {
        case .standard:
            let configuration = MKStandardMapConfiguration(elevationStyle: .realistic, emphasisStyle: .muted)
            configuration.showsTraffic = scene.showsTraffic
            configuration.pointOfInterestFilter = interesting
            map.preferredConfiguration = configuration
        case .hybrid:
            let configuration = MKHybridMapConfiguration(elevationStyle: .realistic)
            configuration.showsTraffic = scene.showsTraffic
            configuration.pointOfInterestFilter = interesting
            map.preferredConfiguration = configuration
        }
    }

    private func applyCameras(_ scene: MapScene, _ map: MKMapView) {
        guard scene.camerasVersion != camerasVersion || scene.showCameras != camerasShown else { return }
        camerasVersion = scene.camerasVersion
        camerasShown = scene.showCameras
        map.removeAnnotations(cameraPins)
        cameraPins = scene.showCameras ? scene.cameras.map { ThreatAnnotation($0) } : []
        map.addAnnotations(cameraPins)
    }

    /// Live hazards and test cameras: few enough to compare by id each time.
    private func applyHazards(_ scene: MapScene, _ map: MKMapView) {
        let wanted = Set(scene.hazards.map(\.id))
        let gone = hazardPins.filter { !wanted.contains($0.key) }
        if !gone.isEmpty {
            map.removeAnnotations(Array(gone.values))
            for id in gone.keys { hazardPins[id] = nil }
        }
        let fresh = scene.hazards.filter { hazardPins[$0.id] == nil }.map { ThreatAnnotation($0) }
        for pin in fresh { hazardPins[pin.threat.id] = pin }
        if !fresh.isEmpty { map.addAnnotations(fresh) }
    }

    private func applyStations(_ scene: MapScene, _ map: MKMapView) {
        func key(_ station: FuelStation) -> String {
            "\(station.id)|\(station.fuel)|\(station.price)|\(scene.highlightedStationIds.contains(station.id))"
        }
        let wanted = Dictionary(scene.stations.map { (key($0), $0) }, uniquingKeysWith: { first, _ in first })
        let gone = stationPins.filter { wanted[$0.key] == nil }
        if !gone.isEmpty {
            map.removeAnnotations(Array(gone.values))
            for id in gone.keys { stationPins[id] = nil }
        }
        var fresh: [StationAnnotation] = []
        for (id, station) in wanted where stationPins[id] == nil {
            let pin = StationAnnotation(station, highlighted: scene.highlightedStationIds.contains(station.id))
            stationPins[id] = pin
            fresh.append(pin)
        }
        if !fresh.isEmpty { map.addAnnotations(fresh) }
    }

    private func applyRoutes(_ scene: MapScene, _ map: MKMapView) {
        let key = scene.routes.map(\.id.uuidString).joined(separator: ",")
            + "|" + (scene.highlightedRouteId?.uuidString ?? "")
        guard key != routeKey else { return }
        routeKey = key
        map.removeOverlays(map.overlays)

        // Alternatives first, so the chosen route draws over them.
        for route in scene.routes where route.id != scene.highlightedRouteId {
            let coordinates = route.coordinates
            let line = RouteLine(coordinates: coordinates, count: coordinates.count)
            line.role = .alternate
            map.addOverlay(line, level: .aboveRoads)
        }
        if let id = scene.highlightedRouteId, let route = scene.routes.first(where: { $0.id == id }) {
            let coordinates = route.coordinates
            let casing = RouteLine(coordinates: coordinates, count: coordinates.count)
            casing.role = .casing
            let main = RouteLine(coordinates: coordinates, count: coordinates.count)
            main.role = .primary
            map.addOverlay(casing, level: .aboveRoads)
            map.addOverlay(main, level: .aboveRoads)
        }
    }

    private func applyDestination(_ scene: MapScene, _ map: MKMapView) {
        if let current = destinationPin, current.place.id == scene.destination?.id { return }
        if let current = destinationPin {
            map.removeAnnotation(current)
            destinationPin = nil
        }
        if let place = scene.destination {
            let pin = DestinationAnnotation(place)
            destinationPin = pin
            map.addAnnotation(pin)
        }
    }

    private func applyPuck(_ scene: MapScene, _ map: MKMapView) {
        guard let fix = scene.fix else {
            if puckShown {
                map.removeAnnotation(puck)
                puckShown = false
            }
            return
        }
        if let heading = fix.courseDeg { course = heading }

        if !puckShown {
            puck.coordinate = fix.coordinate
            map.addAnnotation(puck)
            puckShown = true
        } else if fix.timestamp != lastPuckFix {
            let duration = Self.stepDuration(from: lastPuckFix, to: fix.timestamp)
            let puck = self.puck
            UIView.animate(withDuration: duration, delay: 0,
                           options: [.curveLinear, .beginFromCurrentState, .allowUserInteraction]) {
                puck.coordinate = fix.coordinate
            }
        }
        lastPuckFix = fix.timestamp
        rotatePuck(map)
    }

    private func rotatePuck(_ map: MKMapView) {
        (map.view(for: puck) as? PuckView)?.setHeading(course - map.camera.heading)
    }

    private func applyCamera(_ scene: MapScene, _ map: MKMapView) {
        let resumed = scene.followsCar && !followsCar
        followsCar = scene.followsCar
        navigating = scene.navigating
        drivingView3D = scene.drivingView3D
        if followsCar {
            overviewActive = false
            overviewTask?.cancel()
        }

        if scene.overviewRequest != overviewRequest {
            overviewRequest = scene.overviewRequest
            overviewActive = true
            overviewFrame = visibleFrame(scene, map)
            scheduleOverview(map)
            return
        }
        if overviewActive, !followsCar {
            // The panels round the route are still settling, or changed
            // size: frame the route once they stop.
            let frame = visibleFrame(scene, map)
            if abs(frame.top - overviewFrame.top) > 12 || abs(frame.bottom - overviewFrame.bottom) > 12 {
                overviewFrame = frame
                scheduleOverview(map)
            }
            return
        }
        guard followsCar, let fix = scene.fix else { return }

        // A sheet opening or the dashboard changing moves where the car
        // should sit, even when no new fix has arrived.
        let layoutKey = "\(Int(visibleFrame(scene, map).bottom))|\(navigating)|\(drivingView3D)|\(Int(map.bounds.height))"
        let relaid = layoutKey != cameraLayoutKey
        cameraLayoutKey = layoutKey

        let first = !placedInitially
        guard fix.timestamp != lastCameraFix || resumed || first || relaid else { return }
        let duration: TimeInterval
        if first {
            duration = 0
        } else if resumed || (relaid && fix.timestamp == lastCameraFix) {
            duration = 0.5
        } else {
            duration = Self.stepDuration(from: lastCameraFix, to: fix.timestamp)
        }
        lastCameraFix = fix.timestamp
        placedInitially = true

        let camera = followCamera(for: fix, scene: scene, map: map)
        if relaid {
            DebugLog.write("follow bounds=\(map.bounds.size) safe=\(map.safeAreaInsets) frame=\(visibleFrame(scene, map)) distance=\(Int(camera.centerCoordinateDistance)) pitch=\(camera.pitch)")
        }
        if duration == 0 {
            map.camera = camera
        } else {
            UIView.animate(withDuration: duration, delay: 0,
                           options: [.curveLinear, .beginFromCurrentState, .allowUserInteraction]) {
                map.camera = camera
            }
        }
    }

    /// The part of the map not hidden by the status bar, the dashboard or a
    /// sheet, as insets from the map's own edges.
    private func visibleFrame(_ scene: MapScene, _ map: MKMapView) -> UIEdgeInsets {
        let safe = map.safeAreaInsets
        let sheet: CGFloat
        switch scene.sheet {
        case .none: sheet = 0
        case .half: sheet = map.bounds.height * 0.5
        case .points(let points): sheet = points
        }
        return UIEdgeInsets(
            top: safe.top + scene.topInset,
            left: safe.left,
            bottom: max(safe.bottom + scene.bottomInset + 4, sheet),
            right: safe.right
        )
    }

    /// Course up and tilted, further out the faster the car goes, with the
    /// car low in the part of the map that can be seen and the road ahead
    /// filling the rest.
    private func followCamera(for fix: Fix, scene: MapScene, map: MKMapView) -> MKMapCamera {
        let speedKmh = fix.speed.kmh
        let distance = min(max(450 + speedKmh * 13, 450), 2_400)
        let heading = drivingView3D ? course : 0
        let pitch: Double = drivingView3D ? (navigating ? 60 : 48) : 0

        // Three quarters of the way down the screen, or just above whatever
        // covers the bottom of it. The top is left out on purpose, so a
        // warning banner coming and going does not move the map.
        let height = Double(map.bounds.height)
        let bottom = Double(visibleFrame(scene, map).bottom)
        let carY = max(min(height * 0.75, height - bottom - 60), height * 0.3)
        let lookAhead = FollowCamera.lookAhead(distanceM: distance, pitchDeg: pitch, carAtY: carY, viewHeight: height)

        let centre = Geo.destination(lat: fix.lat, lon: fix.lon, bearingDeg: heading, distanceM: lookAhead)
        return MKMapCamera(
            lookingAtCenter: CLLocationCoordinate2D(latitude: centre.lat, longitude: centre.lon),
            fromDistance: distance,
            pitch: CGFloat(pitch),
            heading: heading
        )
    }

    /// Frames the route a moment from now, once a panel that is appearing
    /// has its final size, so the map moves once rather than twice.
    private func scheduleOverview(_ map: MKMapView) {
        overviewTask?.cancel()
        overviewTask = Task { @MainActor [weak self, weak map] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled, let self, let map, self.overviewActive, !self.followsCar,
                  let scene = self.latestScene
            else { return }
            self.showOverview(scene, map)
        }
    }

    /// The whole trip on screen, flat and north up.
    private func showOverview(_ scene: MapScene, _ map: MKMapView) {
        var rect = map.overlays.reduce(MKMapRect.null) { $0.union($1.boundingMapRect) }
        var extras: [CLLocationCoordinate2D] = []
        if let fix = scene.fix { extras.append(fix.coordinate) }
        if let destination = scene.destination { extras.append(destination.coordinate) }
        for coordinate in extras {
            let point = MKMapPoint(coordinate)
            rect = rect.union(MKMapRect(x: point.x, y: point.y, width: 1, height: 1))
        }
        guard !rect.isNull else { return }

        if map.camera.pitch != 0 || map.camera.heading != 0, let flat = map.camera.copy() as? MKMapCamera {
            flat.pitch = 0
            flat.heading = 0
            map.camera = flat
        }
        let frame = visibleFrame(scene, map)
        overviewFrame = frame

        // MapKit already fits inside its layout margins, which carry the
        // safe area and the dashboard, and adds this padding on top. So pad
        // only for what the margins miss, such as a sheet, plus breathing room.
        let guide = map.layoutMarginsGuide.layoutFrame
        let margins = UIEdgeInsets(
            top: guide.minY,
            left: guide.minX,
            bottom: map.bounds.height - guide.maxY,
            right: map.bounds.width - guide.maxX
        )
        let padding = Self.leaveRoom(
            UIEdgeInsets(
                top: max(frame.top - margins.top, 0) + 36,
                left: max(frame.left - margins.left, 0) + 28,
                bottom: max(frame.bottom - margins.bottom, 0) + 36,
                right: max(frame.right - margins.right, 0) + 28
            ),
            in: guide.size
        )
        DebugLog.write("overview bounds=\(map.bounds.size) margins=\(margins) frame=\(frame) padding=\(padding)")
        map.setVisibleMapRect(rect, edgePadding: padding, animated: true)
    }

    /// Shrinks padding that would leave too little map to fit a route into.
    static func leaveRoom(_ insets: UIEdgeInsets, in size: CGSize, minimum: CGFloat = 140) -> UIEdgeInsets {
        var out = insets
        let vertical = insets.top + insets.bottom
        if size.height > 0, vertical > size.height - minimum {
            let scale = max(size.height - minimum, 0) / vertical
            out.top *= scale
            out.bottom *= scale
        }
        let horizontal = insets.left + insets.right
        if size.width > 0, horizontal > size.width - minimum {
            let scale = max(size.width - minimum, 0) / horizontal
            out.left *= scale
            out.right *= scale
        }
        return out
    }

    private static func stepDuration(from previous: Date?, to next: Date) -> TimeInterval {
        guard let previous else { return 0.5 }
        return min(max(next.timeIntervalSince(previous), 0.2), 1.2)
    }

    // MARK: - MKMapViewDelegate

    func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
        switch annotation {
        case is PuckAnnotation:
            return mapView.dequeueReusableAnnotationView(withIdentifier: PuckView.reuseId, for: annotation)
        case is ThreatAnnotation:
            return mapView.dequeueReusableAnnotationView(withIdentifier: ThreatAnnotationView.reuseId, for: annotation)
        case is MKClusterAnnotation:
            return mapView.dequeueReusableAnnotationView(
                withIdentifier: MKMapViewDefaultClusterAnnotationViewReuseIdentifier, for: annotation
            )
        case is StationAnnotation:
            return mapView.dequeueReusableAnnotationView(withIdentifier: StationAnnotationView.reuseId, for: annotation)
        case is DestinationAnnotation:
            let view = mapView.dequeueReusableAnnotationView(withIdentifier: "destination", for: annotation)
            if let marker = view as? MKMarkerAnnotationView {
                marker.markerTintColor = UIColor(red: 0.89, green: 0.22, blue: 0.24, alpha: 1)
                marker.glyphImage = UIImage(systemName: "flag.checkered")
                marker.displayPriority = .required
                marker.titleVisibility = .adaptive
                marker.canShowCallout = false
            }
            return view
        default:
            return nil
        }
    }

    func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
        guard let line = overlay as? RouteLine else { return MKOverlayRenderer(overlay: overlay) }
        let renderer = MKPolylineRenderer(polyline: line)
        renderer.lineCap = .round
        renderer.lineJoin = .round
        switch line.role {
        case .casing:
            renderer.strokeColor = UIColor(red: 0.04, green: 0.25, blue: 0.60, alpha: 1)
            renderer.lineWidth = 12
        case .primary:
            renderer.strokeColor = UIColor(red: 0.29, green: 0.66, blue: 1.0, alpha: 1)
            renderer.lineWidth = 7.5
        case .alternate:
            renderer.strokeColor = UIColor(white: 0.55, alpha: 0.9)
            renderer.lineWidth = 7
        }
        return renderer
    }

    func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
        guard let annotation = view.annotation else { return }
        mapView.deselectAnnotation(annotation, animated: false)
        switch annotation {
        case let pin as ThreatAnnotation:
            callbacks.threat(pin.threat)
        case let pin as StationAnnotation:
            callbacks.station(pin.station)
        case let cluster as MKClusterAnnotation:
            followsCar = false
            callbacks.moved()
            mapView.showAnnotations(cluster.memberAnnotations, animated: true)
        default:
            break
        }
    }

    func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) {
        rotatePuck(mapView)
    }
}

