import AppKit
import SwiftUI

// Render synthetic scans without starting a camera or opening a photo library.
@main
struct DepthPhotoChecks {
    @MainActor static func main() {
        let map = DepthMap.example()
        let cloud = PointCloud(map)!
        let front = CloudPose(pivot: cloud.orbitDepth)
        for rotation in DepthRotation.allCases {
            let size = rotation.swapsAxes ? CGSize(width: 240, height: 320) : CGSize(width: 320, height: 240)
            let plot = DepthMapPlot(map: map, rotation: rotation, marks: [CGPoint(x: 0.28, y: 0.52)], frozen: false)
            precondition(DepthPhoto.render(plot, size: .zero, scale: 1) == nil)

            @MainActor func snapshot<V: View>(_ view: V) -> Data {
                let image = DepthPhoto.render(view, size: size, scale: 2)!
                precondition(image.width == Int(size.width * 2) && image.height == Int(size.height * 2))
                return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
            }

            let depth = snapshot(plot)
            let views = [front, front.adjusted(magnification: 2), front.adjusted(dx: 53, dy: 33)].map { pose in
                snapshot(PointCloudView(cloud: cloud, rotation: rotation, marks: [],
                                        pose: .constant(pose), asynchronous: false))
            }
            precondition(Set(views + [depth]).count == 4)
        }
        print("PASS LiDAR viewport dimensions, orientation, zoom and orbit exports")
    }
}
