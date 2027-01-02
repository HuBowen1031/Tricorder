import SwiftUI
import MapKit

#if os(iOS)
struct RoadMap: UIViewRepresentable {
    let center: GeoPoint
    let heading: Double
    let range: Double
    let radius: Double

    final class Base: MKMapView {
        var model: RoadMap?
        private var lastSize: CGSize = .zero
        private var metresPerDistance: Double?
        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.size != lastSize else { return }
            lastSize = bounds.size
            metresPerDistance = nil
            apply()
        }
        func apply() {
            guard let model, bounds.width > 1, bounds.height > 1 else { return }
            let pos = CLLocationCoordinate2D(latitude: model.center.lat, longitude: model.center.lon)
            let scale = model.range / model.radius
            func set(_ distance: Double) {
                let view = MKMapCamera(lookingAtCenter: pos, fromDistance: distance, pitch: 0, heading: model.heading)
                setCamera(view, animated: false)
            }
            // Calibrate ground metres per screen point for this particular aspect ratio.
            if metresPerDistance == nil {
                set(scale * bounds.height)
                let a = convert(CGPoint(x: bounds.midX - 40, y: bounds.midY), toCoordinateFrom: self)
                let b = convert(CGPoint(x: bounds.midX + 40, y: bounds.midY), toCoordinateFrom: self)
                let measured = MKMapPoint(a).distance(to: MKMapPoint(b))
                if measured.isFinite && measured > 0 && camera.centerCoordinateDistance > 0 {
                    metresPerDistance = measured / 80 / camera.centerCoordinateDistance
                }
            }
            if let ratio = metresPerDistance { set(scale / ratio) }
        }
    }

    func makeUIView(context: Context) -> Base {
        let map = Base(frame: .zero)
        map.preferredConfiguration = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        map.overrideUserInterfaceStyle = .dark
        map.showsCompass = false
        map.showsScale = false
        map.isPitchEnabled = false
        map.isScrollEnabled = false
        map.isZoomEnabled = false
        map.isRotateEnabled = true
        return map
    }
    func updateUIView(_ map: Base, context: Context) {
        if let old = map.model, old.center == center, old.heading == heading, old.range == range, old.radius == radius { return }
        map.model = self
        map.apply()
    }
}
#endif

enum NavPrint {
    static func angle(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        return String(format: "%03d°", Int(GeoPoint.turn(value).rounded()) % 360)
    }
    static func length(_ value: Double) -> String {
        value >= 1000 ? String(format: "%.1f km", value/1000) : String(format: "%.0f m", value)
    }
}

enum TerrainPalette {
    // The same local elevation scale drives both the points and the legend.
    static func color(_ t: Double) -> Color {
        let hue = t < 0.5 ? 0.69 - t * 0.38 : 0.50 - (t - 0.5) * 0.92
        return Color(hue: hue, saturation: 0.69, brightness: 0.64 + t * 0.27)
    }
}

struct GroundPlot: View {
    @ObservedObject var nav: NavInstrument
    let p: NavProjection
    let origin: GeoPoint?
    let grid: GroundGrid?

