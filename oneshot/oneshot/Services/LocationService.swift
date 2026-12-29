import Foundation
import CoreLocation
import Combine

/// On-device location (When In Use). Used for "near you" in Things To Do and the
/// check-in "are you at the spot?" sanity check. NEVER sent to the server or stored
/// (CLAUDE.md §4.2) — callers only compute distances locally.
@MainActor
final class LocationService: NSObject, ObservableObject {
    /// Fallback when location is off: UChicago main quad.
    static let campus = CLLocation(latitude: 41.7886, longitude: -87.5987)

    @Published private(set) var authorization: CLAuthorizationStatus
    @Published private(set) var lastLocation: CLLocation?

    private let manager = CLLocationManager()
    private var waiters: [CheckedContinuation<CLLocation?, Never>] = []
    private var authWaiters: [CheckedContinuation<Void, Never>] = []

    override init() {
        authorization = manager.authorizationStatus
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    var isAuthorized: Bool {
        authorization == .authorizedWhenInUse || authorization == .authorizedAlways
    }

    var isDenied: Bool {
        authorization == .denied || authorization == .restricted
    }

    /// Ask for When-In-Use permission if we haven't yet; returns once the user answers.
    func requestPermissionIfNeeded() async {
        guard authorization == .notDetermined else { return }
        await withCheckedContinuation { cont in
            authWaiters.append(cont)
            manager.requestWhenInUseAuthorization()
        }
    }

    /// One-shot fix. Returns a recent cached fix if fresh (< 2 min), nil if
    /// unauthorized / failed / timed out (10s).
    func currentLocation() async -> CLLocation? {
        await requestPermissionIfNeeded()
        guard isAuthorized else { return nil }
        if let last = lastLocation, -last.timestamp.timeIntervalSinceNow < 120 {
            return last
        }
        let timeout = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            self?.resolve(nil)
        }
        defer { timeout.cancel() }
        return await withCheckedContinuation { cont in
            waiters.append(cont)
            if waiters.count == 1 { manager.requestLocation() }
        }
    }

    private func resolve(_ location: CLLocation?) {
        if let location { lastLocation = location }
        let pending = waiters
        waiters.removeAll()
        pending.forEach { $0.resume(returning: location) }
    }
}

extension LocationService: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            self.authorization = status
            guard status != .notDetermined else { return }
            let pending = self.authWaiters
            self.authWaiters.removeAll()
            pending.forEach { $0.resume() }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let loc = locations.last
        Task { @MainActor in self.resolve(loc) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        print("⚠️ Location error: \(error)")
        Task { @MainActor in self.resolve(nil) }
    }
}

extension CLLocationDistance {
    /// "120 m" / "1.4 km" — campus-scale, metric like Apple Maps' default outside the US;
    /// MeasurementFormatter picks the user's locale units.
    var friendlyDistance: String {
        let f = MeasurementFormatter()
        f.unitOptions = .naturalScale
        f.numberFormatter.maximumFractionDigits = self < 1000 ? 0 : 1
        return f.string(from: Measurement(value: self, unit: UnitLength.meters))
    }
}
