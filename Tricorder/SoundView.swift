import SwiftUI

struct SoundView: View {
    @ObservedObject var sound: SoundInstrument
    let wide: Bool
    let compact: Bool
    let height: CGFloat

    var body: some View {
        let gap: CGFloat = compact ? 5 : 10
        let layout = wide ? AnyLayout(HStackLayout(spacing: 14)) : AnyLayout(VStackLayout(spacing: 5))
        VStack(spacing: gap) {
            VStack(spacing: 5) {
                HStack(spacing: 6) {
                    modeButton(.acoustic, "ACOUSTICS", "waveform")
                    modeButton(.voice, "VOICE", "mic.fill")
                }.frame(height: 44)
                layout {
                    InstrumentFrame(primary: .apricot, secondary: .lilac, label: "01") {
                        if sound.mode == .acoustic {
                            AcousticPanel(sound: sound)
                        } else {
                            RecorderPanel(sound: sound)
                        }
                    }
                    InstrumentFrame(primary: .iris, secondary: .lilac, label: "02") {
                        if sound.mode == .acoustic {
                            SpectrumPanel(reading: sound.reading)
                        } else {
                            TranscriptPanel(sound: sound)
                        }
                    }
                }
            }.frame(height: height)
            HStack(spacing: 7) {
                if sound.mode == .acoustic {
                    action("RESET PEAK", "arrow.counterclockwise", .lilac, sound.resetPeak)
                    action(sound.listening ? "HOLD" : "LISTEN", sound.listening ? "pause.fill" : "waveform",
                           .apricot) {
                        if sound.listening { sound.stopAudio() } else { sound.requestInput() }
                    }
                } else {
                    action(sound.playing ? "PAUSE" : "PLAY", sound.playing ? "pause.fill" : "play.fill",
                           .lilac, sound.playOrPause)
                        .disabled(sound.recording || sound.clip == nil)
                        .opacity(sound.recording || sound.clip == nil ? 0.45 : 1)
                    action(sound.recording ? "STOP" : "RECORD", sound.recording ? "stop.fill" : "record.circle",
                           .melon) {
                        if sound.recording { sound.stopAudio(transcribe: true) } else { sound.requestInput() }
                    }
                }
            }
            .frame(height: compact ? 46 : 52)
            .disabled(sound.startingAudio)
        }
        .alert("Sound", isPresented: Binding(get: { sound.errorMessage != nil },
                                              set: { if !$0 { sound.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(sound.errorMessage ?? "") }
        .alert("Delete this recording?", isPresented: $sound.confirmDelete) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { sound.deleteSelected() }
        } message: { Text("This removes the audio and its transcript from this device.") }
    }

    private func modeButton(_ mode: SoundInstrument.Mode, _ title: String, _ symbol: String) -> some View {
        let selected = sound.mode == mode
        return Button { sound.selectMode(mode) } label: {
            Label(title, systemImage: symbol).font(.console(17))
                .frame(maxWidth: .infinity).frame(height: 35)
                .background(selected ? Color.iris : Color.iris.opacity(0.17), in: Capsule())
                .foregroundStyle(selected ? .black : Color.lilac)
                .frame(height: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func action(_ title: String, _ symbol: String, _ tint: Color, _ perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Label(title, systemImage: symbol).font(.console(19)).foregroundStyle(.black)
                .lineLimit(1).minimumScaleFactor(0.67)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(tint, in: Capsule())
        }.buttonStyle(.plain)
    }
}

private struct SignalMeter: View {
    let level: Float
    let peak: Float
    var body: some View {
        Canvas { context, size in
            let step = size.width / 40
            for index in 0..<40 {
                let threshold = Float(index - 39) * 1.5
                let color: Color = index > 35 ? .melon : index > 28 ? .apricot : .iris
                let held = peak >= threshold && (index == 39 || peak < threshold + 1.5)
                let rect = CGRect(x: step * CGFloat(index), y: 0, width: max(1, step - 1.5), height: size.height)
                context.fill(Path(rect), with: .color(held ? .white : color.opacity(level >= threshold ? 1 : 0.24)))
            }
        }.frame(height: 12)
    }
}

private struct AcousticPanel: View {
    @ObservedObject var sound: SoundInstrument
    private var reading: AcousticReading { sound.reading }

    var body: some View {
        GeometryReader { geo in
            let small = geo.size.height < 190
            let hasData = reading.sampleRate > 0
            VStack(spacing: small ? 3 : 6) {
                HStack {
                    Text("SOUND  /  SIGNAL").font(.console(20)).foregroundStyle(Color.apricot)
                    Spacer()
                    Text(sound.listening ? "LIVE" : hasData ? "HOLD" : "READY")
                        .font(.console(15)).foregroundStyle(Color.lilac)
                }
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(reading.note?.name ?? "—").font(.console(small ? 34 : 48)).foregroundStyle(Color.apricot)
                        Text(reading.note.map { String(format: "%+d CENTS", $0.cents) } ?? "NOTE")
                            .font(.console(13)).foregroundStyle(Color.lilac)
                    }
                    Spacer(minLength: 0)
                    value(reading.frequency, "PITCH  /  Hz", small)
                    Spacer(minLength: 0)
                    value(hasData ? reading.level : nil, "RMS  /  dBFS", small)
                }
                SignalMeter(level: reading.level, peak: sound.peakHold)
                HStack {
                    Text("−60")
                    Spacer()
                    Text(sound.peakHold > -100 ? String(format: "PEAK  %.1f dBFS", sound.peakHold) : "PEAK  — dBFS")
                        .foregroundStyle(sound.peakHold >= -0.5 ? Color.melon : .lilac)
                    Spacer()
                    Text("0")
                }.font(.console(13)).foregroundStyle(Color.lilac)
                Canvas { ctx, size in
                    let mid = size.height / 2
                    let samples = reading.waveform
                    var line = Path()
                    line.move(to: CGPoint(x: 0, y: mid))
                    line.addLine(to: CGPoint(x: size.width, y: mid))
                    ctx.stroke(line, with: .color(.iris.opacity(0.4)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    guard samples.count > 1 else { return }
                    var wave = Path()
                    for (i, value) in samples.enumerated() {
                        let p = CGPoint(x: size.width * CGFloat(i) / CGFloat(samples.count - 1),
                                        y: mid - CGFloat(value) * mid * 0.94)
                        if i == 0 { wave.move(to: p) } else { wave.addLine(to: p) }
                    }
                    ctx.stroke(wave, with: .color(.apricot), lineWidth: 1.3)
                }
                .overlay {
                    if !hasData && !sound.listening {
                        Text("TAP LISTEN TO START").font(.console(14)).foregroundStyle(Color.lilac)
                            .padding(.horizontal, 6).background(.black)
                    }
                }
                if !small {
                    HStack {
                        Text("WAVEFORM   /   25 ms")
                        Spacer()
                        Text(hasData ? String(format: "%.1f kHz", reading.sampleRate / 1000) : "AUTO GAIN")
                    }.font(.console(13)).foregroundStyle(Color.lilac)
                }
            }.lineLimit(1).minimumScaleFactor(0.55).frame(width: geo.size.width, height: geo.size.height)
        }
    }

    private func value(_ value: Float?, _ title: String, _ small: Bool) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(value.map { String(format: "%.1f", $0) } ?? "—")
                .font(.console(small ? 28 : 37)).monospacedDigit()
            Text(title).font(.console(13)).foregroundStyle(Color.lilac)
        }
    }
}

private struct SpectrumPanel: View {
    let reading: AcousticReading

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Text("SPECTRUM").font(.console(20)).foregroundStyle(Color.iris)
                Spacer()
                Text(reading.strongest.map { String(format: "MAX  %.1f Hz", $0) } ?? "30 Hz – 16 kHz")
                    .foregroundStyle(Color.apricot).font(.console(16))
            }.lineLimit(1).minimumScaleFactor(0.65)
            Canvas { ctx, size in
                let w = size.width - 30
                let h = size.height - 27
                guard w > 1, h > 1 else { return }
                let axis = Color.lilac
                for value in [0, 24, 48, 72, 96] {
                    let y = 8 + h * CGFloat(value) / 96
                    ctx.fill(Path(CGRect(x: 30, y: y, width: w, height: 1)), with: .color(axis.opacity(0.22)))
                    ctx.draw(Text(String(-value)).font(.console(12)).foregroundColor(axis),
                             at: CGPoint(x: 23, y: y), anchor: .trailing)
                }
                for (f, label) in [(30,"30"),(100,"100"),(300,"300"),(1000,"1k"),(3000,"3k"),(10000,"10k")] {
                    let fraction = log(Double(f) / 30) / log(16000.0 / 30)
                    let x = 30 + w * fraction
                    ctx.fill(Path(CGRect(x: x, y: 8, width: 1, height: h)), with: .color(axis.opacity(0.15)))
                    ctx.draw(Text(label).font(.console(12)).foregroundColor(axis),
                             at: CGPoint(x: x, y: size.height - 7))
                }
                let step = w / CGFloat(AcousticAnalyzer.bands)
                let gradient = Gradient(colors: [.melon, .apricot, .lilac, .iris])
                for (i, db) in reading.spectrum.enumerated() {
                    let bar = h * CGFloat(min(1, max(0, (db + 96) / 96)))
                    let rect = CGRect(x: 30 + step * CGFloat(i), y: h + 8 - bar, width: max(1, step - 1), height: bar)
                    ctx.fill(Path(rect), with: .linearGradient(gradient, startPoint: CGPoint(x: 0, y: 8),
                                                               endPoint: CGPoint(x: 0, y: 8 + h)))
                }
            }.accessibilityLabel("Frequency spectrum")
            HStack {
                Text("dBFS")
                Spacer()
                Text("LOG FREQUENCY  /  Hz")
            }.font(.console(13)).foregroundStyle(Color.lilac)
        }
    }
}

