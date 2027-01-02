import Foundation
import libzstd

// Narrow reader for Taylor Geospatial's GBA LoD1 GeoParquet release.
// Parquet footers and page headers use the Thrift compact protocol.
// https://github.com/apache/parquet-format/blob/master/src/main/thrift/parquet.thrift
private enum ParquetField {
    case integer(Int), bytes(Data), list([ParquetField]), fields([Int: ParquetField]), none

    subscript(_ key: Int) -> Self {
        if case let .fields(items) = self { return items[key] ?? .none }
        return .none
    }
    var int: Int {
        get throws {
            guard case let .integer(n) = self, (0..<(1 << 48)).contains(n) else { throw CityError.invalid }
            return n
        }
    }
    var list: [Self] {
        get throws {
            guard case let .list(items) = self else { throw CityError.invalid }
            return items
        }
    }
    var number: Double {
        get throws {
            guard case let .bytes(bytes) = self, bytes.count == 8 else { throw CityError.invalid }
            var reader = CityBytes(bytes)
            return try reader.double()
        }
    }
    static func parse(_ input: inout CityBytes, type: Int = 12, depth: Int = 0) throws -> Self {
        guard depth < 18 else { throw CityError.invalid }
        switch type {
        case 1,2: return .none
        case 3: return .integer(try input.byte())
        case 4...6: return .integer(try input.signed())
        case 7: return .bytes(try input.take(8))
        case 8: return .bytes(try input.bytes())
        case 9,10:
            let tag = try input.byte()
            let n = tag >> 4 == 15 ? try input.number() : tag >> 4
            guard n <= min(50000,input.remaining) else { throw CityError.invalid }
            return .list(try (0..<n).map { _ in try parse(&input, type: tag & 15, depth: depth+1) })
        case 12:
            var result = [Int:Self](), key = 0
            while true {
                let tag = try input.byte()
                if tag == 0 { return .fields(result) }
                key = tag < 16 ? try input.signed() : key + (tag >> 4)
                guard (1...1000).contains(key) else { throw CityError.invalid }
                result[key] = try parse(&input, type: tag & 15, depth: depth+1)
            }
        default: throw CityError.invalid
        }
    }
}

enum CityAtlas {
    static func name(west: Int, north: Int) -> String {
        func lon(_ x: Int) -> String { (x < 0 ? "w" : "e") + String(format:"%03d",abs(x)) }
        func lat(_ y: Int) -> String { (y < 0 ? "s" : "n") + String(format:"%02d",abs(y)) }
        return "\(lon(west))_\(lat(north))_\(lon(west+5))_\(lat(north-5))"
    }

    private struct Block {
        let start, end, geometry, count: Int
    }

    // Skip row groups whose WGS-84 bounding box cannot intersect the window.
    private static func blocks(_ footer: Data, area: CityArea) throws -> [Block] {
        var input = CityBytes(footer)
        let groups = try ParquetField.parse(&input)[4].list
        var result = [Block]()
        let sw = area.sw, ne = area.ne
        for group in groups {
            let columns = try group[1].list.map { $0[3] }
            guard columns.count == 10, try columns[2][1].int == 5, try columns[9][1].int == 6 else { throw CityError.invalid }
            func bound(_ i: Int, minimum: Bool) throws -> Double {
                let stats = columns[i][12]
                if let value = try? stats[minimum ? 6 : 5].number { return value }
                return try stats[minimum ? 2 : 1].number
            }
            guard try bound(6, minimum:true) <= ne.lat, try bound(8, minimum:false) >= sw.lat else { continue }
            let left = try bound(5, minimum:true), right = try bound(7, minimum:false)
            if sw.lon <= ne.lon ? (left > ne.lon || right < sw.lon) : (left > ne.lon && right < sw.lon) { continue }
            let h = columns[2], g = columns[9]
            let start = try h[9].int, geom = try g[9].int, end = try geom + g[7].int, count = try group[3].int
            guard try h[4].int == 6, try g[4].int == 6, geom > start, count <= 65536 else { throw CityError.invalid }
            result.append(Block(start: start, end: end, geometry: geom, count: count))
        }
        return result
    }

