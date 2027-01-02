import MapKit
import SwiftUI

struct GroundDisplay: View {
    @ObservedObject var nav: NavInstrument
    @State private var choosingRelief = false
    @GestureState private var drag: CGSize = .zero

    var body: some View {
        GeometryReader { geo in
            let p = NavProjection(size: geo.size, range: nav.range, heading: nav.rotation, cloud: nav.in3D)
            let grid = nav.terrain.flatMap { item -> GroundGrid? in
                guard let center = nav.mapCenter else { return nil }
                if nav.in3D { return item.height(center.relative(to: item.origin)) == nil ? nil : item }
                return item.coverage.isMap && center.vector(to: item.origin).meters < nav.range * 0.4 ? item : nil
            }
            Group {
                if nav.in3D {
                    viewport(p, grid: grid, size: geo.size)
                } else {
                    GroundPlot(nav: nav, p: p, origin: nav.mapCenter, grid: grid)
                        .clipped().contentShape(Rectangle())
                }
            }
            .onChange(of: geo.size, initial: true) { _, size in nav.setTerrainWindow(size) }
        }
        .simultaneousGesture(MagnifyGesture().onEnded { value in
            let step = value.magnification > 1.12 ? -1 : value.magnification < 0.88 ? 1 : 0
            nav.changeZoom(step)
        })
    }

