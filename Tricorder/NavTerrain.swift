import Foundation
@preconcurrency import CoreGraphics
import ImageIO
import Security

enum TerrainSource: String, CaseIterable {
    case publicDEM = "Mapzen", copernicus = "Copernicus DEM", ion = "Cesium ion", off = "Off"
}

enum TerrainError: LocalizedError {
    case key, response, coverage, malformed, keychain
    var errorDescription: String? {
        switch self {
        case .key: "Check the ion token and its read access to World Terrain."
        case .response: "Terrain server unavailable. Retry or switch source."
        case .coverage: "No terrain at this range or latitude."
        case .malformed: "Unsupported terrain tile."
        case .keychain: "Could not save the ion token to Keychain."
        }
    }
}

enum IonKey {
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.bowenhu.fieldtricorder.terrain",
         kSecAttrAccount as String: "cesium-ion"]
    }
    static func read() -> String? {
        var q = query
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess,
              let bytes = item as? Data else { return nil }
        return String(data: bytes, encoding: .utf8)
    }
    static func save(_ input: String) throws {
        let key = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.isEmpty {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw TerrainError.keychain }
            return
        }
        guard key.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { throw TerrainError.key }
        let attrs = [kSecValueData as String: Data(key.utf8),
                     kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly] as [String: Any]
        let status = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            guard SecItemAdd(query.merging(attrs) { $1 } as CFDictionary, nil) == errSecSuccess else { throw TerrainError.keychain }
        } else if status != errSecSuccess { throw TerrainError.keychain }
    }
}

enum TerrainSmoothing: String, CaseIterable {
    case off = "Off", light = "Light", strong = "Strong"

    // A separable binomial filter on the display grid. Repeating the pass
    // increases its width. Replicate edge samples to avoid artificial cliffs.
    func displayHeights(for grid: GroundGrid) -> [Double] {
        guard self != .off else { return grid.heights }
        let n = grid.side
        var values = grid.heights
        var scratch = values
        for _ in 0..<(self == .light ? 1 : 4) {
            for y in 0..<n {
                for x in 0..<n {
                    let i = y*n + x
                    let left = x == 0 ? i : i-1
                    let right = x == n-1 ? i : i+1
                    scratch[i] = (values[left] + 2 * values[i] + values[right]) * 0.25
                }
            }
            for y in 0..<n {
                for x in 0..<n {
                    let i = y*n + x
                    let prior = y == 0 ? i : i-n
                    let next = y == n-1 ? i : i+n
                    values[i] = (scratch[prior] + 2 * scratch[i] + scratch[next]) * 0.25
                }
            }
        }
        return values
    }
}

enum TerrainRelief: Int, CaseIterable {
    case automatic = 0, actual = 1, double = 2, five = 5, ten = 10, twenty = 20

    var title: String { self == .automatic ? "Auto" : "\(rawValue)×" }

    func factor(for grid: GroundGrid) -> Double {
        if self != .automatic { return Double(rawValue) }
        // Aim for a readable vertical span. Keep steep mountains at true scale
        // and avoid turning sub-metre fluctuations into pronounced hills.
        let span = grid.high - grid.low
        guard span >= 1 else { return 1 }
        return min(20, max(1, (grid.range * 0.35 / span).rounded()))
    }
}

// Half the sampled square in units of the selected range. The 2D disc keeps
// its original resolution and contour paths. Only 3D needs the wider grid.
struct TerrainCoverage: Equatable, Sendable {
    static let map = TerrainCoverage(halfSpan: 1.4)
    let halfSpan: Double
    var isMap: Bool { self == .map }
    var recenterAt: Double { isMap ? 0.26 : 0.55 }
    var side: Int {
        // Keep the original point density up to a bounded working set.
        isMap ? 97 : 2 * min(192, Int(ceil(halfSpan * 48 / 1.4))) + 1
    }