    var body: some View {
        let cloud = nav.in3D
        let display = cloud ? nav.displayHeights : nil
        let gain = grid.map { nav.relief.factor(for: $0) } ?? 1
        let angle = nav.tilt * GeoPoint.rad
        let current = nav.current
        ZStack {
            Color(red: 0.022, green: 0.039, blue: 0.070)
            #if os(iOS)
            if let origin, nav.enabled, nav.fix != nil, !nav.localOnly, !cloud && nav.showMap && abs(origin.lat) < 84 {
                RoadMap(center: nav.chinaMap ? origin.gcj : origin, heading: nav.rotation, range: nav.range, radius: p.radius)
                    .allowsHitTesting(false)
            }
            #endif
            Canvas { ctx, size in
                let center = p.center
                let radius = p.radius
                let disc = CGRect(x: center.x-radius,y: center.y-radius,width: 2*radius,height: 2*radius)
                if !cloud {
                    ctx.fill(Path(ellipseIn: disc.insetBy(dx: -11, dy: -11)), with: .color(.black.opacity(0.18)))
                }
                var ground = ctx
                if !cloud { ground.clip(to: Path(ellipseIn: disc)) }
                if let origin {
                    let delta = grid?.origin.relative(to: origin) ?? .zero
                    let base = grid.flatMap { $0.height(-delta, using: display) ?? $0.height(.zero, using: display) } ?? 0
                    if nav.cityActive, let city = nav.cityCloud {
                        city.draw(&ground, projection:p, focus:origin, pitch:angle)
                    } else if let grid {
                        if cloud {
                            drawPoints(&ground, grid: grid, display: display ?? grid.heights, delta: delta, base: base, p: p, pitch: angle, gain: gain)
                        } else {
                            // Reuse the contour geometry across heading updates.
                            var lines = ground
                            let start = p.point(delta), scale = p.radius / p.range
                            lines.translateBy(x:start.x,y:start.y)
                            lines.rotate(by:.radians(-nav.rotation * GeoPoint.rad))
                            lines.scaleBy(x:scale,y:-scale)
                            lines.stroke(Path(grid.minor), with:.color(.mint.opacity(0.54)), lineWidth:0.75/scale)
                            lines.stroke(Path(grid.major), with:.color(.mint.opacity(0.95)), lineWidth:1.5/scale)
                            if radius > 92 {
                                var placed = [CGPoint]()
                                for label in grid.labels {
                                    let v = p.point((label.a+label.b)*0.5+delta)
                                    let r = hypot(v.x-center.x, v.y-center.y)
                                    guard r < radius-22, r > 32,
                                          !placed.contains(where:{ hypot($0.x-v.x,$0.y-v.y) < 85 }) else { continue }
                                    drawText("\(label.level)", &ground, at:v, tint:.mint, font:11)
                                    placed.append(v)
                                    if placed.count == 4 { break }
                                }
                            }
                        }
                    }
                    func position(_ point: GeoPoint) -> CGPoint {
                        let xy = point.relative(to: origin)
                        let h = cloud ? (grid?.height(xy-delta, using: display) ?? base) - base : 0
                        return p.point(xy, height: h * gain, pitch: cloud ? angle : .pi/2)
                    }
                    let user = nav.fix.map { position($0.point) } ?? center
                    var track = Path()
                    var last: CGPoint?
                    for sample in nav.trail.samples {
                        let point = position(sample.point)
                        if sample.newSegment || last == nil { track.move(to: point) }
                        else if let last, hypot(point.x-last.x,point.y-last.y) < 0.8 { continue }
                        else { track.addLine(to: point) }
                        last = point
                    }
                    ground.stroke(track, with: .color(.black.opacity(0.85)), lineWidth: 5)
                    ground.stroke(track, with: .color(.melon.opacity(nav.retrace == nil ? 1 : 0.6)), lineWidth: 2.8)
                    if let route = nav.retrace, nav.returnState != .arrived, nav.returnState != .gap {
                        var remaining = Path()
                        let points = route.leg.points
                        remaining.move(to: position(points[points.startIndex].point))
                        let end = nav.returnState == .following ? route.match?.id ?? points.endIndex : points.endIndex
                        for i in points.startIndex..<end { remaining.addLine(to: position(points[i].point)) }
                        if nav.returnState == .following, let match = route.match {
                            remaining.addLine(to: position(route.leg.point(at: match.remaining)))
                        }
                        ground.stroke(remaining, with: .color(.mint), style: StrokeStyle(lineWidth: 4, lineJoin: .round))
                        if let point = nav.guidance {
                            let to = position(point)
                            let cue = Path(ellipseIn: CGRect(x:to.x-5,y:to.y-5,width:10,height:10))
                            ground.stroke(cue, with: .color(.black), lineWidth: 3)
                            ground.fill(cue, with: .color(.apricot))
                        }
                    }
                    if let target = nav.destination, current, nav.bearing != nil {
                        let to = position(target.point)
                        var guide = Path()
                        guide.move(to: user)
                        guide.addLine(to: to)
                        ground.stroke(guide, with: .color(.apricot), style: StrokeStyle(lineWidth: 1.6, dash: [5,4]))
                    }
                    let pins = Array(nav.trail.samples.prefix(1)) + nav.trail.marks
                    for pin in pins {
                        let pos = position(pin.point)
                        guard nav.fix == nil || hypot(pos.x-user.x,pos.y-user.y) > 16 else { continue }
                        let short = pin.mark.map { "M\($0)" } ?? "S"
                        let box = CGRect(x: pos.x-5,y: pos.y-5,width: 10,height: 10)
                        ground.fill(Path(ellipseIn: box), with: .color(.black))
                        ground.stroke(Path(ellipseIn: box), with: .color(.apricot), lineWidth: 2)
                        let text = pin.mark.map { nav.markName($0) } ?? short
                        // Keep long names away from the compass rim and the
                        // position arrow. The library always has the full name.
                        let label = radius >= 95 && text.count <= 16 &&
                            hypot(pos.x-center.x,pos.y-center.y) < radius - 50 ? text : short
                        let dx = pos.x > center.x ? -13.0 : 13.0
                        let dy = pos.y < center.y - radius * 0.5 ? 11.0 : -12.0
                        let tag = CGPoint(x: pos.x + dx, y: pos.y + dy)
                        let clearance = hypot(tag.x-center.x,tag.y-center.y)
                        if cloud || (clearance > 19 && clearance < radius - 12) {
                            drawText(label, &ground, at:tag, tint:.apricot, font:12)
                        }
                    }
                    if let fix = nav.fix {
                        let center = user
                        if !cloud, current {
                            let r = min(radius, fix.accuracy * radius / nav.range)
                            ground.fill(Path(ellipseIn: CGRect(x:center.x-r,y:center.y-r,width:r*2,height:r*2)),
                                        with: .color(.iris.opacity(0.22)))
                        }
                        let marker = CGRect(x: center.x-5,y: center.y-5,width:10,height:10)
                        var arrow = Path(ellipseIn: marker)
                        if nav.trueHeading != nil && current {
                            arrow = Path { a in
                                a.move(to: CGPoint(x:center.x,y:center.y-14))
                                a.addLine(to: CGPoint(x:center.x-9,y:center.y+10))
                                a.addLine(to: CGPoint(x:center.x,y:center.y+5))
                                a.addLine(to: CGPoint(x:center.x+9,y:center.y+10))
                                a.closeSubpath()
                            }
                            if nav.fixedNorth, let heading = nav.trueHeading {
                                arrow = arrow.applying(CGAffineTransform(translationX: center.x, y: center.y)
                                    .rotated(by: heading * GeoPoint.rad)
                                    .translatedBy(x: -center.x, y: -center.y))
                            }
                        }
                        ground.stroke(arrow, with: .color(.black), lineWidth: 4)
                        ground.fill(arrow, with: .color(current ? .ice : .gray))
                    }
                }
                if !cloud {
                    ctx.stroke(Path(ellipseIn: disc.insetBy(dx: radius/2, dy: radius/2)),
                               with: .color(.ice.opacity(0.52)), style: StrokeStyle(lineWidth:1,dash:[3,4]))
                    ctx.stroke(Path(ellipseIn: disc), with: .color(.iris), lineWidth:1.5)
                    compass(&ctx, dial: CompassProjection(center: center, radius: radius, heading: nav.rose),
                            bearing: current ? nav.bearing : nil, compact: radius < 85)
                    if radius > 86 { drawText(NavPrint.length(nav.range), &ctx,
                             at: CGPoint(x:center.x+radius*0.66,y:center.y+radius*0.54), tint:.ice, font:12) }
                }
            }.allowsHitTesting(false)
            if nav.cityActive, nav.enabled, origin != nil, nav.cityCloud?.points.isEmpty != false {
                Button { nav.retryCity() } label: {
                    Text(nav.cityStatus.isEmpty ? nav.status : nav.cityStatus)
                        .font(.console(16)).foregroundStyle(Color.apricot)
                        .padding(8).background(.black.opacity(0.85),in:Capsule())
                }.buttonStyle(.plain).offset(y:-24).accessibilityHint("Retry loading nearby buildings")
            } else if origin == nil || (cloud && !nav.cityActive && (grid == nil || !nav.enabled)) {
                Text(origin == nil || !nav.enabled ? (nav.enabled ? nav.status : "TAP LOCATE") :
                     !current ? nav.status : nav.terrainStatus == "LOADING" ? "LOADING TERRAIN" : "NO TERRAIN  •  OPEN SETUP")
                    .font(.console(16)).foregroundStyle(Color.lilac)
                    .padding(7).background(.black.opacity(0.84), in: Capsule()).offset(y: origin == nil ? 0 : -22)
            }
        }
        .overlay(alignment: .topTrailing) {
            if !cloud, (nav.trueHeading == nil || nav.fixedNorth), origin != nil {
                Text("N UP").font(.console(13)).foregroundStyle(Color.apricot).padding(4).background(.black)
            }
        }
    }

