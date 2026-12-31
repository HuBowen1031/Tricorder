import Foundation

@main
struct DepthChecks {
    @MainActor static func main() {
        let center = CGPoint(x: 0.5, y: 0.5)
        let right = CGPoint(x: 0.75, y: 0.5)
        func plane(_ z: Float = 2, _ confidence: UInt8 = 2) -> DepthMap {
            var depth = [Float](repeating: 2, count: 121)
            var levels = [UInt8](repeating: 2, count: 121)
            depth[60] = z
            levels[60] = confidence
            return DepthMap(width: 11, height: 11, depth: depth, confidence: levels,
                            focal: SIMD2(10, 10), principal: SIMD2(5, 5))!
        }
        let map = plane()
        precondition(map.hasReturns)
        let blank = DepthMap(width: 11, height: 11, depth: Array(repeating: .nan, count: 121),
                             confidence: map.confidence, focal: map.focal, principal: map.principal)!
        precondition(!blank.hasReturns && blank.hit(at: center) == nil)
        let corrected = DepthMap(width: 11, height: 11, depth: map.depth, confidence: map.confidence,
                                 focal: map.focal, principal: map.principal, inverseDistortion: [0.1, 0.1])!
        precondition(abs(corrected.hit(at: right)!.position.x - 0.66) < 1e-7)
        let a = map.hit(at: center)!
        let b = map.hit(at: right)!
        precondition(a.highConfidence && a.range == 2)
        precondition(abs(a.distance(to: b) - 0.6) < 1e-8)
        precondition(abs(b.range - hypot(2, 0.6)) < 1e-8)
        precondition(plane(2.01, 1).hit(at: center)?.highConfidence == false)
        precondition(plane(2.01).hit(at: center)?.range == 2)
        precondition(plane(2, 0).hit(at: center) == nil)
        for value: Float in [.nan, .infinity, -1, 0, 1] {
            precondition(plane(value).hit(at: center) == nil)
        }
        for rotation in DepthRotation.allCases {
            for p in [CGPoint.zero, right, CGPoint(x: 1, y: 1), CGPoint(x: 0.25, y: 0.75)] {
                precondition(rotation.sensor(rotation.display(p)) == p)
            }
        }
        precondition(PointCloud(blank) == nil)
        let cloud = PointCloud(map)!
        precondition(cloud.points.count == 121)
        precondition(PointCloud(plane(.nan))!.points.count == 120)
        precondition(PointCloud(plane(2, 0))!.points.count == 120)
        precondition(PointCloud(corrected)!.points[63].position.x == Float(corrected.hit(at: right)!.position.x))
        precondition(cloud.points[60].position == SIMD3(0, 0, 2))
        precondition(cloud.points[63].position == SIMD3(0.6, 0, 2))
        let size = CGSize(width: 300, height: 400)
        let front = CloudPose()
        let orbit = front.adjusted(dx: 50, dy: 30, magnification: 2)
        precondition(front.adjusted(magnification: 100).zoom == 8)
        precondition(front.adjusted(magnification: 0).zoom == 0.35)
        for (rotation, direction) in zip(DepthRotation.allCases, [CGPoint(x: 1,y: 0), CGPoint(x: 0,y: 1),
                                                                  CGPoint(x: -1,y: 0), CGPoint(x: 0,y: -1)]) {
            let base = CloudProjection(cloud, rotation: rotation, pose: front, size: size)
            let moved = CloudProjection(cloud, rotation: rotation, pose: orbit, size: size)
            precondition(base.screen(cloud.center) == CGPoint(x: 150, y: 200))
            precondition(base.eye == .zero && base.phone == CGPoint(x: 150, y: 200))
            precondition(base.screen(SIMD3(0,0,-1)) == nil)
            let r = base.screen(cloud.points[63].position)!
            let farther = base.screen(cloud.points[63].position * 2)!
            precondition(abs(farther.x - r.x) < 0.001 && abs(farther.y - r.y) < 0.001)
            precondition(moved.eye != .zero && moved.phone == moved.screen(.zero))
            precondition(moved.phone != base.phone)
            let zoomed = CloudProjection(cloud, rotation: rotation, pose: front.adjusted(magnification: 2), size: size)
            precondition(abs(r.x - 150 - direction.x * CGFloat(300.0 / 11.0) * 3) < 0.001)
            precondition(abs(r.y - 200 - direction.y * CGFloat(300.0 / 11.0) * 3) < 0.001)
            precondition(zoomed.scale == base.scale * 2 && moved.screen(cloud.points[63].position) != r)
            precondition(base.render(cloud)!.width == 600 && moved.render(cloud)!.height == 800)
        }

        // Off-centre calibration and a non-square lens must reproduce the
        // source pixel centres independently of the measured depth.
        let sample = DepthMap(width: 11, height: 11, depth: map.depth, confidence: map.confidence,
                              focal: SIMD2(12, 13), principal: SIMD2(5.3, 4.7))!
        let calibrated = PointCloud(sample)!
        for rotation in DepthRotation.allCases {
            let view = CloudProjection(calibrated, rotation: rotation, pose: CloudPose(), size: size)
            for (i, vertex) in calibrated.points.enumerated() {
                let uv = CGPoint(x: (Double(i % 11) + 0.5) / 11, y: (Double(i / 11) + 0.5) / 11)
                let target = rotation.display(uv)
                let actual = view.screen(vertex.position)!
                precondition(abs(actual.x - target.x * 300) < 0.001)
                precondition(abs(actual.y - target.y * 300 - 50) < 0.001)
            }
        }
        let deeper = DepthMap(width: 11, height: 11, depth: Array(repeating: 4, count: 121),
                              confidence: map.confidence, focal: map.focal, principal: map.principal)!
        let farCloud = PointCloud(deeper)!
        let locked = CloudPose(pivot: cloud.orbitDepth).adjusted(dx: 50, dy: 30, magnification: 2)
        let view = CloudProjection(cloud, rotation: .upright, pose: locked, size: size)
        let next = CloudProjection(farCloud, rotation: .upright, pose: locked, size: size)
        precondition(view.eye == next.eye && view.phone == next.phone && view.scale == next.scale)

        let scanner = DepthScanner(preview: true)
        scanner.setActive(true)
        scanner.switchView()
        precondition(scanner.frozen && scanner.cloud?.points.count == 256 * 192)
        scanner.toggleFreeze()
        precondition(!scanner.frozen && scanner.showingCloud && scanner.cloud != nil)
        scanner.accept(map, cloud: cloud)
        precondition(scanner.map?.image === map.image && scanner.cloud?.points.count == 121)
        scanner.accept(blank, cloud: nil)
        precondition(scanner.showingCloud && scanner.cloud == nil && scanner.map?.image === blank.image)
        scanner.accept(deeper, cloud: farCloud)
        precondition(scanner.cloud?.center.z == 4)
        scanner.toggleFreeze()
        scanner.accept(map, cloud: cloud)
        precondition(scanner.frozen && scanner.cloud?.center.z == 4 && scanner.map?.image === deeper.image)
        scanner.toggleFreeze()
        scanner.switchView()
        scanner.accept(map, cloud: cloud)
        precondition(!scanner.showingCloud && !scanner.frozen && scanner.cloud == nil && scanner.map?.image === map.image)
        scanner.setActive(false)
        scanner.accept(deeper, cloud: nil)
        precondition(scanner.map?.image === map.image)
        scanner.setActive(true)
        scanner.target(right)
        precondition(scanner.marks == [right])
        scanner.toggleFreeze()
        precondition(scanner.frozen && scanner.marks.isEmpty)
        scanner.target(center)
        scanner.target(right)
        precondition(scanner.first!.distance(to: scanner.second!) > 0)
        let heldImage = scanner.map!.image
        scanner.switchView()
        precondition(scanner.cloud != nil && scanner.frozen && scanner.marks == [center, right])
        scanner.switchView()
        precondition(scanner.cloud == nil && scanner.frozen && scanner.map!.image === heldImage)
        precondition(scanner.marks == [center, right])
        scanner.target(CGPoint(x: -1, y: 1))
        precondition(scanner.hint != nil && scanner.marks == [center, right])
        scanner.target(right)
        precondition(scanner.marks == [right] && scanner.hint == nil)
        scanner.clear()
        scanner.toggleFreeze()
        precondition(!scanner.frozen && scanner.marks.isEmpty)

        scanner.toggleFreeze()
        scanner.target(center)
        scanner.target(right)
        scanner.switchView()
        scanner.toggleFreeze()
        precondition(scanner.marks.isEmpty && scanner.showingCloud && !scanner.frozen)
        scanner.accept(blank, cloud: nil)
        scanner.switchView()
        precondition(!scanner.showingCloud && !scanner.frozen && scanner.map?.image === blank.image)
        scanner.accept(map, cloud: nil)
        precondition(scanner.first?.range == 2 && scanner.cloud == nil)
        // A hardware view change keeps the camera live, even across a blank frame.
        scanner.target(right)
        scanner.selectLiveView(cloud: true)
        precondition(!scanner.frozen && scanner.showingCloud && scanner.marks.isEmpty)
        precondition(scanner.cloud?.points.count == 121 && scanner.pose.pivot == cloud.orbitDepth)
        scanner.pose = scanner.pose.adjusted(dx: 32, dy: 23)
        let rotated = scanner.pose
        scanner.zoomLiveCloud(to: 2.5)
        precondition(scanner.pose.zoom == 2.5 && scanner.pose.yaw == rotated.yaw && scanner.pose.pitch == rotated.pitch)
        scanner.zoomLiveCloud(to: .nan)
        precondition(scanner.pose.zoom == 2.5)
        scanner.zoomLiveCloud(to: 20)
        precondition(scanner.pose.zoom == 8)
        scanner.toggleFreeze()
        scanner.selectLiveView(cloud: false)
        scanner.zoomLiveCloud(to: 2)
        precondition(scanner.frozen && scanner.showingCloud && scanner.pose.zoom == 8)
        scanner.toggleFreeze()
        scanner.selectLiveView(cloud: false)
        scanner.zoomLiveCloud(to: 4)
        precondition(!scanner.showingCloud && !scanner.frozen && scanner.cloud == nil && scanner.pose == CloudPose())
        scanner.accept(blank, cloud: nil)
        scanner.selectLiveView(cloud: true)
        scanner.accept(deeper, cloud: farCloud)
        precondition(scanner.showingCloud && scanner.pose.pivot == farCloud.orbitDepth)
        scanner.setActive(false)
        scanner.selectLiveView(cloud: false)
        precondition(scanner.showingCloud)
        print("Depth, hardware controls, live cloud, freeze, projection, rotation, measurement and view switching checks passed")
    }
}
