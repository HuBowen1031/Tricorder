import SwiftUI

// The keyboard can replace the entire dashboard with its scrolling variant.
// Host both sheets above that branch so a focused field keeps its presenter.
struct NavDialogs: ViewModifier {
    @ObservedObject var nav: NavInstrument
    let active: Bool

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $nav.settings, onDismiss: { nav.keyInput = "" }) { NavSetup(nav: nav) }
            .sheet(isPresented: $nav.showingHikes) { HikeLibrary(nav: nav) }
            .alert("Navigation", isPresented: Binding(
                get: { active && nav.error != nil && !nav.settings && !nav.showingHikes },
                set: { if !$0 { nav.error = nil } }
            )) {
                Button("OK") { nav.error = nil }
            } message: { Text(nav.error ?? "") }
    }
}

struct NavView: View {
    @ObservedObject var nav: NavInstrument
    let wide: Bool
    let compact: Bool
    let height: CGFloat

    var body: some View {
        VStack(spacing: compact ? 5 : 10) {
            GeometryReader { geo in
                let rail: CGFloat = geo.size.width < 365 ? 38 : 44
                HStack(spacing: 8) {
                    VStack(spacing: 4) {
                        Color.apricot.frame(height: 32).opacity(0)
                        switcher(nav.magnetic ? "MN" : "TN", "Change north reference", .lilac) { nav.magnetic.toggle() }
                        if nav.localOnly {
                            switcher(nav.northUp ? "N UP" : "HDG", "Change trail orientation", .iris) { nav.northUp.toggle() }
                        } else {
                            switcher(nav.threeD ? "3D" : "2D", "Change terrain view", .iris) { nav.threeD.toggle() }
                        }
                        switcher(nav.sky ? "SKY" : "GND", "Change ground or sky mode", .apricot) { nav.sky.toggle() }
                        Button { nav.settings = true } label: {
                            Image(systemName: "slider.horizontal.3").font(.system(size: 18, weight:.semibold))
                                .frame(maxWidth:.infinity, minHeight: 44, maxHeight: 58)
                                .background(Color.melon, in: UnevenRoundedRectangle(bottomLeadingRadius: 22))
                        }.buttonStyle(.plain).accessibilityLabel("NAV setup and saved marks")
                    }.foregroundStyle(.black).frame(width: rail)
                    VStack(spacing: compact ? 2 : 5) {
                        header.frame(height: compact ? 26 : 34)
                        let layout = wide ? AnyLayout(HStackLayout(spacing: 10)) : AnyLayout(VStackLayout(spacing: 6))
                        layout {
                            if nav.sky {
                                FlightPanel(attitude: nav.attitude, nav: nav)
                                    .frame(width: wide ? (geo.size.width - rail - 18) * 0.44 : nil,
                                           height: wide ? nil : min(210, height * 0.32))
                            }
                            GroundDisplay(nav: nav)
                        }
                        .frame(maxHeight:.infinity)
                        .clipped()
                        footer
                    }.padding(.top, 11)
                }
                .background(alignment: .top) {
                    Elbow(rail: rail).fill(Color.apricot).frame(height:32)
                        .overlay(alignment:.topTrailing) {
                            HStack(spacing:4) {
                                Color.iris.frame(width:64)
                                Color.lilac.frame(width:36)
                            }.frame(height:9).padding(.leading,4).background(.black)
                        }
                }
            }.frame(height: height)
            controls.frame(height:compact ? 46 : 52)
        }
    }

