import Foundation
import zlib

// Public AWS GLO-90 tiles. North and west boundary samples are included,
// south and east belong to the adjacent tile. Longitude spacing varies by band.
// https://copernicus-dem-90m.s3.amazonaws.com/readme.html
enum CopernicusDEM {
    static let credits = "Produced using Copernicus WorldDEM™-90 © DLR e.V. 2010–2014 and © Airbus Defence and Space GmbH 2014–2018 provided under COPERNICUS by the European Union and ESA, all rights reserved."

    struct Tile: Hashable, Sendable {
        let south: Int
        let west: Int

        var width: Int {
            switch abs(Double(south) + 0.5) {
            case ..<50: return 1200
            case ..<60: return 800
            case ..<70: return 600
            case ..<80: return 400
            case ..<85: return 240
            default: return 120
            }
        }

        var name: String {
            let lat = (south < 0 ? "S" : "N") + String(format: "%02d", abs(south))
            let lon = (west < 0 ? "W" : "E") + String(format: "%03d", abs(west))
            return "Copernicus_DSM_COG_30_\(lat)_00_\(lon)_00_DEM"
        }
    }

    struct Sample: Sendable {
        let index: Int
        let column: Int
        let weight: Double
    }
    typealias Rows = [Int: [Sample]]

    // Interpolate on the native lattice, including across degree boundaries
    // and the date line. Each of the two rows can have a different spacing.
    static func add(_ point: GeoPoint, index: Int, to groups: inout [Tile: Rows]) {
        let y = (90 - point.lat) * 1200
        for row in Int(y)...Int(y)+1 {
            let wy = 1 - abs(y - Double(row))
            guard wy > 0 else { continue }
            let south = 89 - row / 1200
            let width = Tile(south: south, west: 0).width
            let x = (point.lon + 180) * Double(width)
            for column in Int(x)...Int(x)+1 {
                let weight = wy * (1 - abs(x - Double(column)))
                guard weight > 0 else { continue }
                let tile = Tile(south: south, west: (column / width) % 360 - 180)
                let sample = Sample(index: index, column: column % width, weight: weight)
                groups[tile, default: [:]][row % 1200, default: []].append(sample)
            }
        }
    }

    // Accept only the published GLO-90 single-block Float32 TIFF layout.
    // Ignore the lower resolution overviews. Bound all offsets before inflating.
    static func decode(_ data: Data, tile: Tile, rows: Rows) throws -> [(Int, Double)] {
        let block = 2048
        var pixels = [UInt8](repeating: 0, count: block * block * 4)
        try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            func u16(_ i: Int) -> Int { Int(UInt16(littleEndian: bytes.loadUnaligned(fromByteOffset: i, as: UInt16.self))) }
            func u32(_ i: Int) -> Int { Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: i, as: UInt32.self))) }
            guard bytes.count >= 8, u16(0) == 0x4949, u16(2) == 42 else { throw TerrainError.malformed }
            let start = u32(4)
            guard start >= 8, start + 2 <= bytes.count else { throw TerrainError.malformed }
            let count = u16(start)
            guard count <= 128, start + 2 + count * 12 <= bytes.count else { throw TerrainError.malformed }
            var tags = [Int: Int]()
            for n in 0..<count {
                let entry = start + 2 + n * 12
                guard u32(entry + 4) == 1 else { continue }
                switch u16(entry + 2) {
                case 3: tags[u16(entry)] = u16(entry + 8)
                case 4: tags[u16(entry)] = u32(entry + 8)
                default: break
                }
            }
            guard tags[256] == tile.width, tags[257] == 1200, tags[258] == 32,
                  tags[259] == 8, tags[277] == 1, tags[317] == 3, tags[339] == 3,
                  tags[322] == block, tags[323] == block,
                  let offset = tags[324], let length = tags[325], length > 0,
                  offset + length <= bytes.count else { throw TerrainError.malformed }
            let expected = pixels.count
            var actual = uLongf(expected)
            let result = uncompress(&pixels, &actual, bytes.bindMemory(to: UInt8.self).baseAddress! + offset, uLong(length))
            guard result == Z_OK, actual == expected else { throw TerrainError.malformed }
        }
        try Task.checkCancellation()
        var result = [(Int, Double)]()
        // Predictor 3 stores horizontal differences of four consecutive byte
        // planes, most significant first. The prefix sum spans plane boundaries.
        try pixels.withUnsafeMutableBufferPointer { buffer in
            for row in rows.keys.sorted() {
                guard let samples = rows[row] else { continue }
                guard (0..<1200).contains(row) else { throw TerrainError.malformed }
                let p = buffer.baseAddress! + row * block * 4
                for k in 1..<(block * 4) { p[k] &+= p[k - 1] }
                for s in samples {
                    let x = s.column
                    guard (0..<tile.width).contains(x) else { throw TerrainError.malformed }
                    let bits = UInt32(p[x]) << 24 | UInt32(p[x+block]) << 16 |
                               UInt32(p[x+2*block]) << 8 | UInt32(p[x+3*block])
                    let h = Double(Float(bitPattern: bits))
                    guard h.isFinite, abs(h) <= 15000 else { throw TerrainError.malformed }
                    result.append((s.index, h * s.weight))
                }
            }
        }
        return result
    }

    static func load(center: GeoPoint, range: Double, refresh: Bool,
                     coverage: TerrainCoverage = .map,
                     cache: TerrainFileCache = .copernicus,
                     fetch: @Sendable @escaping (URL) async throws -> Data) async throws -> GroundGrid {
        let n = coverage.side, step = coverage.spacing(range: range, side: n)
        var groups = [Tile: Rows]()
        for i in 0..<(n*n) {
            if i % n == 0 { try Task.checkCancellation() }
            let point = center.offset(east: Double(i%n - n/2)*step, north: Double(i/n - n/2)*step)
            add(point, index: i, to: &groups)
        }
        var heights = [Double](repeating: 0, count: n*n)
        // Limit concurrent 16 MiB decompression buffers near tile boundaries.
        try await withThrowingTaskGroup(of: [(Int, Double)].self) { tasks in
            for (i, entry) in groups.enumerated() {
                try Task.checkCancellation()
                if i >= 2, let samples = try await tasks.next() {
                    for (index, height) in samples { heights[index] += height }
                }
                let (tile, rows) = entry
                tasks.addTask {
                    try Task.checkCancellation()
                    let id = TerrainFileCache.Tile(level: 90, x: tile.west, y: tile.south)
                    if !refresh, let cached = await cache.read(id),
                       let values = try? decode(cached, tile: tile, rows: rows) { return values }
                    try Task.checkCancellation()
                    let url = URL(string: "https://copernicus-dem-90m.s3.eu-central-1.amazonaws.com/\(tile.name)/\(tile.name).tif")!
                    let data: Data
                    do { data = try await fetch(url) }
                    catch TerrainError.coverage { return [] } // AWS omits ocean-only cells.
                    try Task.checkCancellation()
                    let samples = try decode(data, tile: tile, rows: rows)
                    await cache.store(data, for: id)
                    return samples
                }
            }
            for try await samples in tasks {
                for (index, height) in samples { heights[index] += height }
            }
        }
        try Task.checkCancellation()
        return GroundGrid(origin: center, range: range, side: n, heights: heights,
                          source: .copernicus, credits: credits, coverage: coverage)
    }
}
