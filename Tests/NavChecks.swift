import Foundation

@main
struct NavChecks {
    static func main() async throws {
        var horizon = SkyHorizon()
        horizon.toggleZero()
        precondition(!horizon.isRelative && horizon.angles == nil)
        for pose: SIMD3<Double> in [SIMD3(0,0,-1), SIMD3(0.3,-0.4,-0.866), SIMD3(0,-1,0), SIMD3(0,0,1)] {
            horizon.update(pose)
            let absolute = horizon.angles!
            horizon.toggleZero()
            precondition(horizon.isRelative && abs(horizon.angles!.pitch) < 0.001 && abs(horizon.angles!.bank) < 0.001)
            horizon.update(nil)
            precondition(horizon.angles == nil && horizon.isRelative)
            horizon.update(pose)
            horizon.toggleZero()
            precondition(!horizon.isRelative && horizon.angles!.pitch == absolute.pitch && horizon.angles!.bank == absolute.bank)
        }
        // A vertical mount must stay stable as the phone tilts past vertical.
        horizon.update(SIMD3(0,-1,0))
        horizon.toggleZero()
        let ten = 10 * GeoPoint.rad
        horizon.update(SIMD3(0,-cos(ten),sin(ten)))
        precondition(abs(horizon.angles!.pitch-10) < 0.001 && abs(horizon.angles!.bank) < 0.001)
        horizon.update(SIMD3(sin(ten),-cos(ten),0))
        precondition(abs(horizon.angles!.bank-10) < 0.001 && abs(horizon.angles!.pitch) < 0.001)
        print("PASS SKY zero, tilt, bank, missing sample and gravity reset")

        let point = GeoPoint(lat: 30.65, lon: 104.07)
        precondition(abs(point.vector(to:point.offset(east:100,north:0)).bearing-90) < 0.01)
        precondition(abs(point.vector(to:point.offset(east:0,north:-100)).meters-100) < 0.01)
        precondition(GeoPoint.turn(-5) == 355 && GeoPoint.turn(361) == 1)
        let dateline = GeoPoint(lat:0,lon:179.9999)
        precondition(abs(dateline.offset(east:100,north:0).relative(to:dateline).x - 100) < 0.01)
        let beijing = GeoPoint(lat:39.908823,lon:116.397470).gcj
        precondition(abs(beijing.lat-39.910226) < 0.00002 && abs(beijing.lon-116.403714) < 0.00002)
        let outside = GeoPoint(lat:51.5, lon:0)
        precondition(outside.gcj == outside)
        let time = Date()
        let first = NavFix(point:point,date:time,accuracy:5)
        precondition(first.usable(at:time) && !first.usable(at:time.addingTimeInterval(18)))
        var trail = Trail()
        trail.append(first)
        let jitter = NavFix(point:point.offset(east:1,north:1),date:time.addingTimeInterval(2),accuracy:6)
        precondition(trail.next(jitter, starting:false) == nil)
        let next = NavFix(point:point.offset(east:15,north:0),date:time.addingTimeInterval(10),accuracy:5)
        trail.append(trail.next(next, starting:false)!)
        let gap = NavFix(point:point.offset(east:150,north:0),date:time.addingTimeInterval(110),accuracy:5)
        let resumed = trail.next(gap, starting:false)!
        precondition(resumed.newSegment)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:folder) }
        let log = TrailLog(file:folder.appendingPathComponent("route"))
        var mark = first
        mark.mark = 1
        for item in [first,next,mark,resumed] { try log.add(item) }
        let restored = try log.read()
        precondition(restored.marks == [mark] && restored.samples.count == 3 && abs(restored.distance-15)<0.01)
        try log.clear()
        let cleared = try log.read()
        precondition(cleared.samples.isEmpty && cleared.marks.isEmpty)

        let grid = GroundGrid(origin:point,range:100,side:3,heights:[0,0,0,25,25,25,50,50,50],source:.ion,credits:"")
        precondition(grid.height(.zero) == 25 && grid.height(SIMD2(0,70)) == 37.5)
        precondition(grid.height(SIMD2(0,300)) == nil && grid.interval == 5)
        precondition(!grid.major.isEmpty && !grid.minor.isEmpty)
        precondition(grid.labels.first?.level == 25 && abs(grid.labels.first!.a.y) < 0.0001)

        // Four vertices with heights rising from south to north. The shared edge
        // exercises high-water-mark indices and negative zigzag deltas.
        var tile = Data(repeating:0,count:24)
        func write<T:FixedWidthInteger>(_ number:T) {
            withUnsafeBytes(of:number.littleEndian) { tile.append(contentsOf:$0) }
        }
        write(Float(100).bitPattern)
        write(Float(300).bitPattern)
        tile.append(Data(repeating:0,count:56))
        write(UInt32(4))
        for n: UInt16 in [0,65534,65533,65534, 0,0,65534,0, 0,0,65534,0] { write(n) }
        write(UInt32(2))
        for n: UInt16 in [0,0,0,2,0,2] { write(n) }
        let samples: [TerrainTile.Sample] = [.init(index:0,uv:SIMD2(0.2,0.25)),.init(index:1,uv:SIMD2(0.9,0.75))]
        let h = try TerrainTile.mesh(tile,at:samples).sorted { $0.0 < $1.0 }
        precondition(h.count == 2 && h[0].1 == 150 && h[1].1 == 250)
        for cut in [0,24,91,120,tile.count-1] {
            precondition((try? TerrainTile.mesh(tile.prefix(cut),at:samples)) == nil)
        }
        print("PASS bearings, wrap, datum, fix quality, trail gaps, marks, persistence, contours and Cesium mesh")
        if CommandLine.arguments.contains("--online") {
            let mountain = try await TerrainService.load(center:.init(lat:29.525,lon:103.336),range:2000,source:.publicDEM)
            precondition((2900...3150).contains(mountain.height(.zero) ?? 0))
            precondition(mountain.heights.min()! < 1600 && mountain.labels.count > 10)
            print("PASS real Mount Emei DEM, elevation and contour ranges")
        }
    }
}
