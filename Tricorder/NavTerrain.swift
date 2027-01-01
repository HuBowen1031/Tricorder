import Foundation
@preconcurrency import CoreGraphics
import ImageIO
import Security

enum TerrainSource: String, CaseIterable {
    case ion = "Cesium ion", publicDEM = "Mapzen", off = "Off"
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
    let source: TerrainSource
    let credits: String
    let interval: Double
    private(set) var labels = [Segment]()
    private(set) var major = CGPath(rect: .zero, transform: nil)
    private(set) var minor = CGPath(rect: .zero, transform: nil)
    var spacing: Double { range * 2.8 / Double(side - 1) }
    var middle: Double { Double(side - 1) * 0.5 }

    init(origin: GeoPoint, range: Double, side: Int, heights: [Double], source: TerrainSource, credits: String) {
        self.origin = origin
        self.range = range
        self.side = side
        self.heights = heights
        self.source = source
        self.credits = credits
        let relief = (heights.max() ?? 0) - (heights.min() ?? 0)
        let minimum = max(range / 200, relief / 60)
        interval = [5.0, 10, 20, 25, 50, 100, 200, 500].first { $0 >= minimum } ?? 1000
        contours()
    }

    func position(_ i: Int) -> XY {
        (XY(Double(i % side), Double(i / side)) - middle) * spacing
    }

    func height(_ xy: XY) -> Double? {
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

    static func load(center: GeoPoint, range: Double, source: TerrainSource) async throws -> GroundGrid {
        guard abs(center.lat) < 84, source != .off else { throw TerrainError.coverage }
        var credits = "Mapzen Terrain Tiles • AWS Open Data • Data sources include SRTM, USGS and other contributors."
        var template = "https://s3.amazonaws.com/elevation-tiles-prod/terrarium/{z}/{x}/{y}.png"
        var key: String?
        let ion = source == .ion
        let width = cos(center.lat * GeoPoint.rad) * 2 * Double.pi * GeoPoint.radius
        var zoom = ion ? min(14, Int(log2(width / (range*3.2))) - 1) : min(13, Int(log2(width / (range*3.2))))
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
                                      template: template, key: key, credits: credits)
            } catch TerrainError.coverage { continue }
        }
        throw TerrainError.coverage
    }

    private static func grid(center: GeoPoint, range: Double, level: Int, source: TerrainSource,
                             template: String, key: String?, credits: String) async throws -> GroundGrid {
        let n = 97, ion = source == .ion, scale = pow(2.0, Double(level))
        var groups = [TileID: [TerrainTile.Sample]]()
        for i in 0..<(n*n) {
            let step = range * 2.8 / Double(n-1)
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
                    let data = try await get(url, token: key, mesh: ion)
                    try Task.checkCancellation()
                    return try ion ? TerrainTile.mesh(data, at: samples) : TerrainTile.terrarium(data, at: samples)
                }
            }
            for try await batch in group { for (i, height) in batch { heights[i] = height } }
        }
        guard heights.allSatisfy({ $0.isFinite && abs($0) <= 15000 }) else { throw TerrainError.malformed }
        try Task.checkCancellation()
        return GroundGrid(origin: center, range: range, side: n, heights: heights, source: source, credits: credits)
    }
}
