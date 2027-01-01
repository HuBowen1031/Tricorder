import Foundation
import Combine
import CoreLocation
#if os(iOS)
import UIKit
import CoreMotion
#endif

enum NavDatum: String, CaseIterable {
    case auto = "Auto", wgs = "WGS-84", gcj = "GCJ-02"
}

@MainActor
final class SkyAttitude: ObservableObject {
    @Published var horizon = SkyHorizon()
    #if os(iOS)
    private let motion = CMMotionManager()
    #endif
    func run(_ active: Bool) {
        #if os(iOS)
        if active && motion.isDeviceMotionAvailable {
            guard !motion.isDeviceMotionActive else { return }
            motion.deviceMotionUpdateInterval = 1 / 20
            motion.startDeviceMotionUpdates(to: .main) { [weak self] data, _ in
                guard let self, self.motion.isDeviceMotionActive else { return }
                guard let g = data?.gravity else { self.horizon.update(nil); return }
                let x: Double, y: Double
                switch NavInstrument.orientation {
                case .landscapeLeft: (x,y) = (-g.y, g.x)
                case .landscapeRight: (x,y) = (g.y, -g.x)
                case .portraitUpsideDown: (x,y) = (-g.x, -g.y)
                default: (x,y) = (g.x, g.y)
                }
                self.horizon.update(SIMD3(x, y, g.z))
            }
        } else {
            motion.stopDeviceMotionUpdates()
            horizon.update(nil)
        }
        #endif
    }
}

@MainActor
final class NavInstrument: NSObject, ObservableObject, @preconcurrency CLLocationManagerDelegate {
    static let ranges = [100.0, 250, 500, 1000, 2000, 5000, 10000, 20000]
    let attitude = SkyAttitude()
    @Published var sky = false { didSet { attitude.run(sky && visible && enabled) } }
    @Published var threeD = false
    @Published var magnetic = false
    @Published var settings = false
    @Published var clearPrompt = false
    @Published var keyInput = ""
    @Published var hasKey = false
    @Published var showMap = true { didSet { locateRegion() } }
    @Published var datum: NavDatum = .auto { didSet {
        UserDefaults.standard.set(datum.rawValue, forKey: "nav.datum")
        locateRegion()
    } }
    @Published var source: TerrainSource = .publicDEM { didSet {
        UserDefaults.standard.set(source.rawValue, forKey: "nav.source")
        reload()
    } }
    @Published var zoom = 3 { didSet { if zoom != oldValue { reload() } } }
    @Published var target = 0
    @Published var tilt = 38.0
    @Published var error: String?
    @Published private(set) var enabled = false
    @Published private(set) var tracking = false
    @Published private(set) var status = "STANDBY"
    @Published private(set) var fix: NavFix?
    @Published private(set) var trueHeading: Double?
    @Published private(set) var magHeading: Double?
    @Published private(set) var headingAccuracy: Double?
    @Published private(set) var mainland = false
    @Published private(set) var terrain: GroundGrid?
    @Published private(set) var terrainStatus = ""
    @Published private(set) var trail = Trail()
    @Published private(set) var climb: Double?
    private var lastVertical: NavFix?
    private var visible = false
    private var manager: CLLocationManager?
    private var geocoder: CLGeocoder?
    private var regionFix: GeoPoint?
    private let log = TrailLog()
    private var terrainTask: Task<Void, Never>?
    private var expiry: Task<Void, Never>?
    private var requested: GeoPoint?
    private var nextGeocode = Date.distantPast

    var range: Double { Self.ranges[zoom] }
    var chinaMap: Bool { showMap && (datum == .gcj || (datum == .auto && mainland)) }
    var heading: Double? { magnetic ? magHeading : trueHeading }
    var rotation: Double { trueHeading ?? 0 }
    var rose: Double { trueHeading == nil ? 0 : heading ?? rotation }
    var declination: Double? {
        guard let t = trueHeading, let m = magHeading else { return nil }
        return GeoPoint.turn(t - m + 180) - 180
    }
    var mapCenter: GeoPoint? { enabled ? fix?.point ?? trail.samples.last?.point ?? trail.marks.last?.point : nil }
    var current: Bool { fix?.usable(at: Date()) == true && status == "LIVE" }
    var destination: NavFix? { target == 0 ? trail.samples.first : trail.marks.first { $0.mark == target } }
    var vector: (meters: Double, bearing: Double)? {
        guard let a = fix, let b = destination else { return nil }
        return a.point.vector(to: b.point)
    }
    var bearing: Double? {
        guard let v = vector, v.meters > max(2, fix?.accuracy ?? 0) else { return nil }
        if magnetic { return declination.map { GeoPoint.turn(v.bearing - $0) } }
        return v.bearing
    }
    var markTitle: String { target == 0 ? "START" : "M\(target)" }
    var deltaHeight: Double? {
        guard let h = fix?.altitude, let start = trail.samples.first?.altitude else { return nil }
        return h-start
    }

