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
    init() { horizon.automatic = !UserDefaults.standard.bool(forKey: "nav.flatHorizon") }

    func setAutomatic(_ value: Bool) {
        horizon.automatic = value
        UserDefaults.standard.set(!value, forKey: "nav.flatHorizon")
    }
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
            horizon.resetHold()
            horizon.update(nil)
        }
        #endif
    }
}

@MainActor
final class NavInstrument: NSObject, ObservableObject, @preconcurrency CLLocationManagerDelegate {
    static let ranges = [100.0, 250, 500, 1000, 2000, 5000, 10000, 20000]
    let attitude = SkyAttitude()
    @Published var sky = false { didSet { attitude.run(sky && visible) } }
    @Published var northUp = false
    @Published var threeD = false {
        didSet {
            if !threeD { inspectionCenter = nil }
            if threeD != oldValue { refreshViewport() }
        }
    }
    @Published var city = true { didSet { refreshViewport() } }
    @Published private(set) var inspectionCenter: GeoPoint?
    @Published var magnetic = false
    @Published var settings = false
    @Published var showingHikes = false
    @Published private(set) var archive = HikeArchive()
    @Published private(set) var archiveReady = false
    @Published private(set) var retrace: Retrace?
    @Published private(set) var parts: [TrailLeg] = []
    @Published var offline = UserDefaults.standard.bool(forKey: "nav.offline") {
        didSet {
            if offline { inspectionCenter = nil }
            UserDefaults.standard.set(offline, forKey: "nav.offline")
            refreshLayers()
        }
    }
    @Published var keyInput = ""
    @Published var hasKey = false
    @Published var showMap = true { didSet { locateRegion(); refreshViewport() } }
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
    @Published var tilt = 38.0 {
        didSet { if in3D && tilt != oldValue { loadTerrain() } }
    }
    @Published var relief = TerrainRelief.automatic
    @Published var smoothing = TerrainSmoothing(rawValue: UserDefaults.standard.string(forKey: "nav.smoothing") ?? "") ?? .off {
        didSet {
            UserDefaults.standard.set(smoothing.rawValue, forKey: "nav.smoothing")
            displayHeights = terrain.map { smoothing.displayHeights(for: $0) }
        }
    }
    @Published var error: String?
    @Published private(set) var enabled = false
    @Published private(set) var tracking = false
    @Published private(set) var status = "STANDBY"
    @Published private(set) var fix: NavFix?
    @Published private(set) var trueHeading: Double?
    @Published private(set) var magHeading: Double?
    @Published private(set) var headingAccuracy: Double?
    @Published private(set) var mainland = false
    // Compute once per tile or setting change, never during a drag or heading update.
    private(set) var displayHeights: [Double]?
    @Published private(set) var terrain: GroundGrid? {
        didSet { displayHeights = terrain.map { smoothing.displayHeights(for: $0) } }
    }
    @Published private(set) var terrainStatus = ""
    @Published private(set) var trail = Trail()
    @Published private(set) var climb: Double?
    private var lastVertical: NavFix?
    private var lastTrackingFix: NavFix?
    private var previousMap: (zoom: Int, threeD: Bool)?
    private var visible = false
    private var manager: CLLocationManager?
    private var geocoder: CLGeocoder?
    private var regionFix: GeoPoint?

    private var terrainTask: Task<Void, Never>?
    private var recentTerrain = TerrainGridCache()
    private var expiry: Task<Void, Never>?
    private var requested: (center: GeoPoint, coverage: TerrainCoverage)?
    private var terrainWindow: CGSize = .zero
    private var nextGeocode = Date.distantPast

    var localOnly: Bool { offline || retrace != nil }
    var hike: Hike? { archive.selected }
    var canMark: Bool { archiveReady && current && retrace == nil && hike?.finished != true }
    var range: Double { Self.ranges[zoom] }
    var chinaMap: Bool { showMap && (datum == .gcj || (datum == .auto && mainland)) }
    var heading: Double? { magnetic ? magHeading : trueHeading }
    var fixedNorth: Bool { localOnly && northUp }
    var rotation: Double { fixedNorth ? 0 : trueHeading ?? 0 }
    var in3D: Bool { threeD && !localOnly }
    var cityView: Bool { in3D && showMap && city }

    // A detached camera never changes the fix used for tracking or guidance.
    func inspect(_ point: GeoPoint) {
        guard in3D, enabled, fix != nil, abs(point.lat) < 84 else { return }
        inspectionCenter = point
        loadTerrain()
    }

    func recenter() {
        inspectionCenter = nil
        if current { loadTerrain() } else { request() }
    }

