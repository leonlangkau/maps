import CoreLocation
import Foundation
import RadarKit

/// One GPS fix, cleaned up for the rest of the app.
struct Fix: Equatable {
    let lat: Double
    let lon: Double
    /// The steadied speed, and whether the fix behind it was worth believing.
    let speed: SpeedReading
    /// Which way the car is travelling. Nil when stopped or unknown, because a
    /// parked car's GPS course is noise.
    let courseDeg: Double?
    let accuracyM: Double
    let timestamp: Date
    let stationaryForMs: Int64

    var speedMps: Double { speed.mps }
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }
    var point: RoutePoint { RoutePoint(lat: lat, lon: lon) }

    var carState: CarState {
        CarState(
            lat: lat,
            lon: lon,
            speedMps: speed.mps,
            headingDeg: courseDeg,
            stationaryForMs: stationaryForMs
        )
    }
}

/// CoreLocation calls its delegate on the thread that created the manager,
/// which here is the main thread. This small object takes those calls so the
/// service itself can stay on the main actor.
private final class LocationDelegateProxy: NSObject, CLLocationManagerDelegate {
    var onLocations: (([CLLocation]) -> Void)?
    var onAuthorization: ((CLAuthorizationStatus) -> Void)?

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        onLocations?(locations)
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        onAuthorization?(manager.authorizationStatus)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // Tunnels and car parks. The next fix recovers on its own.
    }
}

/// Wraps CoreLocation and hands out clean fixes.
///
/// Two things matter here that CoreLocation does not do for you: a heading is
/// only meaningful when the car is moving, and "stopped" has to be measured
/// over time rather than read off one fix.
@MainActor
final class LocationService {
    var onFix: (@MainActor (Fix) -> Void)?
    var onAuthorization: (@MainActor (CLAuthorizationStatus) -> Void)?

    private(set) var authorization: CLAuthorizationStatus
    private(set) var isRunning = false

    private let manager = CLLocationManager()
    private let proxy = LocationDelegateProxy()
    private let filter = SpeedFilter()
    private var stationarySince: Date?
    private var backgroundSession: CLBackgroundActivitySession?

    private var simulation: Task<Void, Never>?
    private var simulationId = UUID()
    var isSimulating: Bool { simulation != nil }

    /// Below this a GPS course is the receiver wandering, not the car pointing.
    private let minimumCourseSpeedMps = 2.0

    init() {
        authorization = manager.authorizationStatus
        manager.delegate = proxy
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.activityType = .automotiveNavigation
        manager.distanceFilter = kCLDistanceFilterNone
        // Keeps warnings coming with the screen off, which is the normal way
        // to drive with a phone in a cradle.
        manager.pausesLocationUpdatesAutomatically = false

        proxy.onLocations = { [weak self] locations in
            MainActor.assumeIsolated { self?.ingest(locations) }
        }
        proxy.onAuthorization = { [weak self] status in
            MainActor.assumeIsolated { self?.authorizationChanged(status) }
        }
    }

    var isAuthorized: Bool {
        authorization == .authorizedWhenInUse || authorization == .authorizedAlways
    }

    func requestPermission() {
        manager.requestWhenInUseAuthorization()
    }

    /// Start listening. With "while using" permission and the background mode,
    /// updates keep coming after the app leaves the screen, with the blue
    /// location pill showing, which is what lets warnings run under Waze.
    func start() {
        guard isAuthorized, !isRunning else { return }
        isRunning = true
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        if backgroundSession == nil {
            backgroundSession = CLBackgroundActivitySession()
        }
        manager.startUpdatingLocation()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
        backgroundSession?.invalidate()
        backgroundSession = nil
    }

    private func authorizationChanged(_ status: CLAuthorizationStatus) {
        authorization = status
        onAuthorization?(status)
        if isAuthorized { start() } else { stop() }
    }

    private func ingest(_ locations: [CLLocation]) {
        // A simulated drive owns the position until it ends.
        guard simulation == nil, let fix = locations.last, fix.horizontalAccuracy >= 0 else { return }
        publish(
            lat: fix.coordinate.latitude,
            lon: fix.coordinate.longitude,
            rawSpeedMps: fix.speed,
            speedAccuracyMps: fix.speedAccuracy,
            course: fix.course,
            accuracyM: fix.horizontalAccuracy,
            timestamp: fix.timestamp
        )
    }

    private func publish(
        lat: Double,
        lon: Double,
        rawSpeedMps: Double,
        speedAccuracyMps: Double,
        course: Double,
        accuracyM: Double,
        timestamp: Date
    ) {
        let reading = filter.update(
            SpeedSample(
                rawMps: rawSpeedMps,
                // CoreLocation reports a negative accuracy when the reading is
                // not to be trusted, which the filter already understands.
                accuracyMps: speedAccuracyMps,
                timestampMs: Int64(timestamp.timeIntervalSince1970 * 1000)
            )
        )

        if reading.mps < 1.0 {
            if stationarySince == nil { stationarySince = timestamp }
        } else {
            stationarySince = nil
        }
        let stationaryForMs = stationarySince.map {
            Int64(timestamp.timeIntervalSince($0) * 1000)
        } ?? 0

        let courseDeg: Double? = reading.mps >= minimumCourseSpeedMps && course >= 0 ? course : nil

        onFix?(
            Fix(
                lat: lat,
                lon: lon,
                speed: reading,
                courseDeg: courseDeg,
                accuracyM: accuracyM,
                timestamp: timestamp,
                stationaryForMs: stationaryForMs
            )
        )
    }

    // MARK: - Simulated drive

    /// Drive a pretend car along a line. Everything downstream is the real
    /// code path: the alert engine, the voice, turn-by-turn and the map.
    func simulate(along points: [RoutePoint], speedKmh: Double, onFinish: (@MainActor () -> Void)? = nil) {
        stopSimulation()
        let simulator = DriveSimulator(points: points)
        guard simulator.lengthM > 0 else { return }

        filter.reset()
        stationarySince = nil
        let id = UUID()
        simulationId = id
        let speedMps = speedKmh / 3.6
        let started = Date()

        simulation = Task { [weak self] in
            while !Task.isCancelled {
                let distance = Date().timeIntervalSince(started) * speedMps
                guard distance <= simulator.lengthM,
                      let sample = simulator.sample(atDistance: distance)
                else { break }
                self?.publish(
                    lat: sample.lat,
                    lon: sample.lon,
                    rawSpeedMps: speedMps,
                    speedAccuracyMps: 0.3,
                    course: sample.courseDeg,
                    accuracyM: 5,
                    timestamp: Date()
                )
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
            guard let self, self.simulationId == id else { return }
            self.simulation = nil
            self.filter.reset()
            onFinish?()
        }
    }

    func stopSimulation() {
        simulationId = UUID()
        simulation?.cancel()
        simulation = nil
    }
}