    private func drawPoints(_ ctx: inout GraphicsContext, grid: GroundGrid, display: [Double], delta: SIMD2<Double>,
                           base: Double, p: NavProjection, pitch: Double, gain: Double) {
        let mid = (grid.high + grid.low) / 2
        let span = max(4, grid.high - grid.low)
        // Render each elevation sample once. Leave the gaps transparent,
        // including on steep slopes and where ridges overlap in projection.
        let diameter = min(1.75, max(0.9, p.radius * grid.spacing / p.range * 0.26))
        let maxX = 2*p.center.x + diameter, maxY = 2*p.center.y + diameter
        var bands = [Path](repeating: Path(), count: 24)
        // Each row has a constant projected step. Clip it horizontally before
        // reading heights so panning over a wider cache stays inexpensive.
        let step = p.point(SIMD2(grid.spacing, 0), pitch: pitch)
        let dx = step.x - p.center.x, dy = step.y - p.center.y
        let vertical = gain * cos(pitch) * p.radius / p.range
        for row in 0..<grid.side {
            let start = row * grid.side
            let origin = p.point(grid.position(start) + delta, pitch: pitch)
            var first = 0, end = grid.side
            if abs(dx) > 1e-6 {
                let a = (-diameter - origin.x) / dx, b = (maxX - origin.x) / dx
                first = max(0, Int(ceil(min(a, b))))
                end = min(end, Int(floor(max(a, b))) + 1)
            } else if origin.x < -diameter || origin.x > maxX { continue }
            guard first < end else { continue }
            for column in first..<end {
                let i = start + column
                let y = origin.y + Double(column)*dy - (display[i] - base)*vertical
                guard y >= -diameter, y <= maxY else { continue }
                let x = origin.x + Double(column)*dx
                let t = min(1, max(0, 0.5 + (grid.heights[i] - mid) / span))
                let band = Int((t * Double(bands.count - 1)).rounded())
                bands[band].addRect(CGRect(x: x-diameter/2, y: y-diameter/2, width: diameter, height: diameter))
            }
        }
        for i in bands.indices where !bands[i].isEmpty {
            let t = Double(i) / Double(bands.count - 1)
            ctx.fill(bands[i], with: .color(TerrainPalette.color(t)))
        }
    }
}