    static func cloud(size: CGSize, pitch: Double) -> Self {
        let p = NavProjection(size: size, range: 1, heading: 0, cloud: true)
        // Invert the ground projection at a corner. Its distance covers all
        // headings, so turning the phone never triggers another download.
        let right = p.center.x / p.radius
        let forward = p.center.y / (p.radius * sin(pitch))
        let margin = 0.35 / tan(pitch) + 0.7 // relief and short pans
        let extent = hypot(right, forward) + margin
        // Bound downloads even if layout briefly reports a very thin window.
        return Self(halfSpan: min(9, ceil(extent * 2) / 2))
    }

    func includes(_ other: Self) -> Bool {
        isMap == other.isMap && halfSpan >= other.halfSpan
    }

    func spacing(range: Double, side: Int) -> Double {
        range * (2 * halfSpan) / Double(side - 1)
    }
}

struct GroundGrid: Sendable {
    typealias XY = SIMD2<Double>
    struct Segment: Sendable {
        let a: XY, b: XY
        let level: Int
    }
    let origin: GeoPoint
    let range: Double
    let side: Int
    let heights: [Double]
    let low: Double
    let high: Double
    let source: TerrainSource
    let credits: String
    let interval: Double
    private(set) var labels = [Segment]()
    private(set) var major: CGPath = CGMutablePath()
    private(set) var minor: CGPath = CGMutablePath()
    let coverage: TerrainCoverage
    let spacing: Double
    var middle: Double { Double(side - 1) * 0.5 }

    init(origin: GeoPoint, range: Double, side: Int, heights: [Double], source: TerrainSource, credits: String,
         coverage: TerrainCoverage = .map) {
        self.origin = origin
        self.coverage = coverage
        self.spacing = coverage.spacing(range: range, side: side)
        self.range = range
        self.side = side
        self.heights = heights
        self.source = source
        self.credits = credits
        low = heights.min() ?? 0
        high = heights.max() ?? 0
        let relief = high - low
        let minimum = max(range / 200, relief / 60)
        interval = [5.0, 10, 20, 25, 50, 100, 200, 500].first { $0 >= minimum } ?? 1000
        if coverage.isMap { contours() }
    }

    func position(_ i: Int) -> XY {
        (XY(Double(i % side), Double(i / side)) - middle) * spacing
    }

    func height(_ xy: XY, using display: [Double]? = nil) -> Double? {
        let heights = display ?? self.heights
        let p = xy / spacing + middle
        guard p.x >= 0, p.y >= 0, p.x < Double(side-1), p.y < Double(side-1) else { return nil }
        let x = Int(p.x), y = Int(p.y), i = y * side + x
        let dx = p.x - Double(x), dy = p.y - Double(y)
        return (heights[i] * (1-dx) + heights[i+1] * dx) * (1-dy)
            + (heights[i+side] * (1-dx) + heights[i+side+1] * dx) * dy
    }

    // Split each cell along a consistent diagonal, then interpolate both edge crossings.
    private mutating func contours() {
        let bold = CGMutablePath(), thin = CGMutablePath()
        var seen = Set<Int>()
        for y in 0..<(side - 1) {
            for x in 0..<(side - 1) {
                let i = y * side + x
                for j in [i+1, i+side] {
                    let v = [i, j, i+side+1].sorted { heights[$0] < heights[$1] }
                    let lo = heights[v[0]], hi = heights[v[2]]
                    if lo == hi { continue }
                    var level = floor(lo / interval) + 1
                    while level * interval <= hi {
                        let h = level * interval
                        func cut(_ a: Int, _ b: Int) -> XY {
                            position(a) + (position(b) - position(a)) * ((h - heights[a]) / (heights[b] - heights[a]))
                        }
                        let p = h <= heights[v[1]] ? cut(v[0],v[1]) : cut(v[1],v[2])
                        let q = cut(v[0],v[2])
                        let strong = Int(level).isMultiple(of: 5)
                        let path = strong ? bold : thin
                        path.move(to: CGPoint(x:q.x, y:q.y))
                        path.addLine(to: CGPoint(x:p.x, y:p.y))
                        let key = (y/8)*1000 + (x/8)
                        if strong && seen.insert(key).inserted {
                            labels.append(Segment(a:q,b:p,level:Int(h)))
                        }
                        level += 1
                    }
                }
            }
        }
        major = bold.copy()!
        minor = thin.copy()!
    }
}

