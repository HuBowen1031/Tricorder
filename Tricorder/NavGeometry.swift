import Foundation
import simd

// Work in screen axes so the same viewing angle works in portrait and landscape.
// Rotate gravity into the chosen level frame before extracting pitch and bank.
// Subtracting two angles separately can flip the horizon near a vertical phone.
struct SkyHorizon {
    private var alignment: simd_quatd?
    private var gravity: SIMD3<Double>?
    private var automaticAlignment: simd_quatd?
    private var steady = SIMD3<Double>.zero
    private var count = 0
    var automatic = true {
        didSet { alignment = nil; resetHold() }
    }

    // Capture once per viewing session. Never continuously chase the tilt.
    mutating func resetHold() {
        automaticAlignment = nil
        count = 0
        steady = .zero
    }

    var settling: Bool { automatic && !isRelative && automaticAlignment == nil }

    var isRelative: Bool { alignment != nil }

    var angles: (pitch: Double, bank: Double)? {
        guard let gravity else { return nil }
        let g = (alignment ?? automaticAlignment)?.act(gravity) ?? gravity
        return (atan2(-g.y, hypot(g.x, g.z)) / GeoPoint.rad, atan2(g.x, -g.z) / GeoPoint.rad)
    }

    mutating func update(_ sample: SIMD3<Double>?) {
        guard let sample, (0.5...1.5).contains(simd_length(sample)) else {
            gravity = nil
            if settling { resetHold() }
            return
        }
        let g = simd_normalize(sample)
        gravity = g
        guard settling else { return }
        if count > 0 && simd_distance(g, simd_normalize(steady)) > 0.05 { resetHold() }
        steady += g
        count += 1
        if count >= 10 {
            automaticAlignment = simd_quatd(from: simd_normalize(steady), to: SIMD3(0,0,-1))
        }
    }

    mutating func toggleZero() {
        if isRelative {
            alignment = nil
            resetHold()
        } else if let gravity {
            alignment = simd_quatd(from: gravity, to: SIMD3(0, 0, -1))
        }
    }
}


// The route, targets, terrain requests and navigation calculations always use WGS-84.
struct GeoPoint: Codable, Equatable, Sendable {
    let lat: Double
    let lon: Double
    static let radius = 6_371_008.8
    static let rad = Double.pi / 180
    static func turn(_ degrees: Double) -> Double {
        let x = degrees.truncatingRemainder(dividingBy: 360)
        return x < 0 ? x + 360 : x
    }

    func offset(east: Double, north: Double) -> GeoPoint {
        let scale = Self.rad * Self.radius
        let longitude = lon + east / (scale * max(0.00001, cos(lat * Self.rad)))
        return GeoPoint(lat: min(90, max(-90, lat + north / scale)), lon: Self.turn(longitude + 180) - 180)
    }

    func relative(to origin: GeoPoint) -> SIMD2<Double> {
        let scale = Self.rad * Self.radius
        let dx = Self.turn(lon - origin.lon + 180) - 180
        return SIMD2(dx * scale * cos(origin.lat * Self.rad), (lat - origin.lat) * scale)
    }

    func vector(to other: GeoPoint) -> (meters: Double, bearing: Double) {
        let a = lat * Self.rad, b = other.lat * Self.rad, d = (other.lon - lon) * Self.rad
        let x = cos(a) * sin(b) - sin(a) * cos(b) * cos(d)
        let y = sin(d) * cos(b)
        let z = sin(a) * sin(b) + cos(a) * cos(b) * cos(d)
        return (Self.radius * atan2(hypot(x, y), z), Self.turn(atan2(y, x) / Self.rad))
    }

