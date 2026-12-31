import SwiftUI
#if os(iOS)
import UIKit
#endif

private final class DepthDisplay: ObservableObject {
    var viewportSize = CGSize.zero
    var visiblePose: CloudPose?
    @Published var rotation = DepthRotation.clockwise
}

struct DepthView: View {
    @StateObject private var scanner = DepthScanner()
    @StateObject private var display = DepthDisplay()
    @Environment(\.scenePhase) private var phase
    #if os(iOS)
    @StateObject private var photos = DepthPhotos()
    @Environment(\.displayScale) private var scale
    #endif
    let wide: Bool
    let compact: Bool
    let height: CGFloat
    let showingHelp: Bool

    private var isCloud: Bool { scanner.showingCloud }

    private var rotation: DepthRotation {
        #if os(iOS)
        display.rotation
        #else
        wide ? .upright : .clockwise
        #endif
    }

    var body: some View {
        VStack(spacing: compact ? 5 : 10) {
            InstrumentFrame(primary: .iris, secondary: .lilac, label: isCloud ? "2D" : "3D",
                            switchView: scanner.switchView,
                            canSwitch: isCloud || scanner.map?.hasReturns == true) {
                VStack(spacing: 6) {
                    HStack {
                        Text(isCloud ? "LIDAR  /  POINT CLOUD" : "LIDAR  /  DEPTH").foregroundStyle(Color.apricot).font(.console(22))
                        Spacer()
                        Text(status).foregroundStyle(Color.lilac).font(.console(16))
                    }.lineLimit(1).minimumScaleFactor(0.7)
                    if let issue = scanner.issue {
                        Spacer()
                        Text(issue).multilineTextAlignment(.center).font(.callout)
                        Button("RETRY") { scanner.start() }.buttonStyle(.borderedProminent)
                            .tint(Color.apricot).foregroundStyle(.black).font(.console(18))
                        Spacer()
                    } else if let map = scanner.map {
                        let layout = wide ? AnyLayout(HStackLayout(spacing: 15)) : AnyLayout(VStackLayout(spacing: 9))
                        layout {
                            if let cloud = scanner.cloud {
                                PointCloudView(cloud: cloud, rotation: rotation,
                                               marks: scanner.marks.compactMap { map.hit(at: $0) }, pose: $scanner.pose,
                                               onPoseChange: { display.visiblePose = $0 })
                                    .onGeometryChange(for: CGSize.self, of: { $0.size }) { display.viewportSize = $0 }
                            } else if isCloud {
                                Text("NO DEPTH RETURN").font(.console(17)).foregroundStyle(Color.melon)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                            } else {
                                mapView(map)
                            }
                            readings
                                .frame(width: wide ? 218 : nil)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        Spacer()
                        ProgressView().tint(Color.apricot)
                        Text("STARTING DEPTH SENSOR").font(.console(17))
                        Spacer()
                    }
                }.padding(.leading, 3).frame(maxWidth: .infinity)
            }.frame(height: height)
            HStack(spacing: 6) {
                Button {
                    if isCloud { scanner.pose = CloudPose(pivot: scanner.cloud?.orbitDepth) } else { scanner.clear() }
                } label: {
                    Label(isCloud ? "RESET VIEW" : scanner.frozen ? "CLEAR" : "CENTER",
                          systemImage: isCloud ? "arrow.counterclockwise" : scanner.frozen ? "xmark" : "scope")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.lilac, in: Capsule())
                }
                Button { scanner.toggleFreeze() } label: {
                    Label(scanner.frozen ? "RESUME" : "FREEZE", systemImage: scanner.frozen ? "play.fill" : "pause.fill")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.apricot, in: Capsule())
                }
            }.buttonStyle(.plain).font(.console(19)).foregroundStyle(.black)
                .frame(height: compact ? 46 : 52).disabled(scanner.map == nil)
        }
        .onAppear { scanner.setActive(phase == .active && !showingHelp) }
        .onChange(of: phase) { _, value in scanner.setActive(value == .active && !showingHelp) }
        .onChange(of: showingHelp) { _, value in scanner.setActive(phase == .active && !value) }
        .onDisappear { scanner.setActive(false) }
        #if os(iOS)
        .background(OrientationReader { display.rotation = $0 })
        .depthShutter(enabled: canSave, capture: saveViewport)
        .alert("Scan not saved", isPresented: Binding(get: { photos.error != nil },
                                                      set: { if !$0 { photos.error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(photos.error ?? "")
        }
        #endif
    }

    #if os(iOS)
    private var canSave: Bool {
        phase == .active && !showingHelp && scanner.hasCameraControl && !scanner.frozen &&
        !scanner.acquiring && !photos.saving && photos.error == nil &&
        scanner.map?.hasReturns == true && (!isCloud || scanner.cloud != nil)
    }

    private func saveViewport() {
        guard canSave, let map = scanner.map else { return }
        let size = display.viewportSize
        if let cloud = scanner.cloud {
            let plot = PointCloudView(cloud: cloud, rotation: rotation,
                                      marks: scanner.marks.compactMap { map.hit(at: $0) },
                                      pose: .constant(display.visiblePose ?? scanner.pose), asynchronous: false)
            photos.save(DepthPhoto.render(plot, size: size, scale: scale))
        } else {
            let plot = DepthMapPlot(map: map, rotation: rotation, marks: scanner.marks, frozen: false)
            photos.save(DepthPhoto.render(plot, size: size, scale: scale))
        }
    }
    #endif

    private var status: String {
        #if os(iOS)
        if photos.saving { return "SAVING" }
        if photos.saved { return "SAVED" }
        #endif
        if scanner.demo { return scanner.frozen ? "DEMO · HOLD" : "DEMO" }
        if scanner.issue != nil { return "OFFLINE" }
        if scanner.frozen { return "HOLD" }
        return scanner.acquiring || scanner.map == nil ? "ACQUIRING" : "LIVE"
    }

    private var readings: some View {
        let a = scanner.first
        let b = scanner.second
        let metres = a.map { start in b.map { start.distance(to: $0) } ?? start.range }
        let strong = a?.highConfidence == true && (b?.highConfidence ?? true)
        return VStack(spacing: 5) {
            if isCloud {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("POINTS").foregroundStyle(Color.lilac).font(.console(14))
                        Text((scanner.cloud?.points.count ?? 0).formatted()).foregroundStyle(Color.apricot).font(.console(19))
                    }
                    Spacer(minLength: 4)
                    if let a, let b {
                        Text("A–B").font(.console(16)).foregroundStyle(Color.lilac)
                        Text(String(format: "%.2f m", a.distance(to: b))).font(.console(wide ? 30 : 37))
                    } else {
                        Text("ZOOM").font(.console(16)).foregroundStyle(Color.lilac)
                        Text(String(format: "%.1f×", scanner.pose.zoom)).font(.console(wide ? 36 : 43))
                    }
                }
            } else {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(b != nil ? "A–B SPAN" : (scanner.marks.isEmpty ? "CENTER RANGE" : "TARGET RANGE"))
                            .foregroundStyle(Color.lilac).font(.console(14))
                        Text(metres == nil ? "NO RETURN" : (strong ? "GOOD SIGNAL" : "WEAK SIGNAL"))
                            .font(.console(16)).foregroundStyle(metres == nil ? Color.melon : Color.apricot)
                    }
                    Spacer(minLength: 4)
                    Text(metres.map { String(format: "%.2f m", $0) } ?? "— m")
                        .font(.console(wide ? 36 : 43)).monospacedDigit()
                }
            }
            HStack(spacing: 6) {
                Text("NEAR")
                LinearGradient(colors: DepthMap.ramp.map { Color(red: $0.x / 255, green: $0.y / 255, blue: $0.z / 255) },
                               startPoint: .leading, endPoint: .trailing)
                    .frame(height: 9).clipShape(Capsule())
                Text("5 m+")
            }.font(.console(13)).foregroundStyle(Color.lilac)
            Text(instruction).font(.console(15)).foregroundStyle(Color.ice).padding(.top, 2)
        }.lineLimit(1).minimumScaleFactor(0.58)
    }

    private var instruction: String {
        if isCloud { return "DRAG TO ROTATE  ·  PINCH TO ZOOM" }
        if let hint = scanner.hint { return hint }
        if !scanner.frozen { return "TAP TO AIM  ·  FREEZE TO MEASURE" }
        switch scanner.marks.count {
        case 0: return "TAP FIRST POINT  /  A"
        case 1: return "TAP SECOND POINT  /  B"
        default: return "TAP TO START A NEW SPAN"
        }
    }

    private func mapView(_ map: DepthMap) -> some View {
        DepthMapPlot(map: map, rotation: rotation, marks: scanner.marks, frozen: scanner.frozen,
                     didResize: { display.viewportSize = $0 }, target: scanner.target)
    }
}

