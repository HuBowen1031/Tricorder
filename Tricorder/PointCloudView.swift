import SwiftUI
import simd

struct PointCloudView: View {
    let cloud: PointCloud
    let rotation: DepthRotation
    let marks: [DepthMap.Hit]
    @Binding var pose: CloudPose
    var asynchronous = true
    var onPoseChange: (CloudPose) -> Void = { _ in }
    @GestureState private var drag = CGSize.zero
    @GestureState private var pinch: CGFloat = 1

    var body: some View {
        let current = pose.adjusted(dx: drag.width, dy: drag.height, magnification: pinch)
        Canvas(rendersAsynchronously: asynchronous) { context, size in
            guard size.width > 1, size.height > 1 else { return }
            let projection = CloudProjection(cloud, rotation: rotation, pose: current, size: size)
            if projection.eye != .zero { grid(&context, projection) }
            if let image = projection.render(cloud) {
                context.draw(Image(decorative: image, scale: 1), in: CGRect(origin: .zero, size: size))
            }
            drawMarks(&context, projection)
            guides(&context, projection)
            let dot = Path(ellipseIn: CGRect(x: projection.phone.x - 4, y: projection.phone.y - 4, width: 8, height: 8))
            context.fill(dot, with: .color(.white))
            context.stroke(dot, with: .color(.black), lineWidth: 1.5)
        }
        .background(Color(red: 0.026, green: 0.024, blue: 0.074))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.lilac.opacity(0.65), lineWidth: 1))
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 3)
            .updating($drag) { value, state, _ in state = value.translation }
            .onEnded { value in
                pose = pose.adjusted(dx: value.translation.width, dy: value.translation.height)
            })
        .simultaneousGesture(MagnifyGesture()
            .updating($pinch) { value, state, _ in state = value.magnification }
            .onEnded { value in pose = pose.adjusted(magnification: value.magnification) })
        .onChange(of: current, initial: true) { _, value in onPoseChange(value) }
        .accessibilityElement()
        .accessibilityLabel("Point cloud, \(cloud.points.count) points")
        .accessibilityAdjustableAction { direction in
            pose = pose.adjusted(magnification: direction == .increment ? 1.25 : 0.8)
        }
        .accessibilityAction(named: "Rotate left") { pose = pose.adjusted(dx: -32) }
        .accessibilityAction(named: "Rotate right") { pose = pose.adjusted(dx: 32) }
    }

    // A reference plane at the lower bound of the scan, in camera axes.
    private func grid(_ ctx: inout GraphicsContext, _ p: CloudProjection) {
        let u: SIMD3<Float>, v: SIMD3<Float>
        switch rotation {
        case .upright: u = [1,0,0]; v = [0,1,0]
        case .clockwise: u = [0,-1,0]; v = [1,0,0]
        case .inverted: u = [-1,0,0]; v = [0,-1,0]
        case .counterclockwise: u = [0,1,0]; v = [-1,0,0]
        }
        let floor = cloud.center + v * simd_dot(abs(v), cloud.halfSize)
        let step = Self.spacing(for: p.scale, target: 35)
        let across = u * step
        let along = SIMD3<Float>(0,0,step)
        var path = Path()
        for n in -9...9 {
            let a = floor + across * Float(n)
            let b = floor + along * Float(n)
            for (start, end) in [(a - along * 9, a + along * 9), (b - across * 9, b + across * 9)] {
                let d0 = simd_dot(p.forward, start - p.eye)
                let d1 = simd_dot(p.forward, end - p.eye)
                let near: Float = 0.01
                guard max(d0, d1) >= near else { continue }
                let cut = d0 == d1 ? start : start + (end - start) * ((near - d0) / (d1 - d0))
                guard let from = p.screen(d0 < near ? cut : start),
                      let to = p.screen(d1 < near ? cut : end) else { continue }
                path.move(to: from)
                path.addLine(to: to)
            }
        }
        ctx.stroke(path, with: .color(Color.iris.opacity(0.32)), lineWidth: 0.65)
    }

    private static func spacing(for scale: Float, target: Float) -> Float {
        let metres = target / scale
        let unit = powf(10, floorf(log10f(metres)))
        return unit * (metres / unit < 1.5 ? 1 : metres / unit < 3.5 ? 2 : metres / unit < 7.5 ? 5 : 10)
    }

    private func guides(_ ctx: inout GraphicsContext, _ p: CloudProjection) {
        let base = CGPoint(x: 31, y: 31)
        ctx.fill(Path(ellipseIn: CGRect(x: 3, y: 3, width: 56, height: 56)), with: .color(.black.opacity(0.65)))
        for (index, name) in ["X","Y","Z"].enumerated() {
            let dx = CGFloat(p.right[index]), dy = CGFloat(p.down[index])
            let length = hypot(dx, dy)
            guard length > 0.12 else { continue }
            let color = [Color.melon, Color.lilac, Color.apricot][index]
            var line = Path()
            line.move(to: base)
            line.addLine(to: CGPoint(x: base.x + dx * 16, y: base.y + dy * 16))
            ctx.stroke(line, with: .color(color), lineWidth: 1.5)
            let label = CGPoint(x: base.x + dx / length * 21, y: base.y + dy / length * 21)
            ctx.draw(Text(name).font(.console(11)).foregroundColor(color), at: label)
        }
    }

    private func drawMarks(_ ctx: inout GraphicsContext, _ p: CloudProjection) {
        let positions = marks.compactMap { p.screen(SIMD3<Float>($0.position)) }
        guard positions.count == marks.count else { return }
        if positions.count == 2 {
            var line = Path()
            line.move(to: positions[0])
            line.addLine(to: positions[1])
            ctx.stroke(line, with: .color(.black), lineWidth: 4)
            ctx.stroke(line, with: .color(.white), style: StrokeStyle(lineWidth: 2, dash: [5, 3]))
        }
        for (index, point) in positions.enumerated() {
            let circle = Path(ellipseIn: CGRect(x: point.x - 9, y: point.y - 9, width: 18, height: 18))
            ctx.fill(circle, with: .color(.black))
            ctx.stroke(circle, with: .color(.white), lineWidth: 1)
            ctx.draw(Text(index == 0 ? "A" : "B").font(.console(12)).foregroundColor(.white), at: point)
        }
    }
}
