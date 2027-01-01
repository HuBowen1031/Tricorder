import Combine
import SwiftUI

// Like AIR, keep a live draft for the native alert's Save action.
@MainActor
private final class HikeNamePrompt: ObservableObject {
    enum Edit: Equatable {
        case create, rename, mark(Int)

        var heading: String {
            switch self {
            case .create: return "New hike"
            case .rename: return "Rename hike"
            case .mark(let number): return "Name mark M\(number)"
            }
        }
    }

    @Published private(set) var edit: Edit = .create
    @Published var input = ""
    @Published var presented = false

    func present(_ edit: Edit, name: String = "") {
        self.edit = edit
        input = name
        presented = true
    }

    func submit(to nav: NavInstrument) {
        switch edit {
        case .create: nav.newHike(input)
        case .rename:
            guard !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                nav.error = "Enter a name for the hike."
                return
            }
            nav.updateHike(name: input)
        case .mark(let number): nav.renameMark(number, to: input)
        }
    }
}

struct HikeLibrary: View {
    @ObservedObject var nav: NavInstrument
    @StateObject private var prompt = HikeNamePrompt()
    @State private var deleting = false

    var body: some View {
        library
            .padding(20).background(.black).preferredColorScheme(.dark).foregroundStyle(Color.ice).tint(.apricot)
            #if os(macOS)
            .frame(width: 450, height: 620)
            #endif
            .alert(prompt.edit.heading, isPresented: $prompt.presented) {
                TextField("Name", text: $prompt.input).autocorrectionDisabled()
                Button("Cancel", role: .cancel) {}
                Button(prompt.edit == .create ? "Create" : "Save") { prompt.submit(to: nav) }
            } message: {
                switch prompt.edit {
                case .create: Text("Leave blank to use the date.")
                case .rename: Text("Enter a new name for this hike.")
                case .mark: Text("Up to 36 characters. Leave blank to keep only the number.")
                }
            }
    }