    override init() {
        super.init()
        datum = NavDatum(rawValue: UserDefaults.standard.string(forKey: "nav.datum") ?? "") ?? .auto
        source = TerrainSource(rawValue: UserDefaults.standard.string(forKey: "nav.source") ?? "") ?? .publicDEM
    }

    #if os(iOS)
    static var orientation: CLDeviceOrientation {
        let window = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        switch window?.interfaceOrientation {
        case .landscapeLeft: return .landscapeRight
        case .landscapeRight: return .landscapeLeft
        case .portraitUpsideDown: return .portraitUpsideDown
        default: return .portrait
        }
    }
    #endif

    func setVisible(_ showing: Bool) {
        visible = showing
        if showing {
            if manager == nil {
                do { trail = try log.read() } catch { self.error = "Unable to open the saved trail." }
                hasKey = IonKey.read() != nil
                manager = CLLocationManager()
                manager?.delegate = self
                manager?.desiredAccuracy = kCLLocationAccuracyBest
                manager?.distanceFilter = kCLDistanceFilterNone
                #if os(iOS)
                manager?.activityType = .fitness
                manager?.pausesLocationUpdatesAutomatically = false
                manager?.headingFilter = 1
                #endif
            }
            expiry?.cancel()
            expiry = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(2))
                    guard !Task.isCancelled, let self else { return }
                    if self.status == "LIVE", !self.current { self.status = "STALE" }
                    #if os(iOS)
                    if self.manager?.headingOrientation != Self.orientation { self.manager?.headingOrientation = Self.orientation }
                    #endif
                }
            }
            if enabled { request() }
        } else {
            expiry?.cancel()
            terrainTask?.cancel()
            requested = nil
            if geocoder?.isGeocoding == true { regionFix = nil; geocoder?.cancelGeocode() }
            if !tracking { manager?.stopUpdatingLocation() }
            #if os(iOS)
            manager?.stopUpdatingHeading()
            #endif
            magHeading = nil
            trueHeading = nil
        }
        attitude.run(sky && enabled && visible)
    }

    func request() {
        guard let manager else { return }
        enabled = true
        switch manager.authorizationStatus {
        case .notDetermined:
            status = "ALLOW LOCATION"
            manager.requestWhenInUseAuthorization()
        case .restricted, .denied:
            status = "LOCATION OFF"
            enabled = false
            stop()
            manager.stopUpdatingLocation()
            #if os(iOS)
            manager.stopUpdatingHeading()
            #endif
            attitude.run(false)
        default:
            if !current { status = "LOCATING" }
            manager.startUpdatingLocation()
            #if os(iOS)
            if visible && CLLocationManager.headingAvailable() {
                manager.headingOrientation = Self.orientation
                manager.startUpdatingHeading()
            }
            #endif
            attitude.run(sky && visible)
            if current { locateRegion(); loadTerrain() }
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        if enabled && (visible || tracking) && manager.authorizationStatus != .notDetermined { request() }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError failure: Error) {
        if (failure as? CLError)?.code == .denied { request() }
        else { status = "NO FIX" }
    }

    #if os(iOS)
    func locationManager(_ manager: CLLocationManager, didUpdateHeading h: CLHeading) {
        guard visible else { return }
        guard h.headingAccuracy >= 0, h.headingAccuracy <= 45 else {
            trueHeading = nil
            magHeading = nil
            headingAccuracy = nil
            return
        }
        headingAccuracy = h.headingAccuracy
        trueHeading = h.trueHeading < 0 ? nil : GeoPoint.turn(h.trueHeading)
        magHeading = GeoPoint.turn(h.magneticHeading)
    }
    #endif

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard enabled, visible || tracking else { return }
        let now = Date()
        for p in locations where p.horizontalAccuracy >= 0 && p.timestamp > (fix?.date ?? .distantPast) {
            let item = NavFix(point: .init(lat: p.coordinate.latitude, lon: p.coordinate.longitude),
                              date: p.timestamp, accuracy: p.horizontalAccuracy,
                              altitude: p.verticalAccuracy >= 0 ? p.altitude : nil,
                              speed: p.speed >= 0 ? p.speed : nil, course: p.course >= 0 ? p.course : nil)
            guard now.timeIntervalSince(p.timestamp) >= -2 else { continue }
            if tracking && p.horizontalAccuracy <= 50,
               let sample = trail.next(item, starting: false) { save(sample) }
            fix = item
            status = now.timeIntervalSince(p.timestamp) > 15 ? "STALE" : p.horizontalAccuracy > 50 ? "LOW ACC" : "LIVE"
            if current, let h = item.altitude {
                let dt = item.date.timeIntervalSince(lastVertical?.date ?? .distantPast)
                if dt >= 5 {
                    climb = dt <= 20 ? lastVertical?.altitude.map { (h-$0)/dt } : nil
                    lastVertical = item
                }
            } else { climb = nil; lastVertical = nil }
        }
        if current && visible { locateRegion(); loadTerrain() }
    }

    private func locateRegion() {
        guard visible && showMap && datum == .auto && current && Date() > nextGeocode, let point = fix?.point,
              regionFix?.vector(to: point).meters ?? .infinity > 10000, geocoder?.isGeocoding != true else { return }
        regionFix = point
        guard (72...138).contains(point.lon), (0...56).contains(point.lat) else { mainland = false; return }
        nextGeocode = Date().addingTimeInterval(60)
        let coder = CLGeocoder()
        geocoder = coder
        coder.reverseGeocodeLocation(CLLocation(latitude: point.lat, longitude: point.lon)) { [weak self] places, _ in
            let code = places?.first?.isoCountryCode
            Task { @MainActor in
                guard let self, self.regionFix == point else { return }
                if let code { self.mainland = code == "CN" }
                else { self.regionFix = nil }
            }
        }
    }

    func toggleTracking() {
        if tracking { stop(); return }
        guard current, var first = fix else { request(); return }
        first.newSegment = true
        guard save(first) else { return }
        tracking = true
        #if os(iOS)
        manager?.showsBackgroundLocationIndicator = true
        manager?.allowsBackgroundLocationUpdates = true
        #endif
    }

    func stop() {
        tracking = false
        #if os(iOS)
        manager?.allowsBackgroundLocationUpdates = false
        #endif
        if !visible { manager?.stopUpdatingLocation() }
    }

    func mark() {
        guard current, var item = fix else { return }
        item.mark = trail.marks.count + 1
        if save(item) { target = item.mark! }
    }

    @discardableResult private func save(_ sample: NavFix) -> Bool {
        do {
            try log.add(sample)
            trail.append(sample)
            return true
        } catch {
            stop()
            self.error = "Could not save this point. Tracking stopped. Check storage."
            return false
        }
    }

    func clear() {
        guard !tracking else { return }
        do { try log.clear(); trail = Trail(); target = 0 }
        catch { self.error = "Could not clear the saved trail." }
    }

    func setToken(remove: Bool) {
        do {
            try IonKey.save(remove ? "" : keyInput)
            keyInput = ""
            hasKey = IonKey.read() != nil
            source = hasKey ? .ion : .publicDEM
        } catch { self.error = error.localizedDescription }
    }

    func reload() {
        terrainTask?.cancel()
        terrain = nil
        requested = nil
        terrainStatus = ""
        loadTerrain()
    }

    private func loadTerrain() {
        guard source != .off, visible, current, let center = fix?.point else { return }
        if let grid = terrain, grid.origin.vector(to: center).meters < range * 0.26 { return }
        if let requested, requested.vector(to: center).meters < range * 0.32 { return }
        if let grid = terrain, grid.origin.vector(to: center).meters >= range * 0.4 { terrain = nil }
        terrainTask?.cancel()
        requested = center
        terrainStatus = "LOADING"
        terrainTask = Task { [weak self, range, source] in
            do {
                try await Task.sleep(for: .milliseconds(340))
                let grid = try await TerrainService.load(center: center, range: range, source: source)
                guard !Task.isCancelled else { return }
                self?.terrain = grid
                self?.terrainStatus = ""
            } catch {
                guard !Task.isCancelled else { return }
                self?.terrainStatus = (error as? TerrainError)?.localizedDescription ?? "Terrain offline. Retry in NAV settings."
            }
        }
    }
}