// Cesium quantized-mesh 1.0, geographic TMS, little-endian. Rasterize only
// the requested sample positions. Normals, skirts and water masks are optional.
struct TerrainTile {
    typealias XY = SIMD2<Double>
    struct Sample {
        let index: Int
        let uv: XY
    }
    static func mesh(_ data: Data, at sites: [Sample]) throws -> [(Int, Double)] {
        try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var cursor = 24
            func read<T: FixedWidthInteger>(_ type: T.Type) throws -> Int {
                guard cursor + MemoryLayout<T>.size <= bytes.count else { throw TerrainError.malformed }
                defer { cursor += MemoryLayout<T>.size }
                return Int(T(littleEndian: bytes.loadUnaligned(fromByteOffset: cursor, as: T.self)))
            }
            let lo = Double(Float(bitPattern: UInt32(try read(UInt32.self))))
            let hi = Double(Float(bitPattern: UInt32(try read(UInt32.self))))
            cursor = 88
            let n = try read(UInt32.self)
            guard (-15000...15000).contains(lo), hi >= lo, hi <= 15000,
                  (3...500000).contains(n), bytes.count >= cursor + 6*n else { throw TerrainError.malformed }
            func deltas() throws -> [Double] {
                var value = 0
                return try (0..<n).map { _ in
                    let raw = try read(UInt16.self)
                    value += (raw >> 1) ^ -(raw & 1)
                    guard (0...32767).contains(value) else { throw TerrainError.malformed }
                    return Double(value) / 32767
                }
            }
            let u = try deltas(), v = try deltas(), h = try deltas()
            let wide = n > 65536
            if wide { cursor = (cursor + 3) & ~3 }
            let count = try read(UInt32.self)
            guard count <= 1_000_000, bytes.count >= cursor + count * (wide ? 12 : 6) else { throw TerrainError.malformed }
            var highest = 0
            func index() throws -> Int {
                let code = try wide ? read(UInt32.self) : read(UInt16.self)
                let i = highest - code
                if code == 0 { highest += 1 }
                guard (0..<n).contains(i) else { throw TerrainError.malformed }
                return i
            }
            func bin(_ a: Double) -> Int { min(31, max(0, Int(a * 32))) }
            var buckets = [[Sample]](repeating: [], count: 1024)
            for s in sites { buckets[bin(s.uv.y)*32 + bin(s.uv.x)].append(s) }
            var values = [Int: Double]()
            for _ in 0..<count {
                let a = try index(), b = try index(), c = try index()
                let x = u[b]-u[a], y = v[b]-v[a], z = u[c]-u[a], w = v[c]-v[a]
                let det = x*w - y*z
                if abs(det) < 1e-14 { continue }
                for row in bin(min(v[a],v[b],v[c]))...bin(max(v[a],v[b],v[c])) {
                    for col in bin(min(u[a],u[b],u[c]))...bin(max(u[a],u[b],u[c])) {
                        for s in buckets[row*32+col] {
                            let dx = s.uv.x-u[a], dy = s.uv.y-v[a]
                            let f = (w*dx-z*dy)/det, g = (x*dy-y*dx)/det
                            if f >= -1e-8, g >= -1e-8, f+g <= 1.00000001 {
                                values[s.index] = lo + (hi-lo) * (h[a]+f*(h[b]-h[a])+g*(h[c]-h[a]))
                            }
                        }
                    }
                }
            }
            guard values.count == sites.count else { throw TerrainError.coverage }
            return values.map { ($0.key, $0.value) }
        }
    }

    static func terrarium(_ data: Data, at sites: [Sample]) throws -> [(Int,Double)] {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
              props[kCGImagePropertyPixelWidth as String] as? Int == 256,
              props[kCGImagePropertyPixelHeight as String] as? Int == 256,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw TerrainError.malformed }
        var rgb = [UInt8](repeating: 0, count: 256*256*4)
        try rgb.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: 256, height: 256, bitsPerComponent: 8, bytesPerRow: 1024,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { throw TerrainError.malformed }
            context.draw(image, in: CGRect(x: 0, y: 0, width: 256, height: 256))
        }
        func height(_ x: Int, _ y: Int) -> Double {
            let i = 4 * (min(255,y)*256 + min(255,x))
            return Double(Int(rgb[i])*256 + Int(rgb[i+1]) - 32768) + Double(rgb[i+2])/256
        }
        return sites.map { s in
            let px = max(0, s.uv.x * 256 - 0.5), py = max(0, s.uv.y * 256 - 0.5)
            let x = Int(px), y = Int(py), a = px-Double(x), b = py-Double(y)
            let m = height(x,y)*(1-a) + height(x+1,y)*a
            let n = height(x,y+1)*(1-a) + height(x+1,y+1)*a
            return (s.index, m*(1-b) + n*b)
        }
    }
}