    var rose: Double {
        if fixedNorth { return magnetic ? -(declination ?? 0) : 0 }
        return trueHeading == nil ? 0 : heading ?? rotation
    }
    var declination: Double? {
        guard let t = trueHeading, let m = magHeading else { return nil }
        return GeoPoint.turn(t - m + 180) - 180
    }
    var mapCenter: GeoPoint? {
        if in3D, enabled, let inspectionCenter { return inspectionCenter }
        if enabled, let fix { return fix.point }
        return trail.samples.last?.point ?? trail.marks.last?.point
    }
    var current: Bool { fix?.usable(at: Date()) == true && status == "LIVE" }
    var destination: NavFix? {
        guard retrace == nil else { return nil }
        return target == 0 ? trail.samples.first : trail.marks.first { $0.mark == target }
    }
    var returnState: Retrace.State {
        current ? retrace?.state ?? .waiting : .waiting
    }
    var returnTitle: String {
        switch returnState {
        case .waiting: return current ? "NEED ±25 m GPS" : "WAITING FOR GPS"
        case .offTrail: return "OFF TRAIL"
        case .choose: return "CHOOSE LEG  ›"
        case .arrived: return "AT START"
        case .gap: return "GAP  •  STOP HERE"
        case .following: return "RETRACE  /  PART " + String((retrace?.leg.id ?? 0) + 1)
        }
    }
    var guidance: GeoPoint? {
        guard current else { return nil }
        if let retrace { return retrace.nextPoint }
        return destination?.point
    }
    var vector: (meters: Double, bearing: Double)? {
        guard let a = fix, let b = guidance else { return nil }
        return a.point.vector(to: b)
    }
    var bearing: Double? {
        guard let v = vector, v.meters > max(2, fix?.accuracy ?? 0) else { return nil }
        if magnetic { return declination.map { GeoPoint.turn(v.bearing - $0) } }
        return v.bearing
    }
    var markTitle: String { target == 0 ? "START" : "M\(target)" }
    func markName(_ number: Int) -> String {
        hike?.markTitle(number) ?? "M\(number)"
    }

    func showBearing(toMark number: Int) {
        guard retrace == nil, trail.marks.contains(where: { $0.mark == number }) else { return }
        target = number
        threeD = false
        showingHikes = false
        if !current { request() }
    }