    private var library: some View {
        VStack(spacing: 14) {
            HStack {
                Text("NAV   /   HIKES").font(.console(26)).foregroundStyle(Color.apricot)
                Spacer()
                Button("Done") { nav.showingHikes = false }.buttonStyle(.borderedProminent)
                    .tint(.lilac).foregroundStyle(.black)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if nav.error != nil || !nav.archiveReady {
                        Text(nav.error ?? "Saved hikes are unavailable.").foregroundStyle(Color.melon)
                        Button(nav.archiveReady ? "Dismiss" : "Retry") {
                            nav.error = nil
                            if !nav.archiveReady { nav.loadHikes() }
                        }
                    }
                    if nav.archiveReady {
                        if let hike = nav.hike { selected(hike) }
                        if !nav.tracking && nav.retrace == nil {
                            Button {
                                prompt.present(.create)
                            } label: {
                                Label("NEW HIKE", systemImage: "plus").font(.console(18))
                                    .frame(maxWidth: .infinity, minHeight: 44)
                                    .background(Color.lilac, in: Capsule()).foregroundStyle(.black)
                            }.buttonStyle(.plain)
                            if nav.archive.hikes.isEmpty {
                                Text("Name a hike here, or tap Track on the map to start one with today's date. Your trails and marks stay on this device.")
                                    .foregroundStyle(Color.lilac)
                            } else if nav.archive.hikes.contains(where: { $0.id != nav.hike?.id }) {
                                Text("OPEN SAVED HIKE").font(.console(17)).foregroundStyle(Color.iris)
                                ForEach(nav.archive.hikes) { hike in
                                    if hike.id != nav.hike?.id {
                                        Button { nav.openHike(hike.id) } label: {
                                            HStack {
                                                VStack(alignment: .leading, spacing: 4) {
                                                    Text(hike.name).font(.headline).foregroundStyle(Color.ice)
                                                    Text(hike.created.formatted(date:.abbreviated,time:.shortened))
                                                    Text(NavPrint.length(hike.distance) + "  •  " + marks(hike.marks) + "  •  " +
                                                         (hike.finished ? "Finished" : hike.points == 0 ? "Ready" : "Paused"))
                                                }
                                                Spacer()
                                                Image(systemName: "chevron.right")
                                            }.foregroundStyle(Color.lilac).contentShape(Rectangle())
                                        }.buttonStyle(.plain)
                                        Divider()
                                    }
                                }
                            }
                        }
                    }
                }.font(.system(size:15)).frame(maxWidth:.infinity, alignment:.leading)
            }.id(nav.hike?.id)
        }
        .alert("Delete this hike?", isPresented: $deleting) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { nav.deleteHike() }
        } message: {
            Text("This permanently removes “\(nav.hike?.name ?? "")” and its marks from this device.")
        }
    }

    private func marks(_ count: Int) -> String { count == 1 ? "1 mark" : "\(count) marks" }

    @ViewBuilder private func selected(_ hike: Hike) -> some View {
        let trail = nav.trail
        let legs = nav.parts
        HStack {
            Text(hike.name).font(.title2.bold()).foregroundStyle(Color.ice)
            Spacer()
            if nav.retrace == nil {
                Button {
                    prompt.present(.rename, name: hike.name)
                } label: {
                    Image(systemName: "pencil").frame(width: 40, height: 36)
                }.accessibilityLabel("Rename hike")
            }
        }
        Text(hike.created.formatted(date:.abbreviated,time:.shortened) + "  •  " +
             (nav.tracking ? "Recording" : hike.finished ? "Finished" : trail.samples.isEmpty ? "Ready" : "Paused"))
            .foregroundStyle(Color.lilac)
        if !trail.samples.isEmpty || !trail.marks.isEmpty {
            TrailOverview(trail: trail, selected: nav.retrace?.leg, fix: nav.current ? nav.fix : nil)
                .frame(height: 164)
            Text(NavPrint.length(trail.distance) + "   •   " +
                 (trail.samples.count == 1 ? "1 point" : "\(trail.samples.count) points") + "   •   " + marks(trail.marks.count))
                .monospacedDigit()
            if trail.samples.count > 1 { stats(trail.stats) }
            if !trail.marks.isEmpty {
                DisclosureGroup(nav.retrace == nil ? "Saved marks · Direct bearing" : "Saved marks") {
                    ForEach(trail.marks, id: \.mark) { point in
                        if let id = point.mark {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(nav.markName(id)).foregroundStyle(Color.apricot)
                                    Text(String(format: "%.5f, %.5f", point.point.lat, point.point.lon))
                                        .textSelection(.enabled).monospacedDigit()
                                    if nav.current, let here = nav.fix {
                                        Text("Direct distance  " + NavPrint.length(here.point.vector(to: point.point).meters))
                                            .foregroundStyle(Color.lilac)
                                    }
                                    if nav.retrace == nil {
                                        Button {
                                            nav.showBearing(toMark: id)
                                        } label: {
                                            Label("Direct bearing to M\(id)", systemImage: "location.fill")
                                                .frame(minHeight: 32)
                                        }.buttonStyle(.bordered)
                                    }
                                }
                                Spacer()
                                if nav.retrace == nil {
                                    Button {
                                        prompt.present(.mark(id), name: hike.markNames?[id] ?? "")
                                    } label: {
                                        Image(systemName: "pencil").frame(width: 40, height: 40)
                                    }.accessibilityLabel("Name mark M\(id)")
                                }
                            }.padding(.vertical, 5)
                        }
                    }
                }
            }
        }
        if trail.unreadableRows > 0 {
            Text("Skipped \(trail.unreadableRows) unreadable records. Check the route for gaps.").foregroundStyle(Color.melon)
        }
        if nav.tracking {
            Button("Stop tracking") { nav.stop() }.buttonStyle(.bordered)
            Text("Stop before retracing or opening another hike.").foregroundStyle(Color.lilac)
        } else if let route = nav.retrace {
            Text(nav.returnTitle).font(.console(20)).foregroundStyle(Color.mint)
            switch nav.returnState {
            case .choose:
                Text("Confirm your position on the outward trail. Choose by the time you passed it and the distance back to this part’s start.")
                ForEach(route.choices.reversed()) { choice in
                    let time = nav.trail.samples[choice.id].date.formatted(date: .omitted, time: .standard)
                    Button(time + "  •  " + NavPrint.length(choice.remaining) + " remaining") {
                        nav.chooseReturn(choice)
                    }.buttonStyle(.bordered)
                }
            case .gap:
                Text("The recording breaks here. No connecting path was saved. Select another part only when you know where you are.")
                if let prior = legs.last(where: { $0.id < route.leg.id }) {
                    Button("Select part \(prior.id + 1) offline") { nav.startRetrace(prior) }.buttonStyle(.bordered)
                }
            case .offTrail:
                Text("You are away from the saved trail. Check the overview and your surroundings. Guidance resumes near the trail.")
            case .waiting:
                Text("Waiting for a recent location with accuracy of 25 m or better. Check Precise Location if needed.")
            case .arrived:
                Text("You are near the recorded start. Check your surroundings.")
            case .following:
                Text("Follow the mint path. NEXT points a short distance ahead on that path. The distance remaining is for this part only.")
            }
            Button("End retrace") { nav.endRetrace() }.buttonStyle(.bordered)
        } else {
            if !legs.isEmpty {
                Text("RETRACE OFFLINE").font(.console(18)).foregroundStyle(Color.mint)
                if legs.count > 1 || legs[0].id > 0 {
                    Text("Choose a continuous part. Guidance stops at gaps.").foregroundStyle(Color.lilac)
                }
                ForEach(legs.reversed()) { leg in
                    Button { nav.startRetrace(leg) } label: {
                        HStack {
                            Image(systemName: "arrow.uturn.backward")
                            Text("Retrace part \(leg.id + 1)")
                            Spacer()
                            Text(leg.date.formatted(date:.omitted,time:.shortened))
                            Text(NavPrint.length(leg.length))
                        }.font(.subheadline.weight(.semibold)).foregroundStyle(.black)
                            .padding(.horizontal,14).frame(minHeight:46).background(Color.mint, in:Capsule())
                    }.buttonStyle(.plain)
                }
                Text("Follow the recorded path in reverse. No online layers or changes to the saved hike.").foregroundStyle(Color.lilac)
            } else {
                Text(trail.marks.isEmpty ? "Record a stretch of trail to enable Retrace." :
                     "Open Saved marks for a straight-line bearing. Retrace needs a continuous recorded trail.").foregroundStyle(Color.lilac)
                if !hike.finished {
                    Button(nav.current ? "Start tracking" : "Locate on map") {
                        if nav.current { nav.toggleTracking() } else { nav.request() }
                        nav.showingHikes = false
                    }.buttonStyle(.bordered)
                }
            }
            HStack {
                if hike.finished {
                    Button("Reopen for tracking") { nav.updateHike(finished: false) }
                } else if !trail.samples.isEmpty || !trail.marks.isEmpty {
                    Button("Finish hike") { nav.updateHike(finished: true) }
                }
                Spacer()
                Button("Delete…", role:.destructive) { deleting = true }.tint(.melon)
            }.buttonStyle(.bordered)
            Divider()
        }
    }

    private func stats(_ data: HikeStats) -> some View {
        let t = Int(data.seconds)
        let elapsed = String(format: "%d:%02d:%02d", t/3600, t/60 % 60, t % 60)
        return HStack(spacing: 8) {
            value("TRACK TIME", elapsed)
            value("EST. ASCENT", data.hasElevation ? NavPrint.length(data.ascent) : "—")
            value("EST. DESCENT", data.hasElevation ? NavPrint.length(data.descent) : "—")
        }.padding(.vertical, 8).background(Color.iris.opacity(0.11),in:RoundedRectangle(cornerRadius:12))
    }

    private func value(_ label: String, _ text: String) -> some View {
        VStack(spacing: 2) {
            Text(label).font(.console(13)).foregroundStyle(Color.lilac)
            Text(text).font(.console(19)).foregroundStyle(Color.ice)
        }.lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: .infinity)
    }
}