private struct RecorderPanel: View {
    @ObservedObject var sound: SoundInstrument
    @State private var exporting: VoiceClip?

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 5) {
                Text("VOICE LOG").font(.console(20)).foregroundStyle(Color.apricot)
                Spacer()
                Menu {
                    ForEach(VoiceLanguage.choices, id: \.0) { item in
                        Button {
                            sound.language = item.0
                        } label: {
                            if sound.language == item.0 { Label(item.1, systemImage: "checkmark") }
                            else { Text(item.1) }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "globe")
                        Text(sound.language.uppercased()).font(.console(15))
                        Image(systemName: "chevron.down").font(.caption)
                    }.foregroundStyle(Color.lilac).frame(minHeight: 32)
                }.menuStyle(.borderlessButton).fixedSize().disabled(sound.recording || sound.progress != nil)
                .accessibilityLabel("Transcription language, " + sound.language)
            }
            Spacer(minLength: 0)
            HStack(alignment: .lastTextBaseline) {
                Text(VoiceClip.clock(sound.position)).font(.console(43)).monospacedDigit()
                if sound.recording {
                    Text(sound.recordingChannels == 2 ? "● REC  /  STEREO" : "● REC  /  MONO")
                        .font(.console(18)).foregroundStyle(Color.melon)
                } else if let clip = sound.clip {
                    Text("/ " + VoiceClip.clock(clip.duration)).font(.console(18)).foregroundStyle(Color.lilac)
                }
                Spacer(minLength: 0)
                if !sound.recording, let clip = sound.clip {
                    Button {
                        sound.stopAudio()
                        exporting = clip
                    } label: {
                        Image(systemName: "square.and.arrow.up").foregroundStyle(Color.apricot).frame(width: 40, height: 36)
                    }.buttonStyle(.plain).accessibilityLabel("Export voice log video")
                        .disabled(sound.progress != nil || sound.startingAudio)
                        .opacity(sound.progress == nil ? 1 : 0.4)
                    Button { sound.confirmDelete = true } label: {
                        Image(systemName: "trash").foregroundStyle(Color.melon).frame(width: 40, height: 36)
                    }.buttonStyle(.plain).accessibilityLabel("Delete recording")
                }
            }
            if sound.recording {
                SignalMeter(level: sound.recordLevel, peak: -100).frame(height: 32)
            } else {
                Slider(value: Binding(get: { sound.position }, set: { sound.seek($0) }),
                       in: 0...max(0.01, sound.clip?.duration ?? 0.01))
                    .tint(Color.apricot).disabled(sound.clip == nil).accessibilityLabel("Playback position")
            }
            Spacer(minLength: 0)
            if sound.recording {
                Text("STOP TO SAVE AND TRANSCRIBE").font(.console(15)).foregroundStyle(Color.lilac)
                    .frame(maxWidth: .infinity, minHeight: 32)
            } else {
                Menu {
                    ForEach(sound.clips) { item in
                        Button { sound.select(item.id) } label: {
                            let label = item.title + "  ·  " + VoiceClip.clock(item.duration)
                            if item.id == sound.selectedID { Label(label, systemImage: "checkmark") }
                            else { Text(label) }
                        }
                    }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "folder.fill").font(.system(size: 14))
                        Text(sound.clip?.title ?? "NO RECORDINGS").font(.system(size: 14, weight: .medium))
                        Spacer(minLength: 3)
                        Text(String(sound.clips.count)).font(.console(15))
                        Image(systemName: "chevron.down").font(.caption)
                    }.foregroundStyle(Color.lilac).frame(minHeight: 32)
                }.menuStyle(.borderlessButton).disabled(sound.clips.isEmpty)
                .accessibilityLabel("Recordings, " + String(sound.clips.count))
            }
        }.lineLimit(1).minimumScaleFactor(0.58)
        .sheet(item: $exporting) { clip in
            VoiceExportView(clip: clip).lineLimit(nil)
        }
    }
}