private func drawText(_ title: String, _ ctx: inout GraphicsContext, at pos: CGPoint, tint: Color, font: Double) {
    let text = ctx.resolve(Text(title).font(.console(font)).foregroundColor(tint))
    let size = text.measure(in: CGSize(width:100,height:30))
    let rect = CGRect(x:pos.x-size.width/2-2,y:pos.y-size.height/2,width:size.width+4,height:size.height)
    ctx.fill(Path(roundedRect:rect, cornerRadius:3), with:.color(.black.opacity(0.76)))
    ctx.draw(text,at:pos)
}

private func compass(_ ctx: inout GraphicsContext, dial: CompassProjection,
                     bearing: Double?, compact: Bool, overlay: Bool = false) {
    if overlay {
        let rim = Path(ellipseIn: dial.rim)
        ctx.stroke(rim, with: .color(.black.opacity(0.65)), lineWidth: 3)
        ctx.stroke(rim, with: .color(.lilac.opacity(0.85)), lineWidth: 1)
    }
    var ticks = Path()
    for d in stride(from: 0, to: 360, by: compact && !overlay ? 10 : 5) {
        let a = Double(d)
        ticks.move(to: dial.point(a))
        ticks.addLine(to: dial.point(a, inset: d%30 == 0 ? 8 : d%10 == 0 && overlay ? 5 : 3))
        if d % (compact ? 90 : 30) == 0 {
            let number = overlay ? "\(d)°" : String(format:"%02d",d/10)
            let label = [0:"N",90:"E",180:"S",270:"W"][d] ?? number
            drawText(label,&ctx,at:dial.label(a),tint: d == 0 ? .melon : .ice,font:compact ? 12 : overlay ? 13 : 15)
        }
    }
    if overlay { ctx.stroke(ticks, with: .color(.black.opacity(0.8)), lineWidth: 2.5) }
    ctx.stroke(ticks,with:.color(.ice),lineWidth:1)
    if overlay {
        let top = dial.point(dial.heading)
        let index = Path { path in
            path.move(to: CGPoint(x:top.x-4,y:top.y))
            path.addLine(to: CGPoint(x:top.x+4,y:top.y))
            path.addLine(to: CGPoint(x:top.x,y:top.y+9))
            path.closeSubpath()
        }
        ctx.stroke(index, with: .color(.black), lineWidth: 2)
        ctx.fill(index, with: .color(.mint))
    }
    if let bearing {
        let v = dial.point(bearing, inset: overlay ? 12 : 6)
        let dot = Path(ellipseIn:CGRect(x:v.x-4,y:v.y-4,width:8,height:8))
        if overlay { ctx.stroke(dot, with: .color(.black), lineWidth: 3) }
        ctx.fill(dot,with:.color(.apricot))
    }
}

struct ViewportCompass: View {
    let heading: Double
    let bearing: Double?
    let pitch: Double

    var body: some View {
        Canvas { ctx, size in
            let radius = min(size.width / 2 - 28, (size.height / 2 - 25) / sin(pitch))
            let dial = CompassProjection(center: CGPoint(x: size.width/2, y: size.height/2),
                                         radius: radius, heading: heading, pitch: pitch)
            guard radius > 0, dial.rim.height >= 50 else { return }
            compass(&ctx, dial: dial, bearing: bearing,
                    compact: radius < 71 || dial.rim.height < 80, overlay: true)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
