import AVFoundation
import Combine
import Foundation
#if os(iOS)
import UIKit
#endif

private final class InputAnalysis: @unchecked Sendable {
    // Analyzer state belongs to the serial queue. Only copied samples cross threads.
    private let analyzer = AcousticAnalyzer()
    private let queue = DispatchQueue(label: "Tricorder.acoustics", qos: .userInitiated)
    private let slots = DispatchSemaphore(value: 2)

    func install(on input: AVAudioInputNode, deliver: @escaping @MainActor @Sendable (AcousticReading) -> Void) throws {
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate >= 8000, format.commonFormat == .pcmFormatFloat32 else {
            throw SoundError.noInput
        }
        let rate = Float(format.sampleRate)
        #if compiler(>=6.4)
        if #available(iOS 27, macOS 27, *) {
            try input.installAudioTap(onBus: 0, bufferSize: 2048, format: nil) { [self] buffer, _ in
                guard case .float(let samples) = buffer.channelData(0) else { return }
                samples.withUnsafeBufferPointer { consume($0, rate: rate, deliver: deliver) }
            }
            return
        }
        #endif
        input.installTap(onBus: 0, bufferSize: 2048, format: nil) { [self] buffer, _ in
            guard let data = buffer.floatChannelData?[0] else { return }
            consume(UnsafeBufferPointer(start: data, count: Int(buffer.frameLength)), rate: rate, deliver: deliver)
        }
    }

    private func consume(_ data: UnsafeBufferPointer<Float>, rate: Float,
                         deliver: @escaping @MainActor @Sendable (AcousticReading) -> Void) {
        guard slots.wait(timeout: .now()) == .success else { return }
        let samples = Array(data)
        queue.async { [self] in
            defer { slots.signal() }
            if let reading = analyzer.append(samples, rate: rate) {
                DispatchQueue.main.async { deliver(reading) }
            }
        }
    }
}

private enum SoundError: LocalizedError {
    case noInput, record, playback
    var errorDescription: String? {
        switch self {
        case .noInput: "No microphone input. Check the audio device and try again."
        case .record: "Could not record audio. Check microphone access and available storage."
        case .playback: "Could not play this recording."
        }
    }
}

@MainActor
final class SoundInstrument: ObservableObject {
    enum Mode { case acoustic, voice }
    enum Activity { case idle, listening, recording, playing }
    @Published private(set) var mode: Mode = .acoustic
    @Published private(set) var activity: Activity = .idle
    @Published private(set) var reading = AcousticReading()
    @Published private(set) var peakHold: Float = -100
    @Published private(set) var clips: [VoiceClip] = []
    @Published private(set) var selectedID: UUID?
    @Published private(set) var position = 0.0
    @Published private(set) var recordLevel: Float = -100
    @Published private(set) var recordingChannels = 1
    @Published private(set) var startingAudio = false
    @Published private(set) var progress: String?
    @Published var language = VoiceLanguage.preferred
    @Published var errorMessage: String?
    @Published var confirmDelete = false

    private let library = VoiceLibrary()
    private var engine: AVAudioEngine?
    private var recorder: AVAudioRecorder?
    private var recordingID: UUID?
    private var player: AVAudioPlayer?
    private var tick: Task<Void, Never>?
    private var transcription: Task<Void, Never>?
    private var generation = 0
    private var job = 0
    private var loaded = false
    #if os(iOS)
    // Serialize activation and deactivation even when the user changes pages mid-start.
    private let sessionQueue = DispatchQueue(label: "Tricorder.audio.session", qos: .userInitiated)
    private var ownsSession = false
    #endif

    var clip: VoiceClip? { clips.first { $0.id == selectedID } }
    var recording: Bool { activity == .recording }
    var playing: Bool { activity == .playing }
    var listening: Bool { activity == .listening }

    func openLibrary() {
        guard !loaded else { return }
        do {
            clips = try library.load()
            selectedID = clips.first?.id
            if let clip { language = clip.language }
            loaded = true
        } catch { errorMessage = error.localizedDescription }
    }

    func selectMode(_ next: Mode) {
        guard mode != next else { return }
        stopAudio()
        if next == .voice { openLibrary() } else { cancelTranscription() }
        mode = next
    }

