import BeamCore
import CoreLocation
import MapKit
import Observation

/// 找现在在哪：只在“发送位置”那一页开着时定位，关掉就停。
@MainActor @Observable
final class LocationFinder: NSObject {
    struct Fix: Equatable, Sendable {
        var latitude: Double
        var longitude: Double
        /// 误差（米）。
        var accuracy: Double
    }

    private(set) var fix: Fix?
    /// 地址（苹果的反查给的），查不到是 nil。
    private(set) var place: String?
    private(set) var isDenied = false
    /// 位置够准了，或者等了一阵也就这么准：可以发了。
    private(set) var isSettled = false
    /// 一直定不到。
    private(set) var hasFailed = false

    @ObservationIgnored private let manager = CLLocationManager()
    @ObservationIgnored private var deadline: Task<Void, Never>?
    @ObservationIgnored private var geocoding: Task<Void, Never>?
    @ObservationIgnored private var geocoded: Fix?
    /// 等够时间了：再来的位置准不准都能发。
    @ObservationIgnored private var hasWaited = false

    /// 这么准就不用再等。
    private static let goodAccuracy: Double = 50
    private static let patience = Duration.seconds(8)

    func start() {
        manager.desiredAccuracy = kCLLocationAccuracyBest
        // 设了代理系统马上回报一次授权状态，从那里接着走。
        manager.delegate = self
    }

    func stop() {
        manager.stopUpdatingLocation()
        manager.delegate = nil
        deadline?.cancel()
        geocoding?.cancel()
    }

    private func authorizationChanged(_ status: CLAuthorizationStatus) {
        switch status {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .denied, .restricted:
            isDenied = true
        default:
            isDenied = false
            hasFailed = false
            manager.startUpdatingLocation()
            deadline?.cancel()
            deadline = Task { [weak self] in
                do { try await Task.sleep(for: Self.patience) } catch { return }
                guard let self else { return }
                self.hasWaited = true
                if self.fix == nil { self.hasFailed = true } else { self.settle() }
            }
        }
    }

    private func received(_ new: Fix) {
        hasFailed = false
        // 先来的往往是大概位置：越来越准才换，动了也换。
        if let fix, new.accuracy > fix.accuracy * 1.5, distance(fix, new) < fix.accuracy { return }
        fix = new
        if new.accuracy <= Self.goodAccuracy || isSettled || hasWaited { settle() }
    }

    private func settle() {
        isSettled = true
        lookUpPlace()
    }

    /// 挪了一段才再查一次。
    private func lookUpPlace() {
        guard let fix else { return }
        if let geocoded, distance(geocoded, fix) < 30 { return }
        geocoded = fix
        geocoding?.cancel()
        geocoding = Task { [weak self] in
            let name = await Self.placeName(latitude: fix.latitude, longitude: fix.longitude)
            guard !Task.isCancelled else { return }
            self?.place = name
        }
    }

    private static func placeName(latitude: Double, longitude: Double) async -> String? {
        guard let request = MKReverseGeocodingRequest(location: CLLocation(latitude: latitude, longitude: longitude)),
              let item = try? await request.mapItems.first else { return nil }
        let name = item.address?.shortAddress ?? item.address?.fullAddress ?? item.name
        let line = name?.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return line?.isEmpty == false ? line : nil
    }

    private func distance(_ a: Fix, _ b: Fix) -> Double {
        CLLocation(latitude: a.latitude, longitude: a.longitude)
            .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
    }
}

extension LocationFinder: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        MainActor.assumeIsolated { authorizationChanged(status) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        // 系统先给的可能是几分钟前的旧位置：不要。
        guard let last = locations.last, last.horizontalAccuracy >= 0, last.timestamp.timeIntervalSinceNow > -15 else { return }
        let fix = Fix(latitude: last.coordinate.latitude, longitude: last.coordinate.longitude, accuracy: last.horizontalAccuracy)
        MainActor.assumeIsolated { received(fix) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
        // 暂时定不到会接着试，等够时间还没有才说（见 `deadline`）；没权限走上面那个回调。
    }
}