    private func viewport(_ p: NavProjection, grid: GroundGrid?, size: CGSize) -> some View {
        let origin = nav.enabled && nav.fix != nil ? nav.mapCenter : nil
        let exploring = nav.inspectionCenter != nil || drag != .zero
        let pitch = nav.tilt * GeoPoint.rad
        let focus = origin.map { drag == .zero ? $0 : p.draggedCenter(from: $0, translation: drag, pitch: pitch) }
        let frame = RoundedRectangle(cornerRadius: 8)
        let showScale = !nav.mapLayerActive && size.height > 342 &&
            (nav.cityActive || (grid.map { $0.high - $0.low >= 4 } ?? false))
        // In the short SKY window, leave room for the arrow inside the dial.
        let dialPadding = showScale ? 70 : min(39, max(0, size.height / 2 - 62))
        return ZStack {
            Color(red: 0.026, green: 0.024, blue: 0.074)
            if let focus, nav.mapLayerActive {
                MapKitPlot(nav: nav, focus: focus, distance: 1.25 * size.height * p.range / p.radius)
            } else {
                GroundPlot(nav: nav, p: p, origin: focus, grid: nav.cityActive ? nil : grid)
            }
            if focus != nil {
                ViewportCompass(heading: nav.rose, bearing: nav.bearing, pitch: pitch)
                    .padding(.vertical, dialPadding)
            }
            if exploring {
                Image(systemName: "plus").font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.white).shadow(color: .black, radius: 1)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
        .simultaneousGesture(DragGesture(minimumDistance: 4)
            .updating($drag) { value, state, _ in
                if origin != nil { state = value.translation }
            }
            .onEnded { value in
                guard let origin else { return }
                nav.inspect(p.draggedCenter(from: origin, translation: value.translation, pitch: pitch))
            })
        .overlay(alignment: .top) {
            HStack(spacing: 4) {
                HStack(spacing: 0) {
                    if nav.showMap { layerButton(.map) }
                    layerButton(.terrain)
                    layerButton(.city)
                }.background { Capsule().fill(.black.opacity(0.87)).frame(height: 32) }
                Spacer(minLength: 0)
                Button { nav.recenter() } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "location.fill").font(.system(size: 12))
                        if size.width >= 272 { Text("CENTER") }
                    }
                    .padding(.horizontal, 10).frame(height: 32)
                    .foregroundStyle(.black)
                    .background(exploring ? Color.apricot : Color.lilac, in: Capsule())
                    .frame(minHeight: 44).contentShape(Rectangle())
                }.accessibilityLabel("Center on my location")
            }
            .padding(.horizontal, 6).buttonStyle(.plain).font(.console(14))
            .lineLimit(1).minimumScaleFactor(0.7)
        }
        .overlay(alignment: .top) {
            if showScale, let grid = nav.cityActive ? nil : grid {
                HStack(spacing: 6) {
                    Text(String(format: "%.0f m", grid.low))
                    LinearGradient(colors: (0...8).map { TerrainPalette.color(Double($0)/8) },
                                   startPoint: .leading, endPoint: .trailing)
                        .frame(width: 72, height: 5).clipShape(Capsule())
                    Text(String(format: "%.0f m", grid.high))
                }
                .font(.console(12)).foregroundStyle(Color.ice)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(.black.opacity(0.78), in: Capsule()).padding(.top, 46)
                .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .top) {
            if showScale && nav.cityActive {
                HStack(spacing:6) {
                    Text("0 m")
                    LinearGradient(colors:(0...16).map { TerrainPalette.color(sqrt(Double($0)/16)) },
                                   startPoint:.leading,endPoint:.trailing)
                        .frame(width:82,height:5).clipShape(Capsule())
                    Text("200 m+ AGL")
                }.font(.console(12)).foregroundStyle(Color.ice)
                    .padding(.horizontal,8).padding(.vertical,4)
                    .background(.black.opacity(0.82),in:Capsule()).padding(.top,46)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .bottom) {
            if nav.cityActive, let focus, let cloud = nav.cityCloud, !cloud.points.isEmpty {
                HStack(spacing:5) {
                    Text(cloud.readout(at:focus)).foregroundStyle(Color.ice)
                    Spacer(minLength:0)
                    Text(nav.cityStatus.isEmpty ? "OVERTURE + GBA" : nav.cityStatus).foregroundStyle(Color.lilac)
                }.font(.console(13)).lineLimit(1).minimumScaleFactor(0.7)
                    .padding(7).background(.black.opacity(0.84),in:Capsule()).padding(6)
                    .allowsHitTesting(false)
            } else if !nav.mapLayerActive && !nav.cityActive, let grid {
                HStack(spacing: 6) {
                    Button { choosingRelief = true } label: {
                        let factor = Int(nav.relief.factor(for: grid))
                        HStack(spacing: 4) {
                            Text("RELIEF " + (nav.relief == .automatic ? "AUTO " : "") + "\(factor)×")
                            Image(systemName: "chevron.up.chevron.down").font(.system(size: 10))
                        }.foregroundStyle(Color.apricot).padding(7).background(.black.opacity(0.9), in: Capsule())
                            .frame(minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    .confirmationDialog("Terrain relief", isPresented: $choosingRelief, titleVisibility: .visible) {
                        ForEach(TerrainRelief.allCases, id: \.self) { mode in
                            Button(mode == .actual ? "1× · True scale" : mode.title) { nav.relief = mode }
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("Only the displayed height changes. Higher settings can amplify elevation errors.")
                    }
                    Spacer(minLength: 0)
                    if let focus, let height = grid.height(focus.relative(to: grid.origin)) {
                        Text(String(format: "GROUND %.0f m", height))
                            .foregroundStyle(Color.ice).padding(6).background(.black.opacity(0.85), in: Capsule())
                    }
                }.font(.console(14)).padding(.horizontal, 6).lineLimit(1).minimumScaleFactor(0.7)
            }
        }
        .clipShape(frame)
        .overlay(frame.strokeBorder(Color.lilac.opacity(0.7), lineWidth: 1).allowsHitTesting(false))
        .accessibilityAction(named: "Look ahead") {
            if let origin {
                nav.inspect(p.draggedCenter(from: origin, translation: CGSize(width: 0, height: p.radius * sin(pitch)), pitch: pitch))
            }
        }
    }

    private func layerButton(_ layer: NavLayer) -> some View {
        let selected = layer == .terrain ? !nav.mapLayerActive && !nav.cityActive : nav.layer == layer
        return Button { nav.layer = layer } label: {
            Text(layer.rawValue).padding(.horizontal, 8).frame(minWidth:44,minHeight:30)
                .foregroundStyle(selected ? .black : Color.ice)
                .background(selected ? Color.iris : .clear, in: Capsule())
                .frame(minHeight: 44).contentShape(Rectangle())
        }.accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MapKit supplies street names and any available building geometry. Use the
// same display datum for every overlay, keeping the archive in WGS-84.
private struct MapKitPlot: View {
    @ObservedObject var nav: NavInstrument
    let focus: GeoPoint
    let distance: Double
    @State private var paths: [[CLLocationCoordinate2D]] = []

    private func coordinate(_ point: GeoPoint) -> CLLocationCoordinate2D {
        let display = nav.chinaMap ? point.gcj : point
        return .init(latitude: display.lat, longitude: display.lon)
    }

    private struct TrackKey: Equatable {
        let hike: UUID?
        let count: Int
        let chinaMap: Bool
    }

    var body: some View {
        let camera = MapCamera(centerCoordinate: coordinate(focus), distance: max(10, distance),
                               heading: nav.rotation, pitch: 90 - nav.tilt)
        let key = TrackKey(hike: nav.hike?.id, count: nav.trail.samples.count, chinaMap: nav.chinaMap)
        Map(position: .constant(.camera(camera)), interactionModes: []) {
            ForEach(paths.indices, id: \.self) { i in
                MapPolyline(coordinates: paths[i]).stroke(Color.melon, lineWidth: 3)
            }
            if let start = nav.trail.samples.first {
                Annotation("Start", coordinate: coordinate(start.point)) {
                    Circle().fill(Color.mint).frame(width: 10, height: 10)
                }
            }
            ForEach(nav.trail.marks, id: \.mark) { mark in
                if let id = mark.mark {
                    Annotation(nav.markName(id), coordinate: coordinate(mark.point)) {
                        Circle().fill(Color.apricot).frame(width: 11, height: 11)
                            .overlay(Circle().stroke(.black, lineWidth: 2))
                    }
                }
            }
            if let fix = nav.fix {
                if let target = nav.destination, nav.bearing != nil {
                    MapPolyline(coordinates: [coordinate(fix.point), coordinate(target.point)])
                        .stroke(Color.apricot, style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
                }
                Annotation("Location", coordinate: coordinate(fix.point)) {
                    Image(systemName: nav.trueHeading != nil && nav.current ? "location.north.fill" : "circle.fill")
                        .font(.system(size: 18)).foregroundStyle(nav.current ? Color.ice : .gray)
                        .padding(5).background(.black.opacity(0.78), in: Circle())
                }.annotationTitles(.hidden)
            }
        }
        .mapStyle(.standard(elevation: .realistic))
        .mapControls { }
        .environment(\.colorScheme, .dark)
        .onChange(of: key, initial: true) { _, _ in
            var segments = [[CLLocationCoordinate2D]]()
            for sample in nav.trail.samples {
                if sample.newSegment || segments.isEmpty { segments.append([]) }
                segments[segments.count - 1].append(coordinate(sample.point))
            }
            paths = segments.filter { $0.count > 1 }
        }
    }
}
