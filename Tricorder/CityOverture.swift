import Foundation
import CoreGraphics
import zlib

// PMTiles v3 byte ranges and Mapbox Vector Tile 2 polygon geometry.
// https://github.com/protomaps/PMTiles/blob/main/spec/v3/spec.md
// https://github.com/mapbox/vector-tile-spec/tree/master/2.1
enum CityOverture {
    struct Tile: Hashable {
        static let n = 16384
        let x: Int
        let y: Int
        init(_ point: GeoPoint) {
            x = Int((point.lon + 180) / 360 * Double(Self.n)) % Self.n
            y = max(0, min(Self.n-1, Int((1 - asinh(tan(point.lat * GeoPoint.rad)) / .pi) * Double(Self.n)/2)))
        }
        init(x: Int, y: Int) { self.x = x; self.y = y }

        // Hilbert position at zoom 14, following all smaller zoom levels.
        var id: Int {
            var result = (Self.n * Self.n - 1)/3, u = x, v = y
            var bit = Self.n/2
            while bit > 0 {
                let a = u & bit == 0 ? 0 : 1, b = v & bit == 0 ? 0 : 1
                result += bit*bit*((3*a) ^ b)
                if b == 0 {
                    if a == 1 { u = bit-1-u; v = bit-1-v }
                    swap(&u,&v)
                }
                bit >>= 1
            }
            return result
        }

        func local(x px: Int, y py: Int, extent: Double, origin: GeoPoint) -> CityBuilding.XY {
            let lon = (Double(x) + Double(px)/extent) / Double(Self.n)*360 - 180
            let lat = atan(sinh(.pi*(1 - 2*(Double(y) + Double(py)/extent)/Double(Self.n)))) / GeoPoint.rad
            return GeoPoint(lat:lat, lon:lon).relative(to:origin)
        }
    }

    static func inflateGzip(_ data: Data) throws -> Data {
        var stream = z_stream()
        guard inflateInit2_(&stream, 31, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw CityError.invalid }
        defer { inflateEnd(&stream) }
        return try data.withUnsafeBytes { src in
            stream.next_in = UnsafeMutablePointer(mutating: src.bindMemory(to: UInt8.self).baseAddress)
            stream.avail_in = UInt32(src.count)
            var result = Data(), block = [UInt8](repeating:0, count:65536)
            while result.count < 16_777_216 {
                let status = block.withUnsafeMutableBufferPointer { out in
                    stream.next_out = out.baseAddress
                    stream.avail_out = UInt32(out.count)
                    return inflate(&stream, Z_NO_FLUSH)
                }
                result.append(contentsOf: block.prefix(block.count - Int(stream.avail_out)))
                if status == Z_STREAM_END { return result }
                guard status == Z_OK else { throw CityError.invalid }
            }
            throw CityError.invalid
        }
    }

    struct Entry {
        var id: Int
        var run = 0, length = 0, offset = 0
    }
    static func directory(_ data: Data) throws -> [Entry] {
        var reader = CityBytes(try inflateGzip(data))
        let n = try reader.number()
        guard n <= 100000 else { throw CityError.invalid }
        var items = [Entry](), id = 0, next = 0
        for _ in 0..<n {
            let delta = try reader.number()
            guard delta < 1<<36 else { throw CityError.invalid }
            id += delta
            items.append(Entry(id:id))
        }
        for i in items.indices { items[i].run = try reader.number() }
        for i in items.indices { items[i].length = try reader.number() }
        for i in items.indices {
            let raw = try reader.number()
            guard raw < 1<<48, items[i].length <= 16_777_216 else { throw CityError.invalid }
            items[i].offset = raw == 0 ? next : raw-1
            next = items[i].offset + items[i].length
        }
        return items
    }