    func renameMark(_ number: Int, to name: String) {
        guard archiveReady, retrace == nil, trail.marks.contains(where: { $0.mark == number }) else { return }
        do { try archive.renameMark(number, to: name) }
        catch { self.error = "Could not save the mark name." }
    }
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
                loadHikes()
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
        attitude.run(sky && visible)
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
            inspectionCenter = nil
            enabled = false
            fix = nil
            trueHeading = nil
            magHeading = nil
            stop()
            manager.stopUpdatingLocation()
            #if os(iOS)
            manager.stopUpdatingHeading()
            #endif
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
                              verticalAccuracy: p.verticalAccuracy >= 0 ? p.verticalAccuracy : nil,
                              speed: p.speed >= 0 ? p.speed : nil, course: p.course >= 0 ? p.course : nil)
            guard now.timeIntervalSince(p.timestamp) >= -2 else { continue }
            if tracking && p.horizontalAccuracy <= 50 {
                if let sample = trail.next(item, starting: false, previousFix: lastTrackingFix) { save(sample) }
                lastTrackingFix = item
            }
            fix = item
            status = now.timeIntervalSince(p.timestamp) > 15 ? "STALE" : p.horizontalAccuracy > 50 ? "LOW ACC" : "LIVE"
            if current { retrace?.update(item, now: now) }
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
        guard !localOnly && visible && showMap && datum == .auto && current && Date() > nextGeocode, let point = fix?.point,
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
        guard retrace == nil, archiveReady, hike?.finished != true else { return }
        guard current, var first = fix else { request(); return }
        first.newSegment = true
        guard save(first) else { return }
        parts = []
        lastTrackingFix = first
        tracking = true
        #if os(iOS)
        manager?.showsBackgroundLocationIndicator = true
        manager?.allowsBackgroundLocationUpdates = true
        #endif
    }

    func stop() {
        if tracking {
            updateHike()
            parts = TrailLeg.split(trail).filter { $0.length > 0 }
        }
        tracking = false
        lastTrackingFix = nil
        #if os(iOS)
        manager?.allowsBackgroundLocationUpdates = false
        #endif
        if !visible { manager?.stopUpdatingLocation() }
    }

    func mark() {
        guard canMark, var item = fix else { return }
        item.mark = (trail.marks.compactMap(\.mark).max() ?? 0) + 1
        if save(item) { target = item.mark!; updateHike() }
    }

    @discardableResult private func save(_ sample: NavFix) -> Bool {
        do {
            if hike == nil { try archive.create("", now: sample.date) }
            try archive.append(sample)
            trail.append(sample)
            return true
        } catch {
            stop()
            self.error = "Could not save this point. Tracking stopped. Check storage."
            return false
        }
    }

    func loadHikes() {
        do {
            trail = try archive.load()
            parts = TrailLeg.split(trail).filter { $0.length > 0 }
            archiveReady = true
        } catch {
            archiveReady = false
            self.error = "Could not read saved hikes. Check device storage and retry."
        }
    }

    func updateHike(name: String? = nil, finished: Bool? = nil) {
        guard archiveReady, retrace == nil else { return }
        do { try archive.update(trail, name: name, finished: finished) }
        catch { self.error = "Could not update hike details. Your recorded points are still on disk." }
    }

    func newHike(_ name: String) {
        guard archiveReady, !tracking, retrace == nil else { return }
        do {
            try archive.update(trail)
            try archive.create(name)
            trail = Trail()
            parts = []
            target = 0
        } catch { self.error = "Could not create a hike. Check available storage." }
    }

    func openHike(_ id: UUID) {
        guard archiveReady, !tracking, retrace == nil else { return }
        do {
            try archive.update(trail)
            trail = try archive.open(id)
            parts = TrailLeg.split(trail).filter { $0.length > 0 }
            target = 0
        } catch { self.error = "Could not open the selected hike." }
    }

    func deleteHike() {
        guard archiveReady, !tracking, retrace == nil else { return }
        do {
            try archive.deleteSelected()
            trail = Trail()
            parts = []
            target = 0
        } catch { self.error = "Could not delete this hike." }
    }

    func startRetrace(_ leg: TrailLeg) {
        guard !tracking, leg.length > 0 else { return }
        if retrace == nil { previousMap = (zoom, threeD) }
        retrace = Retrace(leg: leg)
        if current, let fix { retrace?.update(fix, now: Date()) }
        threeD = false
        zoom = 0
        refreshLayers()
        showingHikes = returnState == .choose
        if !current { request() }
    }

    func chooseReturn(_ match: Retrace.Match) {
        guard current, let fix else { return }
        retrace?.choose(match)
        retrace?.update(fix, now: Date())
        if returnState != .choose { showingHikes = false }
    }

    func endRetrace() {
        if let previousMap {
            zoom = previousMap.zoom
            threeD = previousMap.threeD
            self.previousMap = nil
        }
        retrace = nil
        refreshLayers()
    }

    private func refreshLayers() {
        if localOnly {
            geocoder?.cancelGeocode()
            geocoder = nil
            regionFix = nil
            nextGeocode = .distantPast
        } else { locateRegion() }
        reload()
    }

    func setToken(remove: Bool) {
        do {
            try IonKey.save(remove ? "" : keyInput)
            keyInput = ""
            hasKey = IonKey.read() != nil
            recentTerrain = TerrainGridCache()
            source = hasKey ? .ion : .publicDEM
        } catch { self.error = error.localizedDescription }
    }

    func reload(refresh: Bool = false) {
        terrainTask?.cancel()
        terrain = nil
        if refresh { recentTerrain = TerrainGridCache() }
        requested = nil
        terrainStatus = ""
        loadTerrain(refresh: refresh)
    }

    func setTerrainWindow(_ size: CGSize) {
        guard size.width > 0, size.height > 0, size != terrainWindow else { return }
        terrainWindow = size
        if in3D { loadTerrain() }
    }

    private func refreshViewport() {
        if cityView {
            terrainTask?.cancel()
            requested = nil
            terrainStatus = ""
        } else { loadTerrain() }
    }

    private func loadTerrain(refresh: Bool = false) {
        guard !localOnly, !cityView, source != .off, visible, current, let center = mapCenter else { return }
        guard !in3D || terrainWindow != .zero else { return }
        let coverage: TerrainCoverage = in3D ? .cloud(size: terrainWindow, pitch: tilt * GeoPoint.rad) : .map
        if let grid = terrain, grid.coverage.includes(coverage),
           grid.origin.vector(to: center).meters < range * coverage.recenterAt {
            if requested != nil {
                terrainTask?.cancel()
                requested = nil
                terrainStatus = ""
            }
            return
        }
        if let cached = recentTerrain.find(center: center, range: range, source: source, coverage: coverage) {
            terrainTask?.cancel()
            requested = nil
            terrain = cached
            terrainStatus = ""
            return
        }
        if let requested, requested.coverage.includes(coverage),
           requested.center.vector(to: center).meters < range * coverage.recenterAt { return }
        terrainTask?.cancel()
        requested = (center, coverage)
        terrainStatus = "LOADING"
        terrainTask = Task { [weak self, range, source] in
            do {
                // Drags commit on release. Only debounce quick successive zoom steps.
                try await Task.sleep(for: .milliseconds(80))
                let grid = try await TerrainService.load(center: center, range: range, source: source,
                                                         refresh: refresh, coverage: coverage)
                guard !Task.isCancelled, let self else { return }
                self.recentTerrain.insert(grid)
                self.terrain = grid
                self.requested = nil
                self.terrainStatus = ""
            } catch {
                guard !Task.isCancelled else { return }
                self?.terrainStatus = (error as? TerrainError)?.localizedDescription ?? "Terrain offline. Retry in NAV settings."
            }
        }
    }
}