// Retain the sampled heights and precomputed contours for recent views.
// Larger 3D grids can satisfy smaller windows. Contour maps stay independent.
struct TerrainGridCache {
    private var grids: [GroundGrid] = []

    mutating func insert(_ grid: GroundGrid) {
        grids.removeAll { $0.source == grid.source && $0.range == grid.range &&
            grid.coverage.includes($0.coverage) &&
            $0.origin.vector(to: grid.origin).meters < grid.range * grid.coverage.recenterAt }
        grids.insert(grid, at: 0)
        if grids.count > 10 { grids.removeLast() }
    }

    mutating func find(center: GeoPoint, range: Double, source: TerrainSource,
                       coverage: TerrainCoverage = .map) -> GroundGrid? {
        guard let i = grids.firstIndex(where: {
            $0.source == source && $0.range == range && $0.coverage.includes(coverage) &&
            $0.origin.vector(to: center).meters < range * coverage.recenterAt
        }) else { return nil }
        let grid = grids.remove(at: i)
        grids.insert(grid, at: 0)
        return grid
    }
}

// Separate public tile stores. Never store a request, token or GPS fix.
actor TerrainFileCache {
    static let mapzen = TerrainFileCache()
    static let copernicus = TerrainFileCache(folder: URL.cachesDirectory.appending(path: "Tricorder/GLO90"),
                                            limit: 192 * 1024 * 1024, suffix: "tif")
    private let suffix: String
    struct Tile {
        let level: Int, x: Int, y: Int
        var name: String { "\(level)-\(x)-\(y)" }
    }
    private let folder: URL
    private let limit: Int
    private let lifetime: TimeInterval = 7 * 24 * 3600
    private let files = FileManager.default
    private var diskBytes: Int?

    init(folder: URL = URL.cachesDirectory.appending(path: "Tricorder/Mapzen"), limit: Int = 64 * 1024 * 1024, suffix: String = "png") {
        self.suffix = suffix
        self.folder = folder
        self.limit = limit
    }

    func read(_ tile: Tile, now: Date = Date()) -> Data? {
        let url = folder.appendingPathComponent(tile.name).appendingPathExtension(suffix)
        guard let attr = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
              let date = attr.contentModificationDate, (0..<lifetime).contains(now.timeIntervalSince(date)),
              let size = attr.fileSize, size > 0, size <= min(limit, 16_000_000) else { return nil }
        return try? Data(contentsOf: url)
    }

    func store(_ data: Data, for tile: Tile) {
        guard !data.isEmpty, data.count <= limit, !Task.isCancelled else { return }
        do {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            let destination = folder.appendingPathComponent(tile.name).appendingPathExtension(suffix)
            let previous = (try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            try data.write(to: destination, options: .atomic)
            // Scan on first write and at capacity, never for every tile in a pan.
            if let diskBytes, diskBytes + data.count - previous <= limit {
                self.diskBytes = diskBytes + data.count - previous
                return
            }
            diskBytes = nil
            let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
            let urls = try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))
            var entries: [(url: URL, date: Date, size: Int)] = []
            var total = 0
            for url in urls where url.pathExtension == suffix {
                guard let attr = try? url.resourceValues(forKeys: keys),
                      let date = attr.contentModificationDate, let size = attr.fileSize else { continue }
                entries.append((url, date, size))
                total += size
            }
            let cutoff = Date().addingTimeInterval(-lifetime)
            let target = total > limit ? max(data.count, limit - limit / 10) : limit
            for item in entries.sorted(by: { $0.date < $1.date }) {
                if total <= target && item.date >= cutoff { break }
                if item.url.lastPathComponent == destination.lastPathComponent { continue }
                try files.removeItem(at: item.url)
                total -= item.size
            }
            diskBytes = total
        } catch {
            // Cache eviction or low storage must not prevent displaying a tile.
        }
    }
}

