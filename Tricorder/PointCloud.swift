import Foundation
import CoreGraphics
import simd

// A single calibrated frame. Positions stay in camera space as the view orbits.
struct PointCloud {
    struct Vertex {
        let position: SIMD3<Float>
        let color: UInt32
    }

    let points: [Vertex]
    let focal, principal, resolution: SIMD2<Float>
    let center: SIMD3<Float>
    let halfSize: SIMD3<Float>

    var orbitDepth: Float { max(0.01, (center.z + halfSize.z) * 0.5) }

    init?(_ map: DepthMap) {
        guard map.hasReturns else { return nil }
        var list: [Vertex] = []
        list.reserveCapacity(map.depth.count)
        var low = SIMD3<Float>(repeating: .infinity)
        var high = -low
        let palette = DepthMap.palette
        for row in 0..<map.height {
            if Task.isCancelled { return nil }
            for col in 0..<map.width {
                let i = row * map.width + col
                let z = map.depth[i]
                guard map.confidence[i] > 0, z.isFinite, z > 0 else { continue }
                let p = SIMD3<Float>(map.position(x: col, y: row, z: Double(z)))
                guard p.x.isFinite, p.y.isFinite else { continue }
                low = simd_min(low, p)
                high = simd_max(high, p)
                list.append(Vertex(position: p, color: palette[Int(min(5, z) * 100)]))
            }
        }
        guard list.count >= 6 else { return nil }
        focal = SIMD2<Float>(map.focal)
        principal = SIMD2<Float>(map.principal)
        resolution = SIMD2(Float(map.width), Float(map.height))
        points = list
        center = (high + low) * 0.5
        halfSize = (high - low) * 0.5
    }
}

struct CloudPose: Equatable {
    static let zoomRange: ClosedRange<Float> = 0.35...8
    var yaw: Float = 0
    var pitch: Float = 0
    var zoom: Float = 1
    // Keep the orbit stable as foreground and background distances change.
    var pivot: Float? = nil

    func adjusted(dx: CGFloat = 0, dy: CGFloat = 0, magnification: CGFloat = 1) -> Self {
        var value = self
        value.yaw = (yaw - Float(dx) * 0.012).truncatingRemainder(dividingBy: 2 * .pi)
        value.pitch = max(-1.55, min(1.55, pitch + Float(dy) * 0.012))
        value.zoom = max(Self.zoomRange.lowerBound, min(Self.zoomRange.upperBound, zoom * Float(magnification)))
        return value
    }
}

// The reset pose looks out from the LiDAR origin. Orbit around the optical
// axis at mid-range, pulling back to keep the capture position in view.
struct CloudProjection {
    let right, down, forward: SIMD3<Float>
    let eye: SIMD3<Float>
    let focal: SIMD2<Float>
    let principal: SIMD2<Float>
    let size: CGSize
    let scale: Float

    init(_ cloud: PointCloud, rotation: DepthRotation, pose: CloudPose, size: CGSize) {
        self.size = size
        let x = SIMD3<Float>(1,0,0), y = SIMD3<Float>(0,1,0), z = SIMD3<Float>(0,0,1)
        let axes: (SIMD3<Float>, SIMD3<Float>)
        switch rotation {
        case .upright: axes = (x, y)
        case .clockwise: axes = (-y, x)
        case .inverted: axes = (-x, -y)
        case .counterclockwise: axes = (y, -x)
        }
        right = axes.0 * cos(pose.yaw) + z * sin(pose.yaw)
        let far = z * cos(pose.yaw) - axes.0 * sin(pose.yaw)
        down = axes.1 * cos(pose.pitch) - far * sin(pose.pitch)
        forward = far * cos(pose.pitch) + axes.1 * sin(pose.pitch)

        let viewport = SIMD2(Float(size.width), Float(size.height))
        let pixels = rotation.swapsAxes ? SIMD2(cloud.resolution.y, cloud.resolution.x) : cloud.resolution
        let fit = min(viewport.x / pixels.x, viewport.y / pixels.y)
        let lens = rotation.swapsAxes ? SIMD2(cloud.focal.y, cloud.focal.x) : cloud.focal
        let offset = SIMD3<Float>(cloud.principal + 0.5 - cloud.resolution * 0.5, 0)
        principal = viewport * 0.5 + SIMD2(simd_dot(axes.0, offset), simd_dot(axes.1, offset)) * fit
        focal = lens * (fit * pose.zoom)

        let pivot = pose.pivot ?? cloud.orbitDepth
        let turn = simd_length(forward - z)
        let pullBack = 2.4 * max(lens.x / pixels.x, lens.y / pixels.y) * sqrt(turn)
        let radius = pivot * (1 + pullBack)
        eye = z * pivot - forward * radius
        scale = focal.x / radius
    }

    func screen(_ point: SIMD3<Float>) -> CGPoint? {
        let p = point - eye
        let z = simd_dot(forward, p)
        guard z > 0.0001 else { return nil }
        let uv = principal + focal * SIMD2(simd_dot(right, p), simd_dot(down, p)) / z
        return CGPoint(x: CGFloat(uv.x), y: CGFloat(uv.y))
    }

    var phone: CGPoint {
        // At the camera itself there is no perspective divide. Use the
        // optical centre until the viewpoint moves away from the origin.
        screen(.zero) ?? CGPoint(x: CGFloat(principal.x), y: CGFloat(principal.y))
    }

    // Rasterize only when the pose or viewport changes. A depth buffer keeps
    // the closest visible dot at each pixel regardless of sample order.
    func render(_ cloud: PointCloud) -> CGImage? {
        guard size.width > 1, size.height > 1 else { return nil }
        let density = min(2, 1280 / max(size.width, size.height))
        let width = Int(size.width * density), height = Int(size.height * density)
        guard width > 1, height > 1 else { return nil }
        let dx = right * (focal.x * Float(density)), dy = down * (focal.y * Float(density))
        let mid = principal * Float(density)
        let count = width * height
        var pixels = Data(count: count * 4)
        var depth = [Float](repeating: .infinity, count: count)
        let large = min(width, height) >= 390
        pixels.withUnsafeMutableBytes { raw in
            let colors = raw.bindMemory(to: UInt32.self)
            depth.withUnsafeMutableBufferPointer { nearest in
                for vertex in cloud.points {
                    let p = vertex.position - eye
                    let z = simd_dot(forward, p)
                    guard z > 0.0001 else { continue }
                    let x = simd_dot(dx, p) / z + mid.x
                    let y = simd_dot(dy, p) / z + mid.y
                    guard x >= 0, y >= 0, x < Float(width - 1), y < Float(height - 1) else { continue }
                    let index = Int(y) * width + Int(x)
                    if z < nearest[index] {
                        nearest[index] = z
                        colors[index] = vertex.color
                    }
                    if large {
                        if z < nearest[index + 1] {
                            nearest[index + 1] = z
                            colors[index + 1] = vertex.color
                        }
                        if z < nearest[index + width] {
                            nearest[index + width] = z
                            colors[index + width] = vertex.color
                        }
                        if z < nearest[index + width + 1] {
                            nearest[index + width + 1] = z
                            colors[index + width + 1] = vertex.color
                        }
                    }
                }
            }
        }
        guard let provider = CGDataProvider(data: pixels as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: [.byteOrder32Little, CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)],
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
