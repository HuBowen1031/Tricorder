import SwiftUI
#if os(iOS)
import AVFoundation
#endif

private final class DisplaySettings: ObservableObject {
    @Published var channel = Channel.total
    @Published var showDetails = false
    enum Page { case sensors, lidar, sound, nav }
    @Published var page: Page = .sensors
    var lidar: Bool { page == .lidar }
}

struct ScannerView: View {
    @StateObject private var scanner: SensorScanner
    @StateObject private var nav = NavInstrument()
    @StateObject private var sound = SoundInstrument()
    @StateObject private var altimeter = AirportAltimeter()
    @Environment(\.scenePhase) private var phase
    @StateObject private var display: DisplaySettings
    private var instrument: Instrument { scanner.instrument }
    private var channel: Channel {
        instrument.channels.contains(display.channel) ? display.channel : instrument.channels[0]
    }

    init(preview: Bool = false, instrument: Instrument = .magnetic, lidar: Bool = false) {
        let settings = DisplaySettings()
        settings.page = lidar ? .lidar : .sensors
        _display = StateObject(wrappedValue: settings)
        _scanner = StateObject(wrappedValue: SensorScanner(instrument: instrument, preview: preview))
    }

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width >= 670
            let compact = wide && geo.size.height < 470
            let minimum: CGFloat = wide ? 236 : 450
            let reserved: CGFloat = (compact ? 114 : 142) + (wide ? 0 : 54)
            let height = max(minimum, geo.size.height - reserved)
            let dashboard = VStack(spacing: compact ? 5 : 10) {
                    masthead(wide: wide).frame(height: compact ? 44 : 50)
                    if !wide { selector }
                    if display.page == .nav {
                        NavView(nav: nav, wide: wide, compact: compact, height: height)
                    } else if display.page == .sound {
                        SoundView(sound: sound, wide: wide, compact: compact, height: height)
                    } else if display.lidar {
                        DepthView(wide: wide, compact: compact, height: height, showingHelp: display.showDetails)
                    } else {
                        let layout = wide ? AnyLayout(HStackLayout(spacing: 14)) : AnyLayout(VStackLayout(spacing: 5))
                        layout {
                            InstrumentFrame(primary: .apricot, secondary: .lilac, label: "01") {
                                measurement
                            }
                            InstrumentFrame(primary: .iris, secondary: .lilac, label: "02") {
                                history
                            }
                        }.frame(height: height)
                        controls.frame(height: compact ? 46 : 52)
                    }
                }
                .padding(.horizontal, 13)
                .padding(.vertical, compact ? 6 : 10)
                .frame(maxWidth: 1200)
                .frame(maxWidth: .infinity)
            if geo.size.height < minimum + reserved {
                ScrollView { dashboard }
            } else {
                dashboard
            }
        }
        .background(Color.black.ignoresSafeArea())
        .foregroundStyle(Color.ice)
        .onAppear { scanner.setActive(phase == .active && display.page == .sensors) }
        .onChange(of: phase) { _, value in
            scanner.setActive(value == .active && display.page == .sensors)
            if value == .background { sound.leave() }
            if display.page == .nav && value != .inactive { nav.setVisible(value == .active) }
        }
        .onDisappear { scanner.setActive(false); sound.leave(); nav.setVisible(false) }
        .onChange(of: display.page) { previous, next in
            if previous == .nav || next == .nav { nav.setVisible(next == .nav && phase == .active) }
        }
        .onChange(of: display.showDetails) { _, open in
            if open && display.page == .sound { sound.stopAudio() }
        }
        #if os(iOS)
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { event in
            if let type = event.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
               type == AVAudioSession.InterruptionType.began.rawValue { sound.stopAudio() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { event in
            if let reason = event.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
               reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue { sound.stopAudio() }
        }
        #endif
        .modifier(AirportDialogs(altimeter: altimeter,
                                 active: instrument == .air && display.page == .sensors && scanner.problem == nil))
        .modifier(NavDialogs(nav: nav, active: display.page == .nav))
        .sheet(isPresented: $display.showDetails) {
            #if os(iOS)
            ScrollView { details }.background(.black)
            #else
            details
            #endif
        }
    }

    private var selectedTab: String {
        switch display.page {
        case .sensors: instrument.rawValue
        case .lidar: "LIDAR"
        case .sound: "SOUND"
        case .nav: "NAV"
        }
    }

    private var selector: some View {
        GeometryReader { geo in
            let count = CGFloat(Instrument.allCases.count + 3)
            // Leave part of the next tab visible as a scrolling cue.
            let available = geo.size.width + 6
            let visible = available >= count * 78 ? count : max(3.4, floor(available / 78 - 0.4) + 0.4)
            let width = max(72, available / visible - 6)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Instrument.allCases) { option in
                            tab(option.rawValue, title: option.title, selected: selectedTab == option.rawValue) {
                                if display.page == .sound { sound.leave() }
                                display.channel = option.channels[0]
                                if option == instrument { scanner.reset() } else { scanner.select(option) }
                                display.page = .sensors
                                scanner.setActive(phase == .active)
                            }.frame(width: width).id(option.rawValue)
                        }
                        tab("LIDAR", title: "LiDAR depth scanner", selected: display.lidar) {
                            if display.page == .sound { sound.leave() }
                            scanner.setActive(false)
                            display.page = .lidar
                        }.frame(width: width).id("LIDAR")
                        tab("SOUND", title: "Sound", selected: display.page == .sound) {
                            scanner.setActive(false)
                            display.page = .sound
                        }.frame(width: width).id("SOUND")
                        tab(nav.tracking ? "● NAV" : "NAV", title: "Navigation", selected: display.page == .nav) {
                            if display.page == .sound { sound.leave() }
                            scanner.setActive(false)
                            display.page = .nav
                        }.frame(width: width).id("NAV")
                    }
                }
                .onChange(of: geo.size.width, initial: true) { _, _ in proxy.scrollTo(selectedTab, anchor: .center) }
                .onChange(of: selectedTab) { _, id in
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .center) }
                }
            }
        }.frame(height: 44)
    }

    private func tab(_ label: String, title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            if !selected { action() }
        } label: {
            Text(label)
                .font(.console(17)).lineLimit(1).minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity).frame(height: 35)
                .foregroundStyle(selected ? Color.black : Color.ice)
                .background(selected ? Color.apricot : Color.iris.opacity(0.24))
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .frame(height: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(title)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func masthead(wide: Bool) -> some View {
        HStack(spacing: 5) {
            Button { display.showDetails = true } label: {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle.fill").font(.system(size: 16))
                    Text("TR-01").font(.console(17))
                }.foregroundStyle(.black).padding(.horizontal, 12)
                    .frame(height: 32).background(Color.lilac, in: Capsule())
                    .frame(minHeight: 44).contentShape(Rectangle())
            }.fixedSize().accessibilityLabel("About this scanner").buttonStyle(.plain)
            if nav.tracking && display.page != .nav {
                Button {
                    if display.page == .sound { sound.leave() }
                    scanner.setActive(false)
                    display.page = .nav
                } label: {
                    Text("● NAV").font(.console(15)).foregroundStyle(Color.melon).frame(minWidth:44,minHeight:44)
                }.buttonStyle(.plain).accessibilityLabel("Tracking active. Return to navigation")
            }
            if wide {
                selector.frame(maxWidth: 620)
            }
            Rectangle().fill(Color.iris).frame(minWidth: 8, maxWidth: wide ? 100 : nil).frame(height: 13)
            Rectangle().fill(Color.melon).frame(width: 16, height: 13)
            Text("TRICORDER").font(.console(39)).tracking(0.5).lineLimit(1)
                .foregroundStyle(Color.apricot).minimumScaleFactor(0.7).layoutPriority(1)
        }
    }

    private var measurement: some View {
        let sample = scanner.latest
        return VStack(spacing: 4) {
            HStack(spacing: 6) {
                Text(instrument.title).font(.console(23)).foregroundStyle(Color.apricot)
                Spacer(minLength: 0)
                HStack(spacing: 4) {
                    Circle().fill(scanner.paused ? Color.melon : Color.lilac).frame(width: 7, height: 7)
                    Text(scanner.paused ? (scanner.demo ? "DEMO · HOLD" : "HOLD") : scanner.status)
                        .font(.console(15)).foregroundStyle(Color.lilac)
                }
            }.lineLimit(1).minimumScaleFactor(0.6)
            if let problem = scanner.problem {
                Spacer()
                Text(problem).font(.body).multilineTextAlignment(.center)
                Spacer()
                Button("Use demo readings") { scanner.useDemo() }
                    .buttonStyle(.borderedProminent).tint(Color.iris)
            } else if instrument == .air {
                HStack(spacing: 12) {
                    readout(.pressure, caption: "LOCAL PRESSURE", size: 50)
                    Rectangle().fill(Color.lilac.opacity(0.5)).frame(width: 1, height: 48)
                    readout(.height, caption: "HEIGHT CHANGE", size: 46)
                }.frame(maxHeight: .infinity)
                AirportControls(altimeter: altimeter, pressure: sample?.value(.pressure),
                                demo: scanner.demo, reset: scanner.reset)
            } else {
                HStack(spacing: 6) {
                    readout(instrument.channels[0], caption: instrument.caption, size: 75)
                    VectorScope(sample: sample?.projection, instrument: instrument).frame(maxWidth: .infinity)
                }.frame(maxHeight: .infinity)
                if sample == nil {
                    Text(instrument == .magnetic ? "Move the phone slowly in a figure eight." : "Waiting for a reading…")
                        .font(.callout).foregroundStyle(Color.lilac).minimumScaleFactor(0.75)
                } else {
                    HStack(spacing: 5) {
                        ForEach(Array(instrument.channels.dropFirst())) { axis in
                            HStack(spacing: 4) {
                                Text(axis.rawValue).foregroundStyle(.black)
                                    .padding(.horizontal, 5).frame(minWidth: 23, minHeight: 25).background(axis.tint)
                                Text(instrument.format(sample?.value(axis))).foregroundStyle(axis.tint).monospacedDigit()
                            }
                            .font(.console(19)).lineLimit(1).minimumScaleFactor(0.55)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityElement(children: .combine)
                        }
                    }.padding(.vertical, 5)
                }
            }
        }.padding(.leading, 3)
    }

    private func readout(_ metric: Channel, caption: String, size: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .lastTextBaseline, spacing: 4) {
                Text(instrument.format(scanner.latest?.value(metric))).font(.console(size)).monospacedDigit()
                Text(instrument.unit(metric)).font(.console(size < 60 ? 18 : 25)).foregroundStyle(metric.tint)
            }.lineLimit(1).minimumScaleFactor(0.38)
            Text(caption).font(.console(15)).tracking(0.8)
                .foregroundStyle(Color.lilac).lineLimit(1).minimumScaleFactor(0.68)
        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }

    private var history: some View {
        let points = scanner.plot(channel)
        let values = points.map(\.value)
        return VStack(spacing: 6) {
            HStack {
                Text("HISTORY").font(.console(22)).foregroundStyle(Color.iris)
                Spacer()
                Text("\(Int(instrument.window)) S  /  \(instrument.unit(channel))").font(.console(16)).foregroundStyle(Color.lilac)
            }
            HistoryPlot(points: points, instrument: instrument, channel: channel)
            HStack {
                Text("MIN  " + instrument.format(values.min()))
                Spacer()
                Text("MAX  " + instrument.format(values.max()))
            }.font(.console(15)).foregroundStyle(channel.tint).monospacedDigit()
            HStack(spacing: 4) {
                ForEach(instrument.channels) { axis in
                    Button { display.channel = axis } label: {
                        Text(axis.rawValue).font(.console(18))
                            .foregroundStyle(axis == channel ? .black : axis.tint)
                            .frame(maxWidth: .infinity).frame(height: 34)
                            .background(axis == channel ? axis.tint : axis.tint.opacity(0.17), in: Capsule())
                            .overlay(Capsule().stroke(axis.tint, lineWidth: 1.3))
                            .frame(height: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel(axis == .total ? instrument.caption : axis.rawValue)
                        .accessibilityAddTraits(axis == channel ? .isSelected : [])
                }
            }
        }.padding(.leading, 3)
    }

    private var controls: some View {
        HStack(spacing: 6) {
            Button { scanner.reset() } label: {
                Label(scanner.problem == nil ? "RESET" : "RETRY", systemImage: "arrow.counterclockwise")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.lilac, in: Capsule())
            }
            Button { scanner.toggle() } label: {
                Label(scanner.paused ? "RESUME" : "PAUSE", systemImage: scanner.paused ? "play.fill" : "pause.fill")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.apricot, in: Capsule())
            }.disabled(scanner.problem != nil)
        }.foregroundStyle(.black).font(.console(20)).buttonStyle(.plain)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 16) {
            if display.page == .nav {
                Text("TR-01  /  NAV").font(.console(25)).foregroundStyle(Color.apricot)
                Text("Choose Hikes → New Hike or start with Locate and Track. The flag saves a mark. Tracking continues when locked. Stop pauses recording. Resume starts another part. Hikes lets you finish, rename, reopen and delete individual hikes.")
                Text("After stopping, choose Hikes → Retrace to follow a saved part offline. Follow the mint line. The arrow indicates the next point. Remaining distance follows the path to this part’s start. HDG / N UP changes the map orientation.")
                Text("At a crossing, tap Choose Leg and check the time and distance. Guidance stops at a gap and pauses off trail or with a poor fix.")
                Text("For a single point, choose Hikes → Saved marks → Direct bearing. The orange dashed line points straight to the mark and can cross obstacles. Tap the pencil beside a mark to name it.")
                Text("TN / MN changes true or magnetic reference. The white arrow points along the top edge of the screen. Without true heading the map stays north-up. Outer and inner rings show the selected range and half range.")
                Text("Tap 2D for a 3D window. Map shows roads, places and available 3D buildings. Terrain shows points coloured by elevation. City plots walls and roofs using listed or estimated heights. Drag the crosshair over a building footprint to read its height. The compass tilts with the view. Ticks mark 5° steps and the orange dot shows the target bearing. Drag down to see ahead, pinch to zoom, and tap Center to return to your position. Relief changes the displayed height scale. Choose 1× for true relief.")
                Text("GND / SKY adds the phone horizon, ground speed in knots, altitude in feet and estimated vertical speed. For exploration only. Do not use for flight.")
                Text("Hold the phone steady at your viewing angle for half a second when SKY opens. ZERO sets a manual reference. RESET restores auto-zero, or a flat reference if auto-zero is off in Setup.")
                Text("In Setup, choose Mapzen (default) or Copernicus DEM without a token. Cesium ion needs a read-only token. Use 3D smoothing to soften spikes. Colours and Ground still show the original elevations.")
                Text("Choose Offline trail only before Locate to disable online layers. Setup also controls MapKit and mainland China alignment. Online maps and terrain need connectivity. Carry a backup on hikes.").foregroundStyle(Color.lilac)
            } else if display.page == .sound {
                Text("TR-01  /  SOUND").font(.console(25)).foregroundStyle(Color.apricot)
                Text("Tap Listen for live analysis. Hold stops the microphone and keeps the last reading. Pitch estimates a single steady note from 50 to 1500 Hz. A4 is 440 Hz. The spectrum shows the strongest frequencies, including harmonics.")
                Text("RMS and peak use dBFS, relative to digital full scale. They depend on microphone gain and cannot measure calibrated room loudness in dB SPL.").foregroundStyle(Color.lilac)
                Text("In Voice, choose the spoken language, record, then stop to save and transcribe. A language model may need to download first. Speech stays on this device. Tap a timestamp to play from there. Choose another language and tap Transcribe to try again.")
                Text("Leaving Sound, opening help, or backgrounding stops capture. Interrupted recordings are saved without automatic transcription. Use the recordings menu to reopen them.")
            } else if display.lidar {
                Text("TR-01  /  LIDAR").font(.console(25)).foregroundStyle(Color.apricot)
                Text("Aim the rear sensor at a surface. Tap a point for its range from the camera. Warm colors indicate nearby surfaces. Dark blue indicates farther surfaces. Black areas have no reliable reading.")
                Text("Freeze the map and tap A and B to estimate their straight-line separation in 3D. A third tap starts again. Clear removes the markers. Resume restarts the sensor.")
                Text("Tap the purple 3D bar to hold a point cloud. Tap Resume for live 3D or Freeze to hold it again. Drag to orbit, pinch to zoom and use Reset View to recenter. Tap 2D to see the same scan on the map.")
                #if os(iOS)
                if #available(iOS 18, *) {
                    Text("In LIVE, lightly double-press Camera Control to choose View or 3D Zoom, then slide to adjust. Click to save the plot to Photos. The volume buttons can also trigger the shutter.")
                }
                #endif
                Text("Stop Device Hub screen sharing if the scan stays flat or blank. Glass, dark surfaces, edges and direct sunlight can produce poor readings. These measurements are estimates. Tricorder does not record camera photos or upload scans.").foregroundStyle(Color.lilac)
            } else {
                Text("TR-01  /  " + instrument.title).font(.console(25)).foregroundStyle(Color.apricot)
                if scanner.demo {
                    Text("DEMO · Generated readings. No sensor is in use.").foregroundStyle(Color.melon)
                }
                Text(instrument.explanation)
                if instrument == .air {
                    Text("Get Height uses a nearby airport’s NOAA METAR altimeter setting (QNH) and this phone’s pressure to estimate altitude above mean sea level (MSL). The time marked Z is the UTC observation time. Reports expire after two hours.")
                    Text("The lookup sends the airport code only. Temperature, distance and changing weather can affect the estimate. Do not use for flight navigation.").foregroundStyle(Color.lilac)
                }
                if instrument != .air && instrument != .level {
                    Text("ALL plots the magnitude. X, Y and Z follow the phone’s axes. The dot shows the X and Y projection." +
                         (instrument == .rotation ? " The scope uses a minimum range of 15°/s to reduce jitter." : ""))
                }
                Text("The graph shows up to \(Int(instrument.window)) seconds of active scanning. Reset and switching instruments both begin a new trace.")
                Text("Motion and pressure readings stay in memory. An active NAV track keeps recording until you stop it.").foregroundStyle(Color.lilac)
                #if os(iOS) && !targetEnvironment(simulator)
                if scanner.demo {
                    Button("Retry live sensor") { scanner.retrySensor(); display.showDetails = false }
                }
                #endif
            }
            Button("DONE") { display.showDetails = false }
                .font(.console(20)).buttonStyle(.borderedProminent).tint(Color.apricot).foregroundStyle(.black)
        }.padding(25).frame(maxWidth: 480)
            .background(.black).preferredColorScheme(.dark)
            #if os(iOS)
            .presentationDetents([.large])
            #endif
    }
}