// North-up, fitted to the whole saved hike, independent of GPS and online maps.
private struct TrailOverview: View {
    let trail: Trail
    let selected: TrailLeg?
    let fix: NavFix?

    var body: some View {
        Canvas { context, size in
            guard let origin = trail.samples.first?.point ?? trail.marks.first?.point else { return }
            let points = trail.samples.map { $0.point.relative(to: origin) }
            let marks = trail.marks.map { $0.point.relative(to: origin) }
            var lo = SIMD2<Double>.zero, hi = lo
            for v in points + marks {
                lo = SIMD2(min(lo.x,v.x),min(lo.y,v.y))
                hi = SIMD2(max(hi.x,v.x),max(hi.y,v.y))
            }
            let middle = (lo + hi) / 2
            let scale = min((size.width-58)/max(10,hi.x-lo.x), (size.height-40)/max(10,hi.y-lo.y))
            func position(_ v: SIMD2<Double>) -> CGPoint {
                CGPoint(x:size.width/2 + (v.x-middle.x)*scale, y:size.height/2 - (v.y-middle.y)*scale)
            }
            var route = Path()
            for i in points.indices {
                let pt = position(points[i])
                if i == 0 || trail.samples[i].newSegment { route.move(to: pt) }
                else { route.addLine(to: pt) }
            }
            context.stroke(route, with:.color(.melon), lineWidth:3)
            if let selected {
                var path = Path()
                path.addLines(selected.points.indices.map { position(points[$0]) })
                context.stroke(path, with:.color(.mint), lineWidth:3)
            }
            func dot(_ v: SIMD2<Double>, _ tint: Color, _ r: Double) {
                let p = position(v)
                let pin = Path(ellipseIn:CGRect(x:p.x-r,y:p.y-r,width:r*2,height:r*2))
                context.stroke(pin, with:.color(.black), lineWidth:3)
                context.fill(pin, with:.color(tint))
            }
            for mark in marks { dot(mark, .apricot, 4) }
            if let first = points.first { dot(first, .mint, 6) }
            if let last = points.last { dot(last, .melon, 4) }
            if let fix { dot(fix.point.relative(to: origin), .ice, 4) }
            context.draw(Text("N ↑").font(.console(13)).foregroundColor(.lilac),at:CGPoint(x:22,y:16))
        }.background(Color.iris.opacity(0.12), in:RoundedRectangle(cornerRadius:14)).clipped()
        .accessibilityLabel("Saved trail overview, north up")
    }
}