struct DepthMapPlot: View {
    let map: DepthMap
    let rotation: DepthRotation
    let marks: [CGPoint]
    let frozen: Bool
    var didResize: (CGSize) -> Void = { _ in }
    var target: (CGPoint) -> Void = { _ in }

    var body: some View {
        let width = CGFloat(rotation.swapsAxes ? map.height : map.width)
        let height = CGFloat(rotation.swapsAxes ? map.width : map.height)
        return GeometryReader { geo in
            let scale = min(geo.size.width / width, geo.size.height / height)
            let w = width * scale, h = height * scale
            ZStack {
                Image(decorative: map.image, scale: 1)
                    .resizable().interpolation(.none)
                    .frame(width: CGFloat(map.width) * scale, height: CGFloat(map.height) * scale)
                    .rotationEffect(.degrees(Double(rotation.rawValue) * 90))
                    .frame(width: w, height: h)
                if !map.hasReturns {
                    VStack(spacing: 5) {
                        Text("NO DEPTH RETURN").font(.console(19)).foregroundStyle(Color.apricot)
                        Text("Check the rear sensor. Aim at a solid object a metre away.")
                            .font(.caption).multilineTextAlignment(.center)
                    }.padding(.horizontal, 10).offset(y: -h * 0.23)
                }
                Canvas { ctx, size in
                    let points = (marks.isEmpty ? [CGPoint(x: 0.5, y: 0.5)] : marks)
                        .map { rotation.display($0) }
                        .map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
                    if points.count == 2 {
                        var line = Path()
                        line.move(to: points[0])
                        line.addLine(to: points[1])
                        ctx.stroke(line, with: .color(.black), lineWidth: 4)
                        ctx.stroke(line, with: .color(.white), style: StrokeStyle(lineWidth: 2, dash: [6, 3]))
                    }
                    for (index, p) in points.enumerated() {
                        var sight = Path(ellipseIn: CGRect(x: p.x - 8, y: p.y - 8, width: 16, height: 16))
                        for d in [-1.0, 1.0] {
                            sight.move(to: CGPoint(x: p.x + d * 5, y: p.y))
                            sight.addLine(to: CGPoint(x: p.x + d * 15, y: p.y))
                            sight.move(to: CGPoint(x: p.x, y: p.y + d * 5))
                            sight.addLine(to: CGPoint(x: p.x, y: p.y + d * 15))
                        }
                        ctx.stroke(sight, with: .color(.black), lineWidth: 3.5)
                        ctx.stroke(sight, with: .color(.white), lineWidth: 1.5)
                        if frozen && !marks.isEmpty {
                            let label = CGPoint(x: p.x + (p.x < size.width - 30 ? 19 : -19),
                                                y: p.y + (p.y > 28 ? -17 : 17))
                            ctx.fill(Path(ellipseIn: CGRect(x: label.x - 10, y: label.y - 10, width: 20, height: 20)), with: .color(.black))
                            ctx.draw(Text(index == 0 ? "A" : "B").foregroundColor(.white).font(.console(13)), at: label)
                        }
                    }
                }
            }
            .frame(width: w, height: h)
            .onGeometryChange(for: CGSize.self, of: { $0.size }, action: didResize)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.lilac.opacity(0.65), lineWidth: 1))
            .contentShape(Rectangle())
            .onTapGesture(coordinateSpace: .local) { location in
                guard w > 0, h > 0 else { return }
                target(rotation.sensor(CGPoint(x: location.x / w, y: location.y / h)))
            }
            .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
    }
}

