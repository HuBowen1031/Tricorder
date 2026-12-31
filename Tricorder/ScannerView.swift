import SwiftUI

private final class DisplaySettings: ObservableObject {
    @Published var channel = Channel.total
    @Published var showDetails = false
    @Published var lidar = false
}

struct ScannerView: View {
    @StateObject private var scanner: SensorScanner
    @StateObject private var altimeter = AirportAltimeter()
    @Environment(\.scenePhase) private var phase
    @StateObject private var display: DisplaySettings
    private var instrument: Instrument { scanner.instrument }
    private var channel: Channel {
        instrument.channels.contains(display.channel) ? display.channel : instrument.channels[0]
    }

    init(preview: Bool = false, instrument: Instrument = .magnetic, lidar: Bool = false) {
        let settings = DisplaySettings()
        settings.lidar = lidar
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
                    if display.lidar {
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
        .onAppear { scanner.setActive(phase == .active && !display.lidar) }
        .onChange(of: phase) { _, value in scanner.setActive(value == .active && !display.lidar) }
        .onDisappear { scanner.setActive(false) }
        .modifier(AirportDialogs(altimeter: altimeter,
                                 active: instrument == .air && !display.lidar && scanner.problem == nil))
        .sheet(isPresented: $display.showDetails) {
            #if os(iOS)
            ScrollView { details }.background(.black)
            #else
            details
            #endif
        }
    }

    private var selector: some View {
        HStack(spacing: 4) {
            ForEach(Instrument.allCases) { option in
                tab(option.rawValue, title: option.title, selected: !display.lidar && option == instrument) {
                    display.channel = option.channels[0]
                    if option == instrument { scanner.reset() } else { scanner.select(option) }
                    display.lidar = false
                    scanner.setActive(phase == .active)
                }
            }
            tab("LIDAR", title: "LiDAR depth scanner", selected: display.lidar) {
                scanner.setActive(false)
                display.lidar = true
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
            if wide {
                selector.frame(maxWidth: 500)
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
            if display.lidar {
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
                Text("Only the selected instrument runs. Measurements stay in memory.").foregroundStyle(Color.lilac)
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