    // Approximate WGS-84 -> GCJ-02 for the mainland basemap only. The caller
    // selects the datum by country or explicit override, never a GPS track rewrite.
    var gcj: GeoPoint {
        guard (72...138).contains(lon), (0...56).contains(lat) else { return self }
        let x = lon - 105, y = lat - 35, pi = Double.pi
        let common = 40 / 3.0 * (sin(6 * pi * x) + sin(2 * pi * x))
        var dy = -100 + 2*x + 3*y + 0.2*y*y + 0.1*x*y + 0.2*sqrt(abs(x)) + common
        dy += (20*sin(pi*y) + 40*sin(pi*y/3) + 160*sin(pi*y/12) + 320*sin(pi*y/30)) * 2/3
        var dx = 300 + x + 2*y + 0.1*x*x + 0.1*x*y + 0.1*sqrt(abs(x)) + common
        dx += (20*sin(pi*x) + 40*sin(pi*x/3) + 150*sin(pi*x/12) + 300*sin(pi*x/30)) * 2/3
        let a = 6378245.0, e = 0.006693421622965943, angle = lat * Self.rad
        let k = 1 - e * sin(angle) * sin(angle)
        return GeoPoint(lat: lat + dy * k * sqrt(k) / (a * (1-e) * Self.rad),
                        lon: lon + dx * sqrt(k) / (a * cos(angle) * Self.rad))
    }
}

// Top of the display is the phone's forward axis. All ground geometry rotates
// by true heading. Magnetic reference changes the compass labels, not the map.
struct NavProjection {
    let center: CGPoint
    let radius: Double
    let range: Double
    let cosine: Double, sine: Double
    init(size: CGSize, range: Double, heading: Double, cloud: Bool) {
        center = CGPoint(x: size.width / 2, y: size.height / 2)
        radius = max(10, cloud ? min(size.width * 0.50, size.height * 0.84) : min(size.width, size.height) * 0.5 - 23)
        self.range = range
        cosine = cos(heading * GeoPoint.rad)
        sine = sin(heading * GeoPoint.rad)
    }
    func point(_ xy: SIMD2<Double>, height: Double = 0, pitch: Double = .pi/2) -> CGPoint {
        let x = cosine * xy.x - sine * xy.y
        let z = sine * xy.x + cosine * xy.y
        return CGPoint(x: center.x + radius * x / range,
                       y: center.y - radius * (z * sin(pitch) + height * cos(pitch)) / range)
    }

    // The ground follows the finger. Invert the heading rotation and
    // foreshortening of the ground plane to obtain a world-space center.
    func draggedCenter(from origin: GeoPoint, translation: CGSize, pitch: Double) -> GeoPoint {
        let right = -translation.width * range / radius
        let forward = translation.height * range / (radius * max(0.1, sin(pitch)))
        let point = origin.offset(east: cosine * right + sine * forward,
                                  north: -sine * right + cosine * forward)
        return abs(point.lat) < 84 ? point : origin
    }
}

// A level compass at the view center uses the same foreshortening as the
// terrain at zero height. Rotate the bearings before projecting the circle.
struct CompassProjection {
    let center: CGPoint
    let radius: Double
    let heading: Double
    let scaleY: Double

    init(center: CGPoint, radius: Double, heading: Double, pitch: Double = .pi/2) {
        self.center = center
        self.radius = radius
        self.heading = heading
        scaleY = sin(pitch)
    }

    var rim: CGRect {
        CGRect(x: center.x - radius, y: center.y - radius * scaleY,
               width: 2 * radius, height: 2 * radius * scaleY)
    }

    func point(_ bearing: Double, inset: Double = 0) -> CGPoint {
        let a = (bearing - heading) * GeoPoint.rad
        let x = sin(a), y = -cos(a) * scaleY
        // Keep tick lengths in screen points and the target on its bearing.
        let r = radius - inset / hypot(x, y)
        return CGPoint(x: center.x + x * r, y: center.y + y * r)
    }

    func label(_ bearing: Double) -> CGPoint {
        // Offset along the ellipse normal so upright labels clear the rim.
        let a = (bearing - heading) * GeoPoint.rad
        let x = sin(a) * scaleY, y = -cos(a)
        let offset = 12 / hypot(x, y)
        let edge = point(bearing)
        return CGPoint(x: edge.x + x * offset, y: edge.y + y * offset)
    }
}

