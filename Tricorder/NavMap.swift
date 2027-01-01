import SwiftUI
import MapKit

// Top of the display is the phone's forward axis. All ground geometry rotates
// by true heading. Magnetic reference changes the compass labels, not the map.
struct NavProjection {
    let center: CGPoint
    let radius: Double
    let range: Double
    let cosine: Double, sine: Double
    init(size: CGSize, range: Double, heading: Double, cloud: Bool) {
        center = CGPoint(x: size.width / 2, y: size.height / 2)
        radius = max(10, cloud ? min(size.width * 0.48, size.height * 0.75) : min(size.width, size.height) * 0.5 - 23)
        self.range = range
        cosine = cos(heading * GeoPoint.rad)
        sine = sin(heading * GeoPoint.rad)
    }
    func point(_ xy: SIMD2<Double>, height: Double = 0, pitch: Double = .pi/2) -> CGPoint {
        let x = cosine * xy.x - sine * xy.y
        let z = sine * xy.x + cosine * xy.y
        return CGPoint(x: center.x + radius * x / range,
                       y: center.y - radius * (z * sin(pitch) + height * cos(pitch)) / range)
    }
}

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

struct GroundDisplay: View {
    @ObservedObject var nav: NavInstrument
    var body: some View {
        GeometryReader { geo in
            let cloud = nav.threeD && !nav.localOnly
            let p = NavProjection(size: geo.size, range: nav.range, heading: nav.rotation, cloud: cloud)
            let origin = nav.mapCenter
            let grid = nav.terrain.flatMap { item in
                (origin?.vector(to: item.origin).meters ?? .infinity) < nav.range * 0.4 ? item : nil
            }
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
                        let base = grid?.height(-delta) ?? 0
                        if let grid {
                            if cloud {
                                drawCloud(&ground, grid: grid, delta: delta, base: base, p: p, pitch: angle)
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
                            let h = cloud ? (grid?.height(xy-delta) ?? base) - base : 0
                            return p.point(xy, height: h, pitch: cloud ? angle : .pi/2)
                        }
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
                            guide.move(to: center)
                            guide.addLine(to: to)
                            ground.stroke(guide, with: .color(.apricot), style: StrokeStyle(lineWidth: 1.6, dash: [5,4]))
                        }
                        let pins = Array(nav.trail.samples.prefix(1)) + nav.trail.marks
                        for pin in pins {
                            let pos = position(pin.point)
                            guard hypot(pos.x-center.x,pos.y-center.y) > 16 else { continue }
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
                        compass(&ctx, center: center, radius: radius, heading: nav.rose,
                                bearing: current ? nav.bearing : nil, compact: radius < 85)
                        if radius > 86 { drawText(NavPrint.length(nav.range), &ctx,
                                 at: CGPoint(x:center.x+radius*0.66,y:center.y+radius*0.54), tint:.ice, font:12) }
                    }
                }.allowsHitTesting(false)
                if origin == nil || (cloud && grid == nil) {
                    Text(origin == nil ? (nav.enabled ? nav.status : "TAP LOCATE") :
                         nav.terrainStatus == "LOADING" ? "LOADING TERRAIN" : "NO TERRAIN  •  OPEN SETUP")
                        .font(.console(16)).foregroundStyle(Color.lilac)
                        .padding(7).background(.black.opacity(0.84), in: Capsule()).offset(y: origin == nil ? 0 : -38)
                }
            }
            .clipped()
            .contentShape(Rectangle())
            .simultaneousGesture(MagnifyGesture().onEnded { value in
                let step = value.magnification > 1.12 ? -1 : value.magnification < 0.88 ? 1 : 0
                if NavInstrument.ranges.indices.contains(nav.zoom+step) { nav.zoom += step }
            })
            .overlay(alignment: .topTrailing) {
                if nav.trueHeading == nil || nav.fixedNorth, origin != nil {
                    Text("N UP").font(.console(13)).foregroundStyle(Color.apricot).padding(4).background(.black)
                }
            }
        }
    }

    private func drawCloud(_ ctx: inout GraphicsContext, grid: GroundGrid, delta: SIMD2<Double>,
                           base: Double, p: NavProjection, pitch: Double) {
        let step = max(1.6, p.radius * grid.spacing / p.range * 0.55)
        var bands = [Path](repeating: Path(), count: 12)
        for i in grid.heights.indices {
            let xy = grid.position(i) + delta
            if xy.x*xy.x + xy.y*xy.y > p.range*p.range { continue }
            let h = grid.heights[i]-base
            let v = p.point(xy, height:h, pitch:pitch)
            let band = Int(min(11, max(0, 6 + h / max(3, grid.interval * 1.6))))
            bands[band].addRect(CGRect(x:v.x-step/2,y:v.y-step/2,width:step,height:step))
        }
        for i in bands.indices {
            let t = Double(i)/11
            let c = Color(hue: 0.64 - t * 0.54, saturation: 0.64, brightness: 0.55 + t * 0.45)
            ctx.fill(bands[i], with:.color(c))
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

private func compass(_ ctx: inout GraphicsContext, center: CGPoint, radius: Double, heading: Double,
                     bearing: Double?, compact: Bool) {
    func pos(_ deg: Double, _ r: Double) -> CGPoint {
        let a = (deg - heading) * GeoPoint.rad
        return CGPoint(x:center.x + sin(a)*r, y:center.y - cos(a)*r)
    }
    var ticks = Path()
    for d in stride(from: 0, to: 360, by: compact ? 10 : 5) {
        let a = Double(d)
        ticks.move(to:pos(a,radius))
        ticks.addLine(to:pos(a,radius-(d%30 == 0 ? 8 : 3)))
        if d % (compact ? 90 : 30) == 0 {
            let label = [0:"N",90:"E",180:"S",270:"W"][d] ?? String(format:"%02d",d/10)
            drawText(label,&ctx,at:pos(a,radius+12),tint: d == 0 ? .melon : .ice,font:compact ? 12 : 15)
        }
    }
    ctx.stroke(ticks,with:.color(.ice),lineWidth:1)
    if let bearing {
        let v = pos(bearing,radius-6)
        ctx.fill(Path(ellipseIn:CGRect(x:v.x-4,y:v.y-4,width:8,height:8)),with:.color(.apricot))
    }
}

struct HeadingTape: View {
    let heading: Double?
    let bearing: Double?
    var body: some View {
        Canvas { ctx, size in
            guard let h = heading else {
                drawText("HEADING UNAVAILABLE", &ctx, at: CGPoint(x:size.width/2,y:size.height/2),tint:.lilac,font:15)
                return
            }
            let mid = size.width/2
            let scale = max(1.25, size.width/150)
            var path = Path()
            for d in stride(from: Int(floor(h/5))*5-80, through:Int(floor(h/5))*5+80, by:5) {
                let x = mid+(Double(d)-h)*scale
                path.move(to: CGPoint(x:x,y:0))
                path.addLine(to:CGPoint(x:x,y:d%10 == 0 ? 8:4))
                if d%30 == 0 {
                    let n = (d+360)%360
                    drawText([0:"N",90:"E",180:"S",270:"W"][n] ?? String(format:"%02d",n/10), &ctx,
                             at:CGPoint(x:x,y:19),tint:n == 0 ? .melon:.ice,font:14)
                }
            }
            ctx.stroke(path,with:.color(.iris),lineWidth:1.3)
            if let bearing {
                let x = min(size.width-4,max(4,mid + (GeoPoint.turn(bearing-h+180)-180)*scale))
                ctx.fill(Path(ellipseIn:CGRect(x:x-4,y:2,width:8,height:8)),with:.color(.mint))
            }
            ctx.fill(Path(CGRect(x:mid-1,y:0,width:2,height:13)),with:.color(.apricot))
        }.frame(height:30)
    }
}
