import Foundation
import CoreGraphics
import simd

enum NavLayer: String, CaseIterable {
    case map = "MAP", terrain = "TERRAIN", city = "CITY"
}

extension CityBuilding {
    // Even-odd membership includes courtyards and disjoint polygon rings.
    func contains(_ point: XY) -> Bool {
        var inside = false
        for ring in rings {
            guard var a = ring.last else { continue }
            for b in ring {
                if (a.y > point.y) != (b.y > point.y),
                   point.x < a.x + (point.y-a.y)*(b.x-a.x)/(b.y-a.y) { inside.toggle() }
                a = b
            }
        }
        return inside
    }
}

struct CityDistrict: Sendable {
    let area: CityArea
    let buildings: [CityBuilding]
    let partial: Bool

    static func load(_ area: CityArea, store: CityStore = .shared) async throws -> CityDistrict {
        async let overture = CityOverture.load(area, store:store)
        async let atlas = CityAtlas.load(area, store:store)
        let first = (try? await overture) ?? CityBatch(partial:true)
        let fallback = (try? await atlas) ?? CityBatch(partial:true)
        try Task.checkCancellation()
        let buildings = try merge(first.buildings, fallback.buildings)
        return CityDistrict(area:area, buildings:buildings, partial:first.partial || fallback.partial)
    }

    // Source IDs differ. Index footprints by 100 m cells, then check polygon
    // overlap rather than transferring a nearby tower's height across a street.
    static func merge(_ overture: [CityBuilding], _ atlas: [CityBuilding]) throws -> [CityBuilding] {
        var result = overture
        let parents = Set(overture.compactMap { $0.height == nil ? nil : $0.parent })
        var cells = [SIMD2<Int>:[Int]]()
        func visit(_ box: CGRect, _ action: (SIMD2<Int>) -> Void) {
            for y in Int(floor(box.minY/100))...Int(floor(box.maxY/100)) {
                for x in Int(floor(box.minX/100))...Int(floor(box.maxX/100)) { action(SIMD2(x,y)) }
            }
        }
        for (i,item) in overture.enumerated() {
            visit(item.box) { cells[$0,default:[]].append(i) }
        }
        var best = [Double](repeating:0,count:overture.count)
        for (n,estimate) in atlas.enumerated() {
            if n % 128 == 0 { try Task.checkCancellation() }
            guard let height = estimate.height else { continue }
            var candidates = Set<Int>()
            visit(estimate.box) { if let list = cells[$0] { candidates.formUnion(list) } }
            var overlaps = false, match: Int?, score = 0.0
            for i in candidates {
                let a = overture[i], common = a.box.intersection(estimate.box)
                guard common.width > 0, common.height > 0 else { continue }
                let areaA = a.box.width * a.box.height, areaB = estimate.box.width * estimate.box.height
                let area = common.width * common.height
                guard area >= min(areaA,areaB)*0.12 else { continue }
                let union = a.box.union(estimate.box)
                var both = 0, either = 0
                for y in 0..<5 {
                    for x in 0..<5 {
                        let point = SIMD2(union.minX+(Double(x)+0.5)*union.width/5,
                                          union.minY+(Double(y)+0.5)*union.height/5)
                        let left = a.contains(point), right = estimate.contains(point)
                        if left || right { either += 1 }
                        if left && right { both += 1 }
                    }
                }
                let ratio = Double(both)/Double(max(1,either))
                if ratio > 0.12 || (area > areaB*0.65 && a.contains(SIMD2(estimate.box.midX,estimate.box.midY))) {
                    overlaps = true
                }
                let quality = min(ratio, area/(areaA + areaB - area))
                if quality > score { match = i; score = quality }
            }
            if let i = match, score >= 0.5, score > best[i], overture[i].height == nil,
               !parents.contains(overture[i].id), height > result[i].base {
                result[i].height = height
                result[i].estimated = true
                best[i] = score
            } else if !overlaps { result.append(estimate) }
        }
        return result
    }
}

// Prepare wall, roof and footprint points off the main actor. Heights are
// metres above local ground, independent of terrain exaggeration and smoothing.
struct CityCloud: Sendable {
    struct Block: Sendable {
        let center: SIMD2<Double>
        let radius: Double
        let building: CityBuilding
        let points: Range<Int>
    }
    let origin: GeoPoint
    let range: Double
    let offset: SIMD2<Double>
    var blocks = [Block]()
    var points = [SIMD4<Float>]()
    var listed = 0, estimated = 0, outlines = 0
    var limited = false

    static func sample(_ district: CityDistrict, center: GeoPoint, range: Double, extent: Double) async throws -> Self {
        let offset = district.area.center.relative(to:center)
        var result = Self(origin:center, range:range, offset:offset)
        let radius = extent + range*0.45
        let box = CGRect(x:-offset.x-radius, y:-offset.y-radius, width:radius*2,height:radius*2)
        func distance(_ b: CityBuilding) -> Double {
            simd_length_squared(SIMD2(b.box.midX,b.box.midY) + offset)
        }
        let visible = district.buildings.filter { box.intersects($0.box) }.sorted { distance($0) < distance($1) }
        for (i,b) in visible.enumerated() {
            if i % 32 == 0 { try Task.checkCancellation() }
            if result.points.count >= 750000 { result.limited = true; break }
            let step = max(1.7,range/68) * max(1,sqrt(distance(b))/(2*range))
            result.add(b, offset:offset, step:step)
        }
        return result
    }

    private mutating func add(_ b: CityBuilding, offset: SIMD2<Double>, step: Double) {
        let start = points.count
        let top = b.height ?? 0
        if b.height == nil { outlines += 1 }
        else if b.estimated { estimated += 1 }
        else { listed += 1 }
        let blockCenter = SIMD2(b.box.midX,b.box.midY) + offset
        let radius = hypot(b.box.width,b.box.height)*0.5
        let spacing = max(step,sqrt(b.box.width*b.box.height/18000))
        func point(_ p: SIMD2<Double>, _ z: Double) -> SIMD4<Float> {
            let band = b.height == nil ? 0 : 1 + Int(min(1,sqrt(z/200))*23)
            return SIMD4(Float(p.x+offset.x),Float(p.y+offset.y),Float(z),Float(band))
        }
        for ring in b.rings {
            guard var a = ring.last else { continue }
            for p in ring {
                let count = max(1,Int(ceil(simd_length(p-a)/spacing)))
                for j in 0..<count {
                    let xy = a + (p-a)*(Double(j)/Double(count))
                    points.append(point(xy,top))
                    if top > b.base {
                        for z in stride(from:b.base,to:top-spacing*0.45,by:spacing) {
                            points.append(point(xy,z))
                        }
                    }
                    if points.count-start > 40000 { break }
                }
                a = p
                if points.count-start > 40000 { break }
            }
            if points.count-start > 40000 { break }
        }
        if b.height != nil {
            for y in stride(from:b.box.minY + spacing/2,to:b.box.maxY,by:spacing) {
                var cuts = [Double]()
                for ring in b.rings {
                    guard var a = ring.last else { continue }
                    for p in ring {
                        if (a.y > y) != (p.y > y) { cuts.append(a.x+(y-a.y)*(p.x-a.x)/(p.y-a.y)) }
                        a = p
                    }
                }
                cuts.sort()
                for j in stride(from:1,to:cuts.count,by:2) {
                    for x in stride(from:cuts[j-1]+spacing/2,to:cuts[j],by:spacing) {
                        points.append(point(SIMD2(x,y),top))
                    }
                }
            }
        }
        blocks.append(Block(center:blockCenter,radius:radius,building:b,points:start..<points.count))
    }
}