    // The height and WKB columns use Zstandard, PLAIN values and one
    // definition level. Reject other encodings instead of guessing heights.
    private static func column(_ data: Data, rows: Int) throws -> CityBytes {
        var input = CityBytes(data), output = Data(), left = rows
        while left > 0 {
            let page = try ParquetField.parse(&input)
            let n = try page[5][1].int, size = try page[2].int
            guard try page[1].int == 0, try page[5][2].int == 0, n > 0, n <= left,
                  size > 4, size + output.count <= 32*1024*1024 else { throw CityError.invalid }
            let src = try input.take(page[3].int)
            var buffer = Data(count:size)
            let written = buffer.withUnsafeMutableBytes { dst in
                src.withUnsafeBytes { ptr in ZSTD_decompress(dst.baseAddress, size, ptr.baseAddress, ptr.count) }
            }
            guard written == size else { throw CityError.invalid }
            var raw = CityBytes(buffer)
            let length = Int(try raw.little(UInt32.self))
            var levels = CityBytes(try raw.take(length))
            guard try levels.number() == n * 2, try levels.byte() == 1 else { throw CityError.invalid }
            output.append(try raw.take(raw.remaining))
            left -= n
        }
        return CityBytes(output)
    }

    private static func decode(_ data: Data, block: Block, area: CityArea) throws -> [CityBuilding] {
        let split = block.geometry - block.start
        var heights = try column(data.prefix(split), rows:block.count)
        var shapes = try column(data.dropFirst(split), rows:block.count)
        var result = [CityBuilding]()
        let bounds = area.bounds
        for i in 0..<block.count {
            if i % 512 == 0 { try Task.checkCancellation() }
            let height = try heights.double()
            let size = Int(try shapes.little(UInt32.self))
            var wkb = CityBytes(try shapes.take(size))
            guard height > 0, height <= 1000 else { continue }
            guard try wkb.byte() == 1, try wkb.little(UInt32.self) == 3 else { throw CityError.invalid }
            let nr = try wkb.little(UInt32.self)
            guard nr <= 2048 else { throw CityError.invalid }
            var rings = [[CityBuilding.XY]]()
            for _ in 0..<nr {
                let count = try wkb.little(UInt32.self)
                guard count >= 4, count <= 65536 else { throw CityError.invalid }
                var ring = [CityBuilding.XY]()
                for j in 0..<count {
                    let lon = try wkb.double(), lat = try wkb.double()
                    if j+1 < count { ring.append(GeoPoint(lat:lat, lon:lon).relative(to:area.center)) }
                }
                rings.append(ring)
            }
            if let item = CityBuilding(rings, height:height, estimated:true), bounds.intersects(item.box) {
                result.append(item)
            }
        }
        return result
    }

    static func load(_ area: CityArea, store: CityStore) async throws -> CityBatch {
        var batch = CityBatch()
        let west = Int(floor(area.sw.lon / 5))*5, east = Int(floor(area.ne.lon / 5))*5
        let south = Int(floor(area.sw.lat / 5))*5, north = Int(floor(area.ne.lat / 5))*5
        for x in Set([west,east]).sorted() {
            for y in Set([south,north]).sorted() {
                let key = name(west:x, north:y+5)
                let url = URL(string:"https://data.source.coop/tge-labs/globalbuildingatlas-lod1/\(key).parquet")!
                do {
                    var tail = CityBytes(try await store.read(url, key:key, offset:-8, length:8))
                    let size = Int(try tail.little(UInt32.self))
                    guard try tail.take(4) == Data("PAR1".utf8) else { throw CityError.invalid }
                    let footer = try await store.read(url, key:key, offset:-(size+8), length:size+8)
                    let ranges = try blocks(footer, area:area)
                    if ranges.count > 24 { batch.partial = true }
                    for block in ranges.prefix(24) {
                        try Task.checkCancellation()
                        do {
                            let data = try await store.read(url, key:key, offset:block.start, length:block.end-block.start)
                            batch.buildings += try decode(data, block:block, area:area)
                        } catch {
                            try Task.checkCancellation()
                            batch.partial = true
                        }
                    }
                } catch CityError.missing { continue }
                catch { try Task.checkCancellation(); batch.partial = true }
            }
        }
        return batch
    }
}