enum TerrainService {
    private struct Endpoint: Decodable {
        struct Credit: Decodable { let html: String }
        let url: URL, accessToken: String
        let attributions: [Credit]?
    }
    private struct Layer: Decodable {
        let tiles: [String], version: String?
        let scheme: String?, projection: String?, format: String
        let maxzoom: Int?
    }
    private struct TileID: Hashable { let x: Int, y: Int }
    private static let client: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 14
        config.timeoutIntervalForResource = 28
        config.httpMaximumConnectionsPerHost = 4
        config.urlCache = nil
        return URLSession(configuration: config)
    }()

    private static func get(_ url: URL, token: String? = nil, mesh: Bool = false) async throws -> Data {
        try Task.checkCancellation()
        var request = URLRequest(url: url)
        if let token {
            guard url.scheme == "https", let host = url.host,
                  host == "cesium.com" || host.hasSuffix(".cesium.com") else { throw TerrainError.response }
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        }
        if mesh { request.setValue("application/vnd.quantized-mesh,application/octet-stream;q=0.9", forHTTPHeaderField: "Accept") }
        let (data, response) = try await client.data(for: request)
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200:
            guard data.count < 16_000_000 else { throw TerrainError.malformed }
            return data
        case 401, 403: throw token == nil ? TerrainError.response : TerrainError.key
        case 404, 204: throw TerrainError.coverage
        default: throw TerrainError.response
        }
    }

    static func load(center: GeoPoint, range: Double, source: TerrainSource, refresh: Bool = false,
                     coverage: TerrainCoverage = .map) async throws -> GroundGrid {
        guard abs(center.lat) < 84, source != .off else { throw TerrainError.coverage }
        if source == .copernicus {
            return try await CopernicusDEM.load(center: center, range: range, refresh: refresh, coverage: coverage) { try await get($0) }
        }
        var credits = "Mapzen Terrain Tiles • AWS Open Data • Data sources include SRTM, USGS and other contributors."
        var template = "https://s3.amazonaws.com/elevation-tiles-prod/terrarium/{z}/{x}/{y}.png"
        var key: String?
        let ion = source == .ion
        let width = cos(center.lat * GeoPoint.rad) * 2 * Double.pi * GeoPoint.radius
        // Limit the number of simultaneous tiles at shallow angles.
        let tileWidth = range * max(3.2, 2 * coverage.halfSpan / 3)
        let level = Int(log2(width / tileWidth))
        var zoom = ion ? min(14, level - 1) : min(13, level)
        if ion {
            guard let token = IonKey.read() else { throw TerrainError.key }
            let endpoint = try await get(URL(string: "https://api.cesium.com/v1/assets/1/endpoint")!, token: token)
            let asset = try JSONDecoder().decode(Endpoint.self, from: endpoint)
            key = asset.accessToken
            let metadata = try await get(asset.url.appendingPathComponent("layer.json"), token: key)
            let layer = try JSONDecoder().decode(Layer.self, from: metadata)
            guard let path = layer.tiles.first, layer.format.hasPrefix("quantized-mesh"),
                  layer.projection == nil || layer.projection == "EPSG:4326",
                  layer.scheme == nil || layer.scheme == "tms" else { throw TerrainError.malformed }
            let root = asset.url.absoluteString
            let relative = path.hasPrefix("https://") ? path : root + (root.hasSuffix("/") ? "" : "/") + path
            template = relative.replacingOccurrences(of: "{version}", with: layer.version ?? "1.0.0")
            zoom = min(zoom, layer.maxzoom ?? 14)
            credits = (["Cesium World Terrain • Cesium ion"] + (asset.attributions ?? []).map {
                $0.html.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                    .replacingOccurrences(of: "&copy;", with: "©").replacingOccurrences(of: "&amp;", with: "&")
            }).joined(separator: "  ")
        }
        for level in stride(from: max(1,zoom), through: max(1,zoom-3), by: -1) {
            do {
                return try await grid(center: center, range: range, level: level, source: source,
                                      template: template, key: key, credits: credits, refresh: refresh, coverage: coverage)
            } catch TerrainError.coverage { continue }
        }
        throw TerrainError.coverage
    }

    private static func grid(center: GeoPoint, range: Double, level: Int, source: TerrainSource,
                             template: String, key: String?, credits: String, refresh: Bool,
                             coverage: TerrainCoverage) async throws -> GroundGrid {
        let n = coverage.side, ion = source == .ion, scale = pow(2.0, Double(level))
        let step = coverage.spacing(range: range, side: n)
        var groups = [TileID: [TerrainTile.Sample]]()
        for i in 0..<(n*n) {
            if i % n == 0 { try Task.checkCancellation() }
            let p = center.offset(east: Double(i%n - n/2)*step, north: Double(i/n - n/2)*step)
            let x = (p.lon + 180) / (ion ? 180 : 360) * scale
            let y = ion ? (p.lat + 90)/180 * scale : (1 - asinh(tan(p.lat * GeoPoint.rad)) / .pi) * 0.5 * scale
            let id = TileID(x: Int(x), y: Int(y))
            groups[id, default: []].append(.init(index: i, uv: SIMD2(x-floor(x), y-floor(y))))
        }
        var heights = [Double](repeating: .nan, count: n*n)
        try await withThrowingTaskGroup(of: [(Int, Double)].self) { group in
            for (tile, samples) in groups {
                let path = template.replacingOccurrences(of: "{z}", with: String(level))
                    .replacingOccurrences(of: "{x}", with: String(tile.x))
                    .replacingOccurrences(of: "{y}", with: String(tile.y))
                guard let url = URL(string: path) else { throw TerrainError.malformed }
                group.addTask {
                    try Task.checkCancellation()
                    if ion {
                        let data = try await get(url, token: key, mesh: true)
                        try Task.checkCancellation()
                        return try TerrainTile.mesh(data, at: samples)
                    }
                    let id = TerrainFileCache.Tile(level: level, x: tile.x, y: tile.y)
                    if !refresh, let cached = await TerrainFileCache.mapzen.read(id),
                       let values = try? TerrainTile.terrarium(cached, at: samples) {
                        return values
                    }
                    let data = try await get(url)
                    try Task.checkCancellation()
                    let values = try TerrainTile.terrarium(data, at: samples)
                    await TerrainFileCache.mapzen.store(data, for: id)
                    return values
                }
            }
            for try await batch in group { for (i, height) in batch { heights[i] = height } }
        }
        guard heights.allSatisfy({ $0.isFinite && abs($0) <= 15000 }) else { throw TerrainError.malformed }
        try Task.checkCancellation()
        return GroundGrid(origin: center, range: range, side: n, heights: heights, source: source, credits: credits,
                          coverage: coverage)
    }
}