    static func load(_ area: CityArea, store: CityStore) async throws -> CityBatch {
        let version = try await store.release()
        guard let url = URL(string:CityStore.catalog + "/tiles/\(version)/buildings.pmtiles") else { throw CityError.invalid }
        @Sendable func read(_ start: Int, _ count: Int) async throws -> Data {
            try await store.read(url, key:"ov-" + version, offset:start, length:count)
        }
        let header = try await read(0, 127)
        guard header.prefix(8) == Data("PMTiles\u{3}".utf8), header[97] == 2, header[98] == 2,
              header[99] == 1, header[101] >= 14 else { throw CityError.invalid }
        func offset(_ i: Int) throws -> Int {
            var field = CityBytes(header.dropFirst(i))
            let n = try field.little(UInt64.self)
            guard n < 1<<48 else { throw CityError.invalid }
            return Int(n)
        }
        let leaves = try offset(40), payload = try offset(56)
        let root = try directory(await read(offset(8), offset(16)))
        let sw = Tile(area.sw), ne = Tile(area.ne), center = Tile(area.center)
        var tiles = [Tile]()
        let lastX = ne.x < sw.x ? ne.x + Tile.n : ne.x
        for x in sw.x...lastX {
            for y in ne.y...sw.y { tiles.append(Tile(x:x % Tile.n,y:y)) }
        }
        func distance(_ t: Tile) -> Int {
            let dx = abs(t.x-center.x)
            return min(dx,Tile.n-dx) + abs(t.y-center.y)
        }
        tiles.sort { distance($0) < distance($1) }
        var batch = CityBatch(partial:tiles.count > 36)
        var directories = [Int:[Entry]](), requests = [(Tile,Entry)]()
        for tile in tiles.prefix(36) {
            try Task.checkCancellation()
            let id = tile.id
            guard var entry = root.last(where:{ $0.id <= id }) else { continue }
            if entry.run == 0 {
                if directories[entry.offset] == nil {
                    do { directories[entry.offset] = try directory(await read(leaves+entry.offset, entry.length)) }
                    catch { try Task.checkCancellation(); batch.partial = true; directories[entry.offset] = [] }
                }
                guard let leaf = directories[entry.offset]?.last(where:{ $0.id <= id }) else { continue }
                entry = leaf
            }
            if id - entry.id < entry.run { requests.append((tile,entry)) }
        }
        // Join clipped buildings before comparing them to full Atlas footprints.
        var unique = [String:CityBuilding]()
        await withTaskGroup(of: [CityBuilding]?.self) { tasks in
            func collect(_ items: [CityBuilding]?) {
                guard let items else { batch.partial = true; return }
                for b in items {
                    unique[b.id] = unique[b.id].map { stitch($0,b) } ?? b
                }
            }
            for (i,item) in requests.enumerated() {
                if i >= 4, let items = await tasks.next() { collect(items) }
                if Task.isCancelled { break }
                tasks.addTask {
                    do {
                        let raw = try await read(payload+item.1.offset, item.1.length)
                        return try decode(inflateGzip(raw), tile:item.0, area:area)
                    } catch { return nil }
                }
            }
            for await items in tasks { collect(items) }
        }
        try Task.checkCancellation()
        batch.buildings = Array(unique.values)
        return batch
    }

    // Adjacent tiles overlap. Appending the rings directly would leave a hole
    // in that overlap when testing membership with the even-odd rule.
    static func stitch(_ a: CityBuilding, _ b: CityBuilding) -> CityBuilding {
        if a.box.contains(b.box) { return a }
        if b.box.contains(a.box) { return b }
        func path(_ building: CityBuilding) -> CGPath {
            let result = CGMutablePath()
            for ring in building.rings {
                result.addLines(between: ring.map { CGPoint(x:$0.x,y:$0.y) })
                result.closeSubpath()
            }
            return result
        }
        let combined = path(a).union(path(b), using:.evenOdd)
        var rings = [[CityBuilding.XY]](), ring = [CityBuilding.XY]()
        combined.applyWithBlock { element in
            switch element.pointee.type {
            case .moveToPoint, .addLineToPoint:
                let p = element.pointee.points[0]
                ring.append(CityBuilding.XY(p.x,p.y))
            case .closeSubpath:
                if !ring.isEmpty && ring.first == ring.last { ring.removeLast() }
                if ring.count >= 3 { rings.append(ring) }
                ring = []
            default: break
            }
        }
        return CityBuilding(rings,height:a.height ?? b.height,base:a.base,id:a.id,parent:a.parent) ?? a
    }