private struct TranscriptPanel: View {
    @ObservedObject var sound: SoundInstrument
    private var lines: [VoiceLine] { sound.recording ? [] : sound.clip?.lines ?? [] }

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Text("TRANSCRIPT").font(.console(20)).foregroundStyle(Color.iris)
                Spacer(minLength: 2)
                if !sound.recording && sound.clip != nil {
                    Button {
                        if sound.progress != nil { sound.cancelTranscription() }
                        else { sound.transcribeSelected() }
                    } label: {
                        Text(sound.progress != nil ? "CANCEL" : "TRANSCRIBE")
                            .font(.console(14)).foregroundStyle(.black).padding(.horizontal, 12).frame(height: 28)
                            .background(Color.lilac, in: Capsule()).frame(minHeight: 34)
                    }.buttonStyle(.plain)
                }
            }.lineLimit(1).minimumScaleFactor(0.65)
            if let progress = sound.progress, !sound.recording {
                HStack {
                    ProgressView().controlSize(.small).tint(.apricot)
                    Text(progress).font(.console(14)).foregroundStyle(Color.apricot)
                }
            }
            if lines.isEmpty {
                Spacer(minLength: 0)
                if sound.progress == nil || sound.recording {
                    Image(systemName: sound.recording ? "waveform" : "text.alignleft")
                        .font(.title2).foregroundStyle(Color.iris)
                    Text(sound.recording ? "Recording audio…" : sound.clip == nil
                         ? "Record a voice note to see timed text here."
                         : "Choose the language, then tap Transcribe.")
                        .font(.system(size: 15)).foregroundStyle(Color.lilac)
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            } else {
                let entries = lines
                let current = VoiceLine.index(at: sound.position, in: entries)
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(entries.indices, id: \.self) { i in
                                line(entries[i], active: current == i).id(i)
                            }
                        }
                    }
                    .onChange(of: current, initial: true) { _, index in
                        if let index { proxy.scrollTo(index, anchor: .center) }
                    }
                }.id(sound.selectedID)
            }
        }
    }

    private func line(_ item: VoiceLine, active: Bool) -> some View {
        Button { sound.seek(item.start, play: true) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Text(VoiceClip.clock(item.start)).font(.console(16)).monospacedDigit()
                    .foregroundStyle(active ? Color.apricot : Color.lilac)
                Text(item.text).font(.system(size: 16)).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(active ? Color.apricot : Color.ice)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6).padding(.vertical, 7).frame(minHeight: 42)
            .background(active ? Color.apricot.opacity(0.15) : Color.iris.opacity(0.07),
                        in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityHint("Play from this timestamp")
    }
}