#if os(iOS)
// Use the window's orientation, including when the phone is held flat.
private struct OrientationReader: UIViewRepresentable {
    let update: (DepthRotation) -> Void
    func makeUIView(context: Context) -> Probe {
        let probe = Probe()
        probe.callback = update
        return probe
    }
    func updateUIView(_ uiView: Probe, context: Context) { uiView.refresh() }

    final class Probe: UIView {
        var callback: ((DepthRotation) -> Void)?
        private var previous: DepthRotation?
        override func didMoveToWindow() { super.didMoveToWindow(); refresh() }
        override func layoutSubviews() { super.layoutSubviews(); refresh() }

        func refresh() {
            guard let scene = window?.windowScene else { return }
            let orientation: UIInterfaceOrientation
            if #available(iOS 26, *) {
                orientation = scene.effectiveGeometry.interfaceOrientation
            } else {
                orientation = scene.interfaceOrientation
            }
            let value: DepthRotation
            switch orientation {
            case .portrait: value = .clockwise
            case .portraitUpsideDown: value = .counterclockwise
            case .landscapeRight: value = .upright
            case .landscapeLeft: value = .inverted
            default: return
            }
            guard previous != value else { return }
            previous = value
            DispatchQueue.main.async { [weak self] in self?.callback?(value) }
        }
    }
}
#endif