    // Decode only the protobuf fields used by the building and building_part layers.
    private static func fields(_ data: Data, _ visit: (Int, Int, inout CityBytes) throws -> Bool) throws {
        var r = CityBytes(data)
        while r.remaining > 0 {
            let key = try r.number(), wire = key & 7
            if try visit(key >> 3,wire,&r) { continue }
            switch wire {
            case 0: while try r.byte() >= 128 {}
            case 1: _ = try r.take(8)
            case 2: _ = try r.bytes()
            case 5: _ = try r.take(4)
            default: throw CityError.invalid
            }
        }
    }

    private struct Value {
        var text: String?
        var number: Double?
        init(_ data: Data) throws {
            try fields(data) { key, wire, r in
                switch (key,wire) {
                case (1,2): text = String(decoding:try r.bytes(),as:UTF8.self)
                case (2,5): number = Double(Float(bitPattern:try r.little(UInt32.self)))
                case (3,1): number = try r.double()
                case (4,0),(5,0),(7,0): number = Double(try r.number())
                case (6,0): number = Double(try r.signed())
                default: return false
                }
                return true
            }
        }
    }

    static func decode(_ data: Data, tile: Tile, area: CityArea) throws -> [CityBuilding] {
        var result = [CityBuilding]()
        let bounds = area.bounds
        try fields(data) { field, wire, input in
            guard field == 3, wire == 2 else { return false }
            var layer = "", extent = 4096.0, keys = [String](), values = [Value](), features = [Data]()
            try fields(input.bytes()) { k,w,r in
                switch (k,w) {
                case (1,2): layer = String(decoding:try r.bytes(),as:UTF8.self)
                case (2,2): features.append(try r.bytes())
                case (3,2): keys.append(String(decoding:try r.bytes(),as:UTF8.self))
                case (4,2): values.append(try Value(r.bytes()))
                case (5,0): extent = Double(try r.number())
                default: return false
                }
                return true
            }
            guard layer == "building" || layer == "building_part", extent > 0 else { return true }
            for (i,feature) in features.enumerated() {
                if i % 128 == 0 { try Task.checkCancellation() }
                var id: String?, parent: String?, h: Double?, base = 0.0, underground = false
                var geometry = Data(), polygon = false
                try fields(feature) { k,w,r in
                    switch (k,w) {
                    case (2,2):
                        var tags = CityBytes(try r.bytes())
                        while tags.remaining > 0 {
                            let a = try tags.number(), b = try tags.number()
                            guard a < keys.count, b < values.count else { throw CityError.invalid }
                            switch keys[a] {
                            case "id": id = values[b].text
                            case "building_id": parent = values[b].text
                            case "height": h = values[b].number
                            case "min_height": base = values[b].number ?? 0
                            case "is_underground": underground = values[b].number == 1
                            default: break
                            }
                        }
                    case (3,0): polygon = try r.number() == 3
                    case (4,2): geometry = try r.bytes()
                    default: return false
                    }
                    return true
                }
                guard polygon, !underground, let id, layer == "building" || (h ?? 0) > 0 else { continue }
                var geo = CityBytes(geometry), x = 0, y = 0
                var rings = [[CityBuilding.XY]](), ring = [CityBuilding.XY]()
                while geo.remaining > 0 {
                    let cmd = try geo.number()
                    switch cmd & 7 {
                    case 1,2:
                        guard cmd >> 3 <= 65536 else { throw CityError.invalid }
                        for _ in 0..<(cmd >> 3) {
                            x += try geo.signed()
                            y += try geo.signed()
                            guard abs(x) < 1<<24, abs(y) < 1<<24 else { throw CityError.invalid }
                            ring.append(tile.local(x:x,y:y,extent:extent,origin:area.center))
                        }
                    case 7:
                        if ring.count >= 3 { rings.append(ring) }
                        ring = []
                    default: throw CityError.invalid
                    }
                }
                if let b = CityBuilding(rings, height:h, base:base, id:id, parent:parent), bounds.intersects(b.box) {
                    result.append(b)
                }
            }
            return true
        }
        return result
    }
}
