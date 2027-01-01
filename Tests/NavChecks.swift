import Foundation

@main
struct NavChecks {
    static func main() async throws {
        try hiking()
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

    static func hiking() throws {
        var sky = SkyHorizon()
        let raised = SIMD3<Double>(0, -sin(65 * GeoPoint.rad), -cos(65 * GeoPoint.rad))
        for _ in 0..<6 { sky.update(SIMD3(0,0,-1)) }
        for _ in 0..<9 { sky.update(raised) }
        precondition(sky.settling)
        sky.update(raised)
        precondition(!sky.settling && abs(sky.angles!.pitch) < 0.001)
        for _ in 0..<40 { sky.update(SIMD3(0,-sin(75 * GeoPoint.rad),-cos(75 * GeoPoint.rad))) }
        precondition(abs(sky.angles!.pitch - 10) < 0.001)
        sky.toggleZero()
        precondition(abs(sky.angles!.pitch) < 0.001)
        sky.toggleZero()
        precondition(sky.settling)
        sky.automatic = false
        sky.update(raised)
        precondition(abs(sky.angles!.pitch - 65) < 0.001)
        print("PASS raised phone auto-zero, movement rejection, no drift and flat reference")

        let time = Date()
        let start = GeoPoint(lat: 34, lon: 179.9998)
        func fix(_ x: Double, _ y: Double, _ t: Double = 0, accuracy: Double = 4) -> NavFix {
            NavFix(point: start.offset(east: x, north: y), date: time.addingTimeInterval(t), accuracy: accuracy)
        }
        func route(_ coords: [(Double,Double)]) -> Trail {
            var trail = Trail()
            for (i, xy) in coords.enumerated() { trail.append(fix(xy.0, xy.1, Double(i))) }
            return trail
        }
        let a = fix(0,0), b = fix(100,0,1)
        var m = b
        m.mark = 1
        var resume = fix(100,100,2)
        resume.newSegment = true
        let c = fix(100,200,3)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let old = TrailLog(file:root.appendingPathComponent("current.jsonl"))
        for item in [a,b,m,resume,c] { try old.add(item) }
        let bytes = try Data(contentsOf: old.file)
        var store = HikeArchive(folder:root)
        let original = try store.load()
        let first = store.selected!.id
        let preserved = try Data(contentsOf: old.file)
        precondition(preserved == bytes && original.samples == [a,b,resume,c] && original.marks == [m])
        precondition(abs(original.distance - 200) < 0.01 && original.samples[2].newSegment)
        let secondLoad = try store.load()
        precondition(original == secondLoad && store.hikes.count == 1 && store.selected?.id == first)
        try store.update(original, name: "  Ridge  ", finished: true)
        try store.renameMark(1, to: "  Water  ")
        do { try store.append(c); preconditionFailure("Finished hike accepted data") } catch {}
        try store.create("Lake")
        let second = store.selected!.id
        precondition(store.selected?.markTitle(1) == "M1")
        try store.append(a)
        try store.append(b)
        // Simulate termination before the index is refreshed.
        var afterRestart = HikeArchive(folder:root)
        let lake = try afterRestart.load()
        precondition(lake.samples == [a,b] && afterRestart.selected?.points == 2 && afterRestart.hikes.count == 2)
        try afterRestart.deleteSelected()
        let ridge = try afterRestart.open(first)
        precondition(first != second && ridge == original && afterRestart.selected?.name == "Ridge")
        precondition(afterRestart.selected?.markTitle(1) == "M1 · Water")
        try afterRestart.renameMark(1, to: "")
        precondition(afterRestart.selected?.markTitle(1) == "M1")
        try afterRestart.update(ridge, finished:false)
        try afterRestart.append(fix(100,220,4))
        var broken = try Data(contentsOf: old.file)
        broken.append(Data("\n{incomplete".utf8))
        try broken.write(to:old.file)
        try afterRestart.append(fix(100,300,5))
        let recovered = try afterRestart.load()
        precondition(recovered.unreadableRows == 1 && recovered.samples.last!.newSegment)
        precondition(abs(recovered.distance - 220) < 0.01)
        try afterRestart.deleteSelected()
        _ = try afterRestart.load()
        precondition(afterRestart.hikes.isEmpty && !FileManager.default.fileExists(atPath: old.file.path))
        print("PASS legacy adoption, marks, relaunch, rename, finish, reopen, isolation, incomplete rows and deletion")

        // Two isolated fixes give no path, but all saved marks remain usable.
        try afterRestart.create("Saved hike")
        for item in [a, resume] { try afterRestart.append(item) }
        for number in 1...3 {
            var point = fix(Double(number) * 20, 0)
            point.mark = number
            try afterRestart.append(point)
        }
        let isolated = try afterRestart.load()
        try afterRestart.update(isolated, finished: true)
        try afterRestart.update(isolated, name: "  山路  ")
        try afterRestart.renameMark(2, to: "  溪边  ")
        var reopened = HikeArchive(folder: root)
        let saved = try reopened.load()
        precondition(saved == isolated && saved.distance == 0 && saved.marks.count == 3)
        precondition(TrailLeg.split(saved).allSatisfy { $0.length == 0 })
        precondition(reopened.selected?.finished == true && reopened.selected?.name == "山路")
        precondition(reopened.selected?.markTitle(2) == "M2 · 溪边" && reopened.selected?.markTitle(3) == "M3")
        print("PASS finished zero-distance hike and mark names survive relaunch")

        var hills = Trail()
        for (i, h) in [100.0, 102, 110, 103, 200, 210, 230, 250, 248].enumerated() {
            var sample = fix(Double(i) * 5, 0, Double(i) * 10 + (i >= 4 ? 300 : 0))
            sample.newSegment = i == 4
            sample.altitude = h
            sample.verticalAccuracy = i == 6 ? 50 : 4
            hills.append(sample)
        }
        precondition(hills.stats.hasElevation && hills.stats.ascent == 20 && hills.stats.descent == 7)
        precondition(hills.stats.seconds == 70 && !original.stats.hasElevation)
        print("PASS named marks, paused time, GPS altitude noise, missing elevation and segment boundaries")

        var stopped = Trail()
        stopped.append(a)
        let afterRest = stopped.next(fix(6,0,200), starting:false, previousFix:fix(1,0,199))
        precondition(afterRest?.newSegment == false)
        precondition(stopped.next(fix(1,0,200), starting:false)?.newSegment == true)
        precondition(stopped.next(fix(90,0,2), starting:false)?.newSegment == true)
        let legs = TrailLeg.split(original)
        precondition(legs.count == 2 && legs[1].points.startIndex == 2)
        var back = Retrace(leg:legs[1])
        back.update(fix(102,180),now:time)
        precondition(back.state == .following && abs(back.match!.remaining - 80) < 0.01)
        precondition(abs(back.match!.offset - 2) < 0.01)
        precondition(back.nextPoint!.vector(to:fix(100,168).point).meters < 0.01)
        back.update(fix(100,150),now:time.addingTimeInterval(20))
        precondition(back.state == .waiting && back.nextPoint == nil)
        back.update(fix(100,150,accuracy:30),now:time)
        precondition(back.state == .waiting && back.nextPoint == nil)
        back.update(fix(150,160),now:time)
        precondition(back.state == .offTrail && back.nextPoint == nil)
        back.update(fix(100,101,60),now:time.addingTimeInterval(60))
        precondition(back.state == .gap && back.nextPoint == nil)

        let corner = route([(0,0),(100,0),(100,100)])
        var turn = Retrace(leg:TrailLeg.split(corner)[0])
        turn.update(fix(100,80), now:time)
        precondition(abs(turn.match!.remaining - 180) < 0.01)
        turn.update(fix(0,1,110), now:time.addingTimeInterval(110))
        precondition(turn.state == .choose && turn.nextPoint == nil)
        turn.choose(turn.choices[0])
        turn.update(fix(0,1,110), now:time.addingTimeInterval(110))
        precondition(turn.state == .arrived && turn.nextPoint == nil)
        let crossing = route([(-50,0),(50,0),(0,-50),(0,50)])
        var cross = Retrace(leg:TrailLeg.split(crossing)[0])
        cross.update(fix(0,0), now:time)
        precondition(cross.state == .choose && cross.choices.count == 2 && cross.nextPoint == nil)
        cross.choose(cross.choices.last!)
        cross.update(fix(0,0), now:time)
        precondition(cross.state == .following && cross.nextPoint!.relative(to:start).y < -11)
        cross.update(fix(2,-3,2),now:time.addingTimeInterval(2))
        precondition(cross.state == .following && cross.match!.remaining > 200)
        let loop = route([(0,0),(50,0),(50,50),(0,50),(0,0)])
        var ring = Retrace(leg:TrailLeg.split(loop)[0])
        ring.update(fix(0,0),now:time)
        precondition(ring.state == .choose)
        ring.choose(ring.choices.last!)
        ring.update(fix(0,0),now:time)
        precondition(ring.state == .following && ring.match!.remaining > 199)
        let doubled = route([(0,0),(50,0),(100,0),(50,0),(0,0)])
        var reverse = Retrace(leg:TrailLeg.split(doubled)[0])
        reverse.update(fix(48,1),now:time)
        precondition(reverse.state == .choose && reverse.choices.count == 2)
        print("PASS projected distance, dateline, off trail, stale fixes, gaps, turns, crossings, loops and out-and-back ambiguity")
    }
}
