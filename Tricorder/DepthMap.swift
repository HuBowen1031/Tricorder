import Foundation
import CoreGraphics
import simd

// Points in the UI are normalized to the unrotated depth image. The depth
// itself measures distance from the camera plane, not distance along a ray.
struct DepthMap {
    struct Hit {
        let position: SIMD3<Double>
        let highConfidence: Bool
        var range: Double { simd_length(position) }
        func distance(to other: Hit) -> Double { simd_distance(position, other.position) }
    }

    let width: Int
    let height: Int
    let depth: [Float]
    let confidence: [UInt8]
    let focal: SIMD2<Double>
    let principal: SIMD2<Double>
    let hasReturns: Bool
    let image: CGImage
    let opticalCenter: SIMD2<Double>
    let inverseDistortion: [Float]

    init?(width: Int, height: Int, depth: [Float], confidence: [UInt8],
          focal: SIMD2<Double>, principal: SIMD2<Double>,
          opticalCenter: SIMD2<Double>? = nil, inverseDistortion: [Float] = []) {
        guard width > 0, height > 0, width * height == depth.count, depth.count == confidence.count,
              focal.x > 0, focal.y > 0, focal.x.isFinite, focal.y.isFinite,
              principal.x.isFinite, principal.y.isFinite else { return nil }
        self.width = width
        self.height = height
        self.depth = depth
        self.confidence = confidence
        self.focal = focal
        self.principal = principal
        self.opticalCenter = opticalCenter ?? principal
        self.inverseDistortion = inverseDistortion

        // Little-endian BGRA, one lookup per pixel. No RGB camera data is used.
        var pixels = [UInt32](repeating: 0xff090917, count: depth.count)
        var valid = 0
        let colors = Self.palette
        for i in depth.indices {
            let z = depth[i]
            guard z.isFinite, z > 0, confidence[i] > 0 else { continue }
            valid += 1
            let color = colors[Int(min(z, 5) * 100)]
            pixels[i] = confidence[i] == 2 ? color : 0xff000000 | ((color & 0x00fefefe) >> 1)
        }
        let data = pixels.withUnsafeBytes { Data($0) }
        guard let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: [.byteOrder32Little, CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue)],
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { return nil }
        self.hasReturns = valid >= 6
        self.image = image
    }

    static let ramp: [SIMD3<Double>] = [
        .init(255, 235, 163), .init(255, 155, 83), .init(245, 103, 110),
        .init(187, 132, 229), .init(116, 127, 244), .init(57, 61, 150), .init(28, 29, 73)
    ]
    static let palette: [UInt32] = (0...500).map { cm in
        let t = Double(cm) / 500 * Double(ramp.count - 1)
        let i = min(Int(t), ramp.count - 2)
        let rgb = ramp[i] + (ramp[i + 1] - ramp[i]) * (t - Double(i))
        return 0xff000000 | UInt32(rgb.x) << 16 | UInt32(rgb.y) << 8 | UInt32(rgb.z)
    }

    func hit(at point: CGPoint) -> Hit? {
        guard (0...1).contains(point.x), (0...1).contains(point.y) else { return nil }
        let x = min(width - 1, Int(point.x * Double(width)))
        let y = min(height - 1, Int(point.y * Double(height)))
        let index = y * width + x
        let center = depth[index]
        guard confidence[index] > 0, center.isFinite, center > 0 else { return nil }
        // Median of nearby samples on the same surface. Do not bridge holes
        // or report the wall behind a poorly resolved foreground object.
        var samples = [Float]()
        var strong = 0
        for row in max(0, y - 2)...min(height - 1, y + 2) {
            for col in max(0, x - 2)...min(width - 1, x + 2) {
                let i = row * width + col
                let z = depth[i]
                guard confidence[i] > 0, z.isFinite, z > 0,
                      abs(z - center) <= max(0.04, center * 0.04) else { continue }
                samples.append(z)
                if confidence[i] == 2 { strong += 1 }
            }
        }
        guard samples.count >= 6 else { return nil }
        let z = Double(samples.sorted()[samples.count / 2])
        return Hit(position: position(x: x, y: y, z: z),
                   highConfidence: confidence[index] == 2 && strong >= 12)
    }

    // Both views use the same lens correction and camera coordinates in metres.
    func position(x: Int, y: Int, z: Double) -> SIMD3<Double> {
        var uv = SIMD2(Double(x), Double(y))
        // The map is aligned to the distorted camera image. Invert its radial
        // distortion at the selected pixel before projecting into camera space.
        if inverseDistortion.count >= 2 {
            let delta = uv - opticalCenter
            let corner = simd_max(opticalCenter, SIMD2(Double(width), Double(height)) - opticalCenter)
            let radius = min(1, simd_length(delta) / simd_length(corner))
            let t = radius * Double(inverseDistortion.count - 1)
            let index = min(Int(t), inverseDistortion.count - 2)
            let factor = simd_mix(Double(inverseDistortion[index]), Double(inverseDistortion[index + 1]), t - Double(index))
            uv += delta * factor
        }
        let xy = (uv - principal) / focal * z
        return SIMD3(xy.x, xy.y, z)
    }

    // A generated, static depth scene for a Mac or a layout preview only.
    static func example() -> DepthMap {
        let w = 256, h = 192
        var values = [Float]()
        for y in 0..<h {
            for x in 0..<w {
                let u = Float(x - w / 2) / 210
                let v = Float(y - h / 2) / 210
                var z = min(4.5, 1.35 / max(v, 0.01), 1.8 / max(0.01, abs(u)))
                if abs(u + 0.23) < 0.15 && abs(v - 0.13) < 0.23 { z = 2.5 + u }
                if abs(u - 0.16) < 0.19 && abs(v - 0.27) < 0.22 { z = 1.9 - 0.7 * u }
                let d = u * u + (v + 0.09) * (v + 0.09)
                if d < 0.0225 { z = 1.35 - 2 * sqrt(0.0225 - d) }
                values.append(z)
            }
        }
        return DepthMap(width: w, height: h, depth: values, confidence: Array(repeating: 2, count: values.count),
                        focal: SIMD2(210, 210), principal: SIMD2(127.5, 95.5))!
    }
}

// Rotation of the rear camera's native landscape image into interface space.
enum DepthRotation: Int, CaseIterable {
    case upright, clockwise, inverted, counterclockwise
    var swapsAxes: Bool { rawValue % 2 == 1 }

    func display(_ p: CGPoint) -> CGPoint {
        switch self {
        case .upright: p
        case .clockwise: CGPoint(x: 1 - p.y, y: p.x)
        case .inverted: CGPoint(x: 1 - p.x, y: 1 - p.y)
        case .counterclockwise: CGPoint(x: p.y, y: 1 - p.x)
        }
    }

    func sensor(_ p: CGPoint) -> CGPoint {
        switch self {
        case .clockwise: DepthRotation.counterclockwise.display(p)
        case .counterclockwise: DepthRotation.clockwise.display(p)
        default: display(p)
        }
    }
}