struct NavFix: Codable, Equatable {
    let point: GeoPoint
    let date: Date
    let accuracy: Double
    var altitude: Double?
    var verticalAccuracy: Double?
    var speed: Double?
    var course: Double?
    var newSegment = false
    var mark: Int?

    func usable(at now: Date) -> Bool {
        (-2...15).contains(now.timeIntervalSince(date)) && (0...50).contains(accuracy)
    }
}

// Sum intervals inside each part. Ignore small vertical fluctuations, and
// never count a change across missing readings or a recording break.
struct HikeStats: Equatable {
    private(set) var seconds: TimeInterval = 0
    private(set) var ascent = 0.0
    private(set) var descent = 0.0
    private(set) var hasElevation = false
    private var reference: Double?

    mutating func add(_ fix: NavFix, after last: NavFix?) {
        if let last, !fix.newSegment {
            seconds += max(0, fix.date.timeIntervalSince(last.date))
        } else { reference = nil }
        guard let h = fix.altitude, (fix.verticalAccuracy ?? 0) <= 20 else {
            reference = nil
            return
        }
        guard let base = reference else { reference = h; return }
        hasElevation = true
        let delta = h - base
        guard abs(delta) >= 5 else { return }
        if delta > 0 { ascent += delta } else { descent -= delta }
        reference = h
    }
}

struct Trail: Equatable {
    var unreadableRows = 0
    private(set) var samples: [NavFix] = []
    private(set) var distance = 0.0
    private(set) var stats = HikeStats()
    private(set) var marks: [NavFix] = []

    mutating func append(_ fix: NavFix) {
        if let n = fix.mark {
            if n > 0 { marks.append(fix) }
            return
        }
        if let last = samples.last, !fix.newSegment {
            distance += last.point.vector(to: fix.point).meters
        }
        stats.add(fix, after: samples.last)
        samples.append(fix)
    }

    func next(_ fix: NavFix, starting: Bool, previousFix: NavFix? = nil) -> NavFix? {
        var item = fix
        guard let last = samples.last, !starting else { item.newSegment = true; return item }
        let elapsed = fix.date.timeIntervalSince(last.date)
        guard elapsed > 0 else { return nil }
        let d = last.point.vector(to: fix.point).meters
        // A rest with continuous fixes is not a gap. Only bridge movement
        // when both the GPS cadence and displacement are plausible on foot.
        let prior = previousFix ?? last
        let interval = fix.date.timeIntervalSince(prior.date)
        let step = prior.point.vector(to: fix.point).meters
        item.newSegment = interval > 90 || step > max(0, interval) * 8 + fix.accuracy + prior.accuracy
        guard item.newSegment || d >= max(3, min(18, 0.65 * max(fix.accuracy, last.accuracy))) else { return nil }
        return item
    }
}

// An append-only log avoids re-encoding the whole hike at every location update.
struct TrailLog {
    var file = URL.applicationSupportDirectory.appending(path: "Tricorder/Navigation/current.jsonl")

    func read() throws -> Trail {
        var trail = Trail()
        guard FileManager.default.fileExists(atPath: file.path) else { return trail }
        let data = try Data(contentsOf: file)
        let decoder = JSONDecoder()
        var broken = false
        for row in data.split(separator: 10) {
            guard var item = try? decoder.decode(NavFix.self, from: row),
                  (-90...90).contains(item.point.lat), (-180...180).contains(item.point.lon),
                  item.accuracy >= 0 else {
                trail.unreadableRows += 1
                broken = true
                continue
            }
            if broken && item.mark == nil { item.newSegment = true; broken = false }
            trail.append(item)
        }
        return trail
    }

    func add(_ sample: NavFix) throws {
        var folder = file.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
            try Data().write(to: file, options: .withoutOverwriting)
        }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        var row = Data([10])
        row.append(try JSONEncoder().encode(sample))
        try handle.write(contentsOf: row)
    }

    func clear() throws {
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
    }
}