    func requestInput() {
        guard !startingAudio, !recording, !listening else { return }
        stopAudio()
        startAudio(playback: false)
    }

    private func startAudio(playback: Bool) {
        let token = generation
        startingAudio = true
        Task {
            guard generation == token else { return }
            if !playback {
                let allowed = await AVAudioApplication.requestRecordPermission()
                guard generation == token else { return }
                guard allowed else {
                    startingAudio = false
                    errorMessage = "Allow microphone access for Tricorder in Settings, then try again."
                    return
                }
            }
            do {
                #if os(iOS)
                let audioMode: AVAudioSession.Mode = playback ? .spokenAudio : mode == .acoustic ? .measurement : .default
                let voice = !playback && mode == .voice
                let orientation = Self.orientation
                ownsSession = true
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    sessionQueue.async {
                        continuation.resume(with: Result {
                            let session = AVAudioSession.sharedInstance()
                            try session.setCategory(playback ? .playback : .record, mode: audioMode)
                            try session.setActive(true)
                            if voice { Self.preferStereo(session, orientation: orientation) }
                        })
                    }
                }
                guard generation == token else { return }
                #endif
                startingAudio = false
                if playback { try play() }
                else if mode == .acoustic { try listen(token) }
                else { try record() }
            } catch {
                guard generation == token else { return }
                stopAudio()
                errorMessage = error.localizedDescription
            }
        }
    }

    private func listen(_ token: Int) throws {
        let engine = AVAudioEngine()
        try InputAnalysis().install(on: engine.inputNode) { [weak self] sample in
            guard let self, self.generation == token, self.listening else { return }
            self.reading = sample
            self.peakHold = max(self.peakHold, sample.peak)
        }
        self.engine = engine
        reading = AcousticReading()
        peakHold = -100
        engine.prepare()
        try engine.start()
        activity = .listening
    }

    func resetPeak() { peakHold = listening ? reading.peak : -100 }

    #if os(iOS)
    private static var orientation: AVAudioSession.StereoOrientation {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        switch scene?.interfaceOrientation {
        case .landscapeLeft: return .landscapeLeft
        case .landscapeRight: return .landscapeRight
        case .portraitUpsideDown: return .portraitUpsideDown
        default: return .portrait
        }
    }

    // Respect an external input. The built-in stereo pair is a directional
    // image selected by iOS, not two independently addressable capsules.
    nonisolated private static func preferStereo(_ session: AVAudioSession,
                                                 orientation: AVAudioSession.StereoOrientation) {
        guard session.currentRoute.inputs.first?.portType == .builtInMic,
              let mic = session.availableInputs?.first(where: { $0.portType == .builtInMic }) else { return }
        let sources = mic.dataSources?.filter { $0.supportedPolarPatterns?.contains(.stereo) == true } ?? []
        guard let source = sources.first(where: { $0.orientation == .front }) ?? sources.first else { return }
        do {
            try session.setPreferredInput(mic)
            try source.setPreferredPolarPattern(.stereo)
            try mic.setPreferredDataSource(source)
            try session.setPreferredInputOrientation(orientation)
            if session.maximumInputNumberOfChannels >= 2 { try session.setPreferredInputNumberOfChannels(2) }
        } catch {
            // Use the negotiated input channel count below if stereo is unavailable.
        }
    }
    #endif

    private func record() throws {
        try library.prepare()
        let id = UUID()
        let file = library.audio(id)
        #if os(iOS)
        let stereo = AVAudioSession.sharedInstance().inputNumberOfChannels >= 2
        #else
        let stereo = AVAudioEngine().inputNode.inputFormat(forBus: 0).channelCount >= 2
        #endif
        func start(_ count: Int) throws -> AVAudioRecorder {
            let capture = try AVAudioRecorder(url: file, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100,
                AVNumberOfChannelsKey: count, AVEncoderBitRateKey: 96000 * count
            ])
            capture.isMeteringEnabled = true
            guard capture.record() else { throw SoundError.record }
            return capture
        }
        let capture: AVAudioRecorder
        if stereo, let pair = try? start(2) { capture = pair }
        else { capture = try start(1) }
        recordingChannels = Int(capture.format.channelCount)
        cancelTranscription()
        recordingID = id
        recorder = capture
        activity = .recording
        position = 0
        recordLevel = -100
        startClock()
    }

    private func finishRecording(transcribe: Bool) {
        guard let capture = recorder, let id = recordingID else { return }
        let seconds = capture.currentTime
        capture.stop()
        recorder = nil
        recordingID = nil
        position = 0
        do {
            let file = try AVAudioFile(forReading: library.audio(id))
            let duration = Double(file.length) / file.processingFormat.sampleRate
            guard duration > 0 else { throw SoundError.record }
            let newClip = VoiceClip(id: id, date: Date().addingTimeInterval(-max(seconds, duration)),
                                    duration: duration, language: language)
            clips.insert(newClip, at: 0)
            selectedID = id
            try library.store(newClip)
            if transcribe { transcribeSelected() }
        } catch {
            errorMessage = "Recording stopped. " + error.localizedDescription
        }
    }

    func stopAudio(transcribe: Bool = false) {
        generation += 1
        startingAudio = false
        tick?.cancel()
        tick = nil
        let wasRecording = recording
        activity = .idle
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            self.engine = nil
        }
        if let player {
            position = player.currentTime
            player.stop()
            self.player = nil
        }
        if wasRecording { finishRecording(transcribe: transcribe) }
        #if os(iOS)
        if ownsSession {
            ownsSession = false
            sessionQueue.async {
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
        #endif
    }

    func leave() {
        stopAudio()
        cancelTranscription()
        confirmDelete = false
    }

    func select(_ id: UUID) {
        guard !recording, let item = clips.first(where: { $0.id == id }) else { return }
        stopAudio()
        cancelTranscription()
        selectedID = id
        language = item.language
        position = 0
    }

    func deleteSelected() {
        guard let clip, !recording else { return }
        stopAudio()
        cancelTranscription()
        do {
            try library.remove(clip.id)
            clips.removeAll { $0.id == clip.id }
            selectedID = clips.first?.id
            language = self.clip?.language ?? language
            position = 0
        } catch { errorMessage = error.localizedDescription }
    }

    func playOrPause() {
        guard clip != nil, !recording, !startingAudio else { return }
        if playing { stopAudio() } else { startAudio(playback: true) }
    }

    private func play() throws {
        guard let clip else { throw SoundError.playback }
        let audio = try AVAudioPlayer(contentsOf: library.audio(clip.id))
        if position >= clip.duration - 0.01 { position = 0 }
        audio.currentTime = position
        player = audio
        activity = .playing
        guard audio.play() else { throw SoundError.playback }
        startClock()
    }

    func seek(_ time: Double, play: Bool = false) {
        guard let clip, !recording, time.isFinite else { return }
        position = min(clip.duration, max(0, time))
        player?.currentTime = position
        if play && !playing { playOrPause() }
    }

    private func startClock() {
        tick?.cancel()
        tick = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled, let self else { return }
                if let recorder = self.recorder {
                    guard recorder.isRecording else { self.stopAudio(); return }
                    recorder.updateMeters()
                    self.recordLevel = (0..<self.recordingChannels).map { recorder.averagePower(forChannel: $0) }.max() ?? -100
                    self.position = recorder.currentTime
                } else if let player = self.player {
                    guard player.isPlaying else {
                        self.stopAudio()
                        self.position = 0
                        return
                    }
                    self.position = player.currentTime
                } else { return }
            }
        }
    }

    func cancelTranscription() {
        job += 1
        transcription?.cancel()
        transcription = nil
        progress = nil
    }

    func transcribeSelected() {
        guard let clip, !recording else { return }
        cancelTranscription()
        let ticket = job
        let locale = language
        let url = library.audio(clip.id)
        progress = "TRANSCRIBING"
        transcription = Task { [weak self] in
            do {
                let lines = try await VoiceTranscription.transcribe(url, language: locale) { [weak self] label in
                    Task { @MainActor in
                        if let self, self.job == ticket, self.progress != nil { self.progress = label }
                    }
                }
                guard let self, self.job == ticket, let index = self.clips.firstIndex(where: { $0.id == clip.id }) else { return }
                self.clips[index].lines = lines
                self.clips[index].language = locale
                try self.library.store(self.clips[index])
            } catch {
                guard let self, self.job == ticket else { return }
                self.errorMessage = error.localizedDescription
            }
            if let self, self.job == ticket { self.progress = nil; self.transcription = nil }
        }
    }
}