    private func switcher(_ title: String, _ label: String, _ tint: Color, _ action: @escaping () -> Void) -> some View {
        Button(action:action) {
            Text(title).font(.console(17)).frame(maxWidth:.infinity,maxHeight:.infinity)
                .background(tint).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(label).accessibilityValue(title)
    }

    private var header: some View {
        HStack(spacing: 6) {
            let page = nav.sky ? "SKY" : (nav.cityActive ? "CITY" : "GROUND")
            Text(nav.retrace != nil ? "NAV  /  RETRACE" : nav.hike?.name ?? ("NAV / " + page))
                .truncationMode(.tail)
                .foregroundStyle(Color.apricot).font(.console(compact ? 17 : 20))
            Spacer(minLength: 2)
            Text(nav.current ? String(format:"±%.0f m",nav.fix?.accuracy ?? 0) : nav.status)
                .foregroundStyle(nav.current ? Color.mint : Color.melon).font(.console(14))
            Text(nav.in3D && nav.trueHeading == nil ? "N UP" : NavPrint.angle(nav.heading) + (nav.magnetic ? " M" : " T"))
                .font(.console(compact ? 20 : 24)).foregroundStyle(Color.ice)
        }.lineLimit(1).minimumScaleFactor(0.6)
    }

    private var footer: some View {
        VStack(spacing: compact ? 2 : 5) {
            if let route = nav.retrace {
                returnPanel(route)
            } else {
                livePanel
            }
        }.lineLimit(1).minimumScaleFactor(0.6)
    }

    private func returnPanel(_ route: Retrace) -> some View {
        let state = nav.returnState
        let following = state == .following
        let match = state == .waiting ? nil : route.match
        return Button { nav.showingHikes = true } label: {
            VStack(spacing: 4) {
                HStack {
                    Text(nav.returnTitle).foregroundStyle(following || state == .arrived ? Color.mint : Color.melon)
                    Spacer(minLength: 2)
                    Text("OFFLINE  •  " + NavPrint.length(nav.range)).foregroundStyle(Color.lilac)
                }.font(.console(15))
                HStack(spacing: 6) {
                    metric("TO PART START", following || state == .arrived || state == .gap ?
                        match.map { NavPrint.length($0.remaining) } ?? "—" : "—")
                    metric("OFF PATH", match.map { NavPrint.length($0.offset) } ?? "—")
                    if let bearing = nav.bearing, let heading = nav.heading {
                        Image(systemName: "location.north.fill")
                            .rotationEffect(.degrees(bearing - heading)).foregroundStyle(Color.apricot)
                    }
                    metric(nav.magnetic ? "NEXT MN" : "NEXT TN", NavPrint.angle(nav.bearing), tint: .apricot)
                }
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private var livePanel: some View {
        VStack(spacing: compact ? 2 : 5) {
            Button { nav.settings = true } label: {
                HStack(spacing:5) {
                    if !nav.enabled {
                        Text(nav.status == "LOCATION OFF" ? "ENABLE LOCATION IN SETTINGS" : "LOCAL TRAIL  •  SETUP")
                    } else if nav.localOnly {
                        Text("OFFLINE  •  TRAIL ONLY")
                    } else if let focus = nav.inspectionCenter, let fix = nav.fix {
                        let offset = fix.point.vector(to: focus)
                        Text("VIEW  " + NavPrint.length(offset.meters) + "  " + NavPrint.angle(offset.bearing) + " T")
                            .foregroundStyle(Color.apricot)
                    } else if nav.mapLayerActive {
                        Text("MAP  •  DRAG TO EXPLORE")
                    } else if nav.cityActive {
                        Text(nav.cityStatus.isEmpty ? "CITY  •  DRAG TO EXPLORE" : nav.cityStatus)
                    } else if !nav.terrainStatus.isEmpty {
                        Text(nav.terrainStatus)
                    } else if let terrain = nav.terrain {
                        Text(terrain.source.rawValue.uppercased())
                        if nav.in3D { Text(nav.smoothing == .off ? "•  DRAG TO EXPLORE" : "•  SMOOTHED") }
                        else { Text("•  Δ \(Int(terrain.interval)) m") }
                    } else { Text("TERRAIN OFF") }
                    Spacer(minLength: 1)
                    if nav.tracking { Text("● REC").foregroundStyle(Color.melon) }
                    Text("RNG " + NavPrint.length(nav.range))
                }.font(.console(13)).foregroundStyle(Color.lilac).frame(minHeight:17)
            }.buttonStyle(.plain)
            HStack(spacing: 8) {
                metric("ALT", nav.fix?.altitude.map { String(format:"%.0f m",$0) } ?? "—")
                metric("SPEED", nav.current ? nav.fix?.speed.map { String(format:"%.1f km/h", $0*3.6) } ?? "—" : "—")
                metric("TRAIL", NavPrint.length(nav.trail.distance))
                Button { nav.settings = true } label: {
                    if let v = nav.vector {
                        metric("DIRECT " + nav.markTitle + " " + (nav.current ? NavPrint.angle(nav.bearing) : "—"),
                               NavPrint.length(v.meters), tint: .apricot)
                    } else {
                        metric("Δ ALT", nav.deltaHeight.map { String(format:"%+.0f m",$0) } ?? "—")
                    }
                }.buttonStyle(.plain)
            }
        }.lineLimit(1).minimumScaleFactor(0.55)
    }

    private func metric(_ title: String, _ value: String, tint: Color = .ice) -> some View {
        let stack = compact ? AnyLayout(HStackLayout(spacing: 4)) : AnyLayout(VStackLayout(alignment:.leading,spacing:1))
        return stack {
            Text(title).font(.console(13)).foregroundStyle(Color.iris)
            Text(value).font(.console(compact ? 16 : 19)).foregroundStyle(tint)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }

    private var controls: some View {
        HStack(spacing:6) {
            ForEach([-1,1], id: \.self) { step in
                let valid = nav.canZoom(step)
                Button { nav.changeZoom(step) } label: {
                    Image(systemName: step < 0 ? "plus" : "minus").font(.system(size:17,weight:.bold))
                        .frame(width:44).frame(maxHeight:.infinity).background(Color.iris,in:Capsule())
                }.accessibilityLabel(step < 0 ? "Zoom in" : "Zoom out").disabled(!valid).opacity(valid ? 1 : 0.4)
            }
            Button { nav.showingHikes = true } label: {
                Label("HIKES", systemImage:"map.fill").frame(maxWidth:.infinity,maxHeight:.infinity)
                    .background(Color.lilac,in:Capsule())
            }
            if nav.retrace != nil {
                Button {
                    if nav.enabled { nav.endRetrace() } else { nav.request() }
                } label: {
                    Text(nav.enabled ? "END RETRACE" : "LOCATE").frame(maxWidth:.infinity,maxHeight:.infinity)
                        .background(Color.apricot,in:Capsule())
                }
            } else {
                Button { nav.mark() } label: {
                    Image(systemName:"flag.fill").frame(width:44).frame(maxHeight:.infinity)
                        .background(Color.lilac,in:Capsule())
                }.disabled(!nav.canMark).opacity(nav.canMark ? 1 : 0.5).accessibilityLabel("Mark current position")
                Button {
                    if nav.tracking { nav.stop() }
                    else if !nav.current { nav.request() }
                    else if nav.hike?.finished == true { nav.showingHikes = true }
                    else { nav.toggleTracking() }
                } label: {
                    let title = nav.tracking ? "STOP" : !nav.current ? "LOCATE" : nav.hike?.finished == true ? "SAVED" :
                        nav.trail.samples.isEmpty ? "TRACK" : "RESUME"
                    let symbol = nav.tracking ? "stop.fill" : !nav.current ? "location.fill" :
                        nav.hike?.finished == true ? "folder.fill" : "record.circle"
                    Label(title,systemImage:symbol).frame(maxWidth:.infinity,maxHeight:.infinity)
                        .background(nav.tracking ? Color.melon : .apricot,in:Capsule())
                }
            }
        }.buttonStyle(.plain).foregroundStyle(.black).font(.console(18)).lineLimit(1).minimumScaleFactor(0.6)
    }
}

private struct FlightPanel: View {
    @ObservedObject var attitude: SkyAttitude
    @ObservedObject var nav: NavInstrument
    var body: some View {
        HStack(spacing: 3) {
            tape(nav.current ? nav.fix?.speed.map { $0 * 1.943844 } : nil, label:"GS • KT", step:10)
            VStack(spacing:2) {
                let level = attitude.horizon
                Text(level.isRelative ? "MANUAL ZERO" : level.settling ? "HOLD STEADY" :
                     level.automatic ? "AUTO ZERO" : "FLAT REFERENCE")
                    .font(.console(12)).foregroundStyle(level.isRelative ? Color.apricot : Color.iris)
                Canvas { ctx, size in
                    let mid = CGPoint(x:size.width/2,y:size.height/2)
                    guard !level.settling, let (pitch, bank) = level.angles else {
                        ctx.draw(Text(level.angles == nil ? "NO ATTITUDE" : "CENTERING").font(.console(14)).foregroundColor(.lilac),at:mid)
                        return
                    }
                    var world = ctx
                    world.translateBy(x:mid.x,y:mid.y)
                    world.rotate(by:.degrees(-bank))
                    let unit = size.height/65
                    world.translateBy(x:0,y:pitch*unit)
                    let extent = (size.width+size.height)*3
                    world.fill(Path(CGRect(x:-extent,y:-extent,width:extent*2,height:extent)),with:.color(Color(red:0.06,green:0.27,blue:0.52)))
                    world.fill(Path(CGRect(x:-extent,y:0,width:extent*2,height:extent)),with:.color(Color(red:0.36,green:0.18,blue:0.1)))
                    for i in stride(from:-90,through:90,by:5) {
                        let y = -Double(i)*unit
                        let half = i == 0 ? extent : i%10 == 0 ? 22.0 : 10.0
                        world.fill(Path(CGRect(x:-half,y:y,width:2*half,height:i == 0 ? 2:1)),with:.color(.ice))
                        if i != 0 && i%10 == 0 {
                            world.draw(Text(String(abs(i))).font(.console(10)).foregroundColor(.ice),at:CGPoint(x:32,y:y))
                        }
                    }
                    for k in [-1.0,1.0] {
                        var wing = Path()
                        wing.move(to:CGPoint(x:mid.x+k*8,y:mid.y+6))
                        wing.addLine(to:CGPoint(x:mid.x+k*8,y:mid.y))
                        wing.addLine(to:CGPoint(x:mid.x+k*size.width*0.33,y:mid.y))
                        ctx.stroke(wing,with:.color(.black),lineWidth:5)
                        ctx.stroke(wing,with:.color(.apricot),lineWidth:2.5)
                    }
                    ctx.fill(Path(ellipseIn:CGRect(x:mid.x-2,y:mid.y-2,width:4,height:4)),with:.color(.apricot))
                }.clipShape(RoundedRectangle(cornerRadius:12))
                .overlay(alignment: .topLeading) {
                    Button { attitude.horizon.toggleZero() } label: {
                        Text(level.isRelative ? "RESET" : "ZERO")
                            .font(.console(13)).foregroundStyle(.black)
                            .frame(width: 42, height: 22)
                            .background(level.isRelative ? Color.apricot : Color.lilac, in: Capsule())
                            .frame(width: 54, height: 44, alignment: .top)
                            .padding(.top, 6).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(level.isRelative ? "Restore selected reference" : "Set current attitude to zero")
                    .disabled(level.angles == nil && !level.isRelative)
                    .opacity(level.angles != nil || level.isRelative ? 1 : 0.4)
                }
                Text(nav.climb.map { String(format:"V/S  %+.0f FT/MIN",$0*196.85) } ?? "V/S  —").font(.console(12)).foregroundStyle(Color.mint)
            }
            tape(nav.current ? nav.fix?.altitude.map { $0 * 3.28084 } : nil, label:"ALT • FT", step:100)
        }.lineLimit(1).minimumScaleFactor(0.55)
    }

    private func tape(_ value: Double?, label: String, step: Double) -> some View {
        VStack(spacing:2) {
            Text(label).font(.console(12)).foregroundStyle(Color.iris)
            Canvas { ctx,size in
                let mid = size.height/2, x = size.width/2
                if let value {
                    let level = floor(value/step)
                    for tick in -5...5 {
                        let v = (level+Double(tick))*step
                        let y = mid + (value-v) / step * max(20,size.height/5)
                        if step > 10 || v >= 0 {
                            ctx.draw(Text(String(Int(v))).font(.console(12)).foregroundColor(.ice),at:CGPoint(x:x,y:y))
                        }
                    }
                }
                let box = Path(CGRect(x:1,y:mid-12,width:size.width-2,height:24))
                ctx.fill(box,with:.color(.black))
                ctx.stroke(box,with:.color(.apricot),lineWidth:1)
                ctx.draw(Text(value.map { String(format:"%.0f",$0) } ?? "—").font(.console(16)).foregroundColor(.mint),
                         at:CGPoint(x:x,y:mid))
            }.background(Color.iris.opacity(0.13)).clipped()
            Color.clear.frame(height:14)
        }.frame(width:46)
    }
}

private struct NavSetup: View {
    @ObservedObject var nav: NavInstrument
    var body: some View {
        VStack(spacing:12) {
            HStack {
                Text("NAV   /   SETUP").font(.console(24)).foregroundStyle(Color.apricot)
                Spacer()
                Button("DONE") { nav.settings = false }.font(.console(18)).buttonStyle(.borderedProminent)
                    .tint(.lilac).foregroundStyle(.black)
            }
            ScrollView {
                VStack(alignment:.leading,spacing:14) {
                    if let error = nav.error {
                        Button { nav.error = nil } label: { Text(error + "  ×").foregroundStyle(Color.melon) }
                    }
                    section("POSITION   /   WGS-84")
                    if let fix = nav.fix {
                        Text(String(format:"%.6f, %.6f   ±%.0f m",fix.point.lat,fix.point.lon,fix.accuracy))
                            .monospacedDigit().textSelection(.enabled)
                        Text(nav.status + "  •  " + fix.date.formatted(date:.abbreviated,time:.standard))
                        Text("True " + NavPrint.angle(nav.trueHeading) + "    Magnetic " + NavPrint.angle(nav.magHeading))
                        Text("Course " + NavPrint.angle(fix.course) + "    Heading accuracy ±" + NavPrint.angle(nav.headingAccuracy))
                    } else {
                        Text("Locate uses your position for the map and terrain. Only Track saves a trail, including when locked. Stop ends background tracking.")
                    }
                    if nav.status == "LOCATION OFF" {
                        Text("Allow location access for Tricorder in system settings. Turn on Precise Location for a usable trail.").foregroundStyle(Color.melon)
                    }
                    section("NAVIGATION")
                    Toggle("Offline trail only", isOn: $nav.offline)
                    Text(nav.retrace != nil ? "Retrace always runs offline. This switch controls the regular map." :
                         "Hide online layers and stop map, terrain and region requests. GPS, the trail and marks remain available.")
                    HorizonSetting(attitude: nav.attitude)
                    if nav.retrace == nil {
                        section("TRAIL   /   DIRECT BEARING")
                        Text("\(nav.trail.samples.count) points  •  \(NavPrint.length(nav.trail.distance))  •  \(nav.trail.marks.count) marks")
                        if !nav.trail.samples.isEmpty || !nav.trail.marks.isEmpty {
                            Menu {
                                if let first = nav.trail.samples.first {
                                    Button("Start  •  " + first.date.formatted()) { nav.target = 0 }
                                }
                                ForEach(nav.trail.marks, id: \.mark) { item in
                                    if let n = item.mark {
                                        Button(nav.markName(n) + "  •  " + item.date.formatted()) { nav.target = n }
                                    }
                                }
                            } label: {
                                Label("Target  •  " + nav.markTitle, systemImage:"flag.fill")
                            }
                            if let dest = nav.destination {
                                Text(String(format:"%.6f, %.6f",dest.point.lat,dest.point.lon)).monospacedDigit()
                            }
                        }
                        Text("The dashed line points straight to the target. Use Hikes → Retrace to follow a recorded path.")
                    }
                    if !nav.localOnly {
                        section("MAPKIT   /   2D + MAP")
                        Toggle("MapKit roads and places",isOn:$nav.showMap)
                        if nav.showMap {
                            Picker("Map coordinates",selection:$nav.datum) {
                                ForEach(NavDatum.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                            }.pickerStyle(.segmented)
                            Text("Display uses " + (nav.chinaMap ? "GCJ-02" : "WGS-84") + ". Auto checks the country with Apple. If roads appear offset in mainland China, switch the display datum here. Tracks and terrain always use WGS-84.")
                        }
                        Text("3D viewing angle  •  \(Int(nav.tilt))°")
                        Slider(value:$nav.tilt, in:20...80)
                        section("CITY   /   BUILDINGS")
                        Text("Heights above ground use Overture Maps first, then GlobalBuildingAtlas estimates. Grey outlines have no height. The ground plane is level. Heights can differ from actual buildings.")
                        Text("CITY downloads building data around the view from AWS and Source Cooperative. Up to 512 MB stays in the device cache. Cached areas can reveal places viewed.")
                        Toggle("Use cached buildings only", isOn:$nav.cachedBuildingsOnly)
                        Text("This stops CITY downloads. MapKit and terrain have separate settings.")
                        if nav.cityActive {
                            if let cloud = nav.cityCloud {
                                Text("Loaded shapes  •  \(cloud.listed) listed  •  \(cloud.estimated) estimated  •  \(cloud.outlines) outlines")
                            }
                            if !nav.cityStatus.isEmpty { Text(nav.cityStatus).foregroundStyle(Color.apricot) }
                            if !nav.cachedBuildingsOnly { Button("Retry missing city data") { nav.retryCity() } }
                        }
                        Link("Overture Maps • © OpenStreetMap contributors and others (ODbL)", destination: URL(string:"https://docs.overturemaps.org/attribution/")!)
                        Link("GlobalBuildingAtlas • Zhu et al. (2025) via Taylor Geospatial • CC BY-NC 4.0 and ODbL", destination: URL(string:"https://github.com/zhu-xlab/GlobalBuildingAtlas")!)
                        section("TERRAIN")
                        HStack {
                            Text("Terrain source")
                            Spacer()
                            Picker("Terrain source", selection: $nav.source) {
                                ForEach(TerrainSource.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                            }.labelsHidden().pickerStyle(.menu).tint(Color.apricot)
                        }
                        Text("The selected provider receives requests for tiles covering the area you view. Tricorder keeps your track and marks on this device.")
                        if nav.source != .off {
                            if let terrain = nav.terrain {
                                Text(terrain.credits).font(.caption).foregroundStyle(Color.lilac)
                            }
                            if nav.source == .copernicus {
                                Text("GLO-90 samples the surface about every 90 m. Buildings and trees can affect the heights. Public tiles are several MB each and are cached on this device.")
                                Link("Copernicus DEM • data and licence", destination: URL(string:"https://registry.opendata.aws/copernicus-dem/")!)
                            } else if nav.source == .publicDEM {
                                Link("Mapzen Terrain Tiles • sources and credits",destination:URL(string:"https://github.com/tilezen/joerd/blob/master/docs/attribution.md")!)
                            }
                            if !nav.terrainStatus.isEmpty { Text(nav.terrainStatus).foregroundStyle(Color.melon) }
                            Button("Reload terrain") { nav.reload(refresh: true) }.disabled(nav.mapLayerActive || nav.cityActive)
                            Text("3D smoothing")
                            Picker("3D smoothing", selection: $nav.smoothing) {
                                ForEach(TerrainSmoothing.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                            }.pickerStyle(.segmented)
                            Text("Softens spikes in the point cloud. Strong can hide small ridges. Colours, Ground and 2D contours use the original elevations.")
                            Text("3D relief")
                            Picker("3D relief", selection: $nav.relief) {
                                ForEach(TerrainRelief.allCases, id: \.self) { Text($0.title).tag($0) }
                            }.pickerStyle(.segmented)
                            Text("Relief exaggerates terrain heights on screen. Auto adjusts to the visible area. Choose 1× for true scale. Ground elevation is always shown in real metres.")
                        }
                        if nav.source == .ion || nav.hasKey {
                            Text("Cesium World Terrain uses asset 1. Use a read-only ion token limited to that asset. It stays in Keychain on this device.")
                            SecureField(nav.hasKey ? "Replace ion token" : "Paste ion token",text:$nav.keyInput)
                                .textFieldStyle(.roundedBorder).autocorrectionDisabled()
                            HStack {
                                Button("Save token") { nav.setToken(remove:false) }.disabled(nav.keyInput.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                                Spacer()
                                if nav.hasKey { Button("Remove token") { nav.setToken(remove:true) }.foregroundStyle(Color.melon) }
                            }
                            Link("Cesium ion access tokens",destination:URL(string:"https://ion.cesium.com/tokens")!)
                        }
                    }
                    Text("Terrain resolution varies. SKY shows phone attitude and GPS estimates for exploration only. Do not use it for flight navigation.")
                        .foregroundStyle(Color.lilac)
                }.font(.system(size:15)).frame(maxWidth:.infinity,alignment:.leading)
            }
        }.padding(20).background(.black).preferredColorScheme(.dark).foregroundStyle(Color.ice).tint(.apricot)
        #if os(macOS)
        .frame(width:440,height:540)
        #endif
    }
    private func section(_ title: String) -> some View {
        Text(title).font(.console(18)).foregroundStyle(Color.iris).padding(.top,6)
    }
}

private struct HorizonSetting: View {
    @ObservedObject var attitude: SkyAttitude
    var body: some View {
        Toggle("Auto-zero SKY when raised", isOn: Binding(
            get: { attitude.horizon.automatic }, set: { attitude.setAutomatic($0) }))
        Text("Hold the phone at your viewing angle for half a second when opening SKY. Turn this off for a flat reference. ZERO overrides either setting.")
            .font(.callout).foregroundStyle(Color.lilac)
    }
}
