import AVFoundation
import Foundation

// Frame captions and the sidecar use the same millisecond boundaries.
struct VoiceSubtitles {
    let cues: [VoiceLine]

    init(_ lines: [VoiceLine], duration: Double) {
        var result: [VoiceLine] = []
        for line in lines.sorted(by: { $0.start < $1.start }) {
            let text = line.text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            guard !text.isEmpty, line.start.isFinite, line.end.isFinite, line.start >= 0 else { continue }
            let start = (line.start * 1000).rounded()
            let end = (min(duration, line.end) * 1000).rounded()
            guard end > start else { continue }
            if let last = result.last, last.start == start / 1000 {
                result[result.count - 1].text += " " + text
                result[result.count - 1].end = max(last.end, end / 1000)
                continue
            }
            if let last = result.last, last.end > start / 1000 { result[result.count - 1].end = start / 1000 }
            result.append(.init(start: start / 1000, end: end / 1000, text: text))
        }
        cues = result
    }

    func caption(at time: Double) -> String? {
        guard let i = VoiceLine.index(at: time, in: cues), time < cues[i].end else { return nil }
        return cues[i].text
    }

    var srt: String {
        func timestamp(_ seconds: Double) -> String {
            let ms = Int((seconds * 1000).rounded())
            return String(format: "%02d:%02d:%02d,%03d", ms / 3600000, ms / 60000 % 60, ms / 1000 % 60, ms % 1000)
        }
        return cues.enumerated().map { index, cue in
            "\(index + 1)\r\n\(timestamp(cue.start)) --> \(timestamp(cue.end))\r\n\(cue.text)\r\n\r\n"
        }.joined()
    }
}

enum VoiceExport {
    enum Failure: LocalizedError {
        case source, encode, stalled
        var errorDescription: String? {
            switch self {
            case .source: "Could not read a mono or stereo recording."
            case .encode: "Could not encode the movie. Check available storage and try again."
            case .stalled: "Movie encoding stopped responding. Please try again."
            }
        }
    }

    struct Result {
        let movie: URL
        let subtitles: URL?
        let stereo: Bool
        func remove() { try? FileManager.default.removeItem(at: movie.deletingLastPathComponent()) }
    }

    static let fps = 30
    static func render(source: URL, clip: VoiceClip, progress: @Sendable (Double) -> Void) async throws -> Result {
        try Task.checkCancellation()
        let file = try AVAudioFile(forReading: source, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = file.processingFormat
        let rate = Int(format.sampleRate)
        guard file.length > 0, (8000...96000).contains(rate), (1...2).contains(format.channelCount),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192),
              let mono = AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channels: 1)
        else { throw Failure.source }
        let stereo = format.channelCount == 2
        let length = Int(file.length)
        let duration = Double(length) / format.sampleRate
        let captions = VoiceSubtitles(clip.lines, duration: duration)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        var complete = false
        defer { if !complete { try? FileManager.default.removeItem(at: directory) } }
        let stem = directory.appendingPathComponent("Tricorder-" + clip.id.uuidString.prefix(8))
        let movie = stem.appendingPathExtension("mov")
        let srt = captions.cues.isEmpty ? nil : stem.appendingPathExtension("srt")
        if let srt { try captions.srt.write(to: srt, atomically: true, encoding: .utf8) }

        let writer = try AVAssetWriter(outputURL: movie, fileType: .mov)
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: SpectrumFrame.width,
            AVVideoHeightKey: SpectrumFrame.height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 3200000,
                                              AVVideoExpectedSourceFrameRateKey: fps]
        ])
        let pixels = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: SpectrumFrame.width,
            kCVPixelBufferHeightKey as String: SpectrumFrame.height
        ])
        guard writer.canAdd(video) else { throw Failure.encode }
        writer.add(video)
        let titles = stereo ? ["Mix", "Left", "Right"] : ["Mono"]
        let tracks = titles.map { title in
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate,
                AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96000
            ], sourceFormatHint: mono.formatDescription)
            input.metadata = [AVMetadataIdentifier.quickTimeUserDataTrackName, .quickTimeMetadataDisplayName].map { key in
                let name = AVMutableMetadataItem()
                name.identifier = key
                name.value = title as NSString
                name.extendedLanguageTag = "en"
                return name
            }
            input.extendedLanguageTag = clip.language
            return input
        }
        for track in tracks {
            guard writer.canAdd(track) else { throw Failure.encode }
            writer.add(track)
        }
        if stereo {
            let group = AVAssetWriterInputGroup(inputs: tracks, defaultInput: tracks[0])
            guard writer.canAdd(group) else { throw Failure.encode }
            writer.add(group)
        }
        guard writer.startWriting() else { throw writer.error ?? Failure.encode }
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: .zero)
        guard let pool = pixels.pixelBufferPool else { throw Failure.encode }

        // Encoders can request data at different times. Independent cursors
        // avoid deadlocking on the video encoder's lookahead or AAC priming.
        let audioFiles = try tracks.map { _ in
            try AVAudioFile(forReading: source, commonFormat: .pcmFormatFloat32, interleaved: false)
        }
        var positions = Array(repeating: 0, count: tracks.count)
        let analyzer = AcousticAnalyzer()
        let renderer = SpectrumFrame()
        var window = [Float](repeating: 0, count: AcousticAnalyzer.count / 2)
        var cursor = 0
        var frame = 0
        var deadline = ContinuousClock.now + .seconds(30)
        while cursor < length || positions.contains(where: { $0 < length }) {
            try Task.checkCancellation()
            guard writer.status == .writing else { throw writer.error ?? Failure.encode }
            var advanced = false
            try autoreleasepool {
                for i in tracks.indices where positions[i] < length && tracks[i].isReadyForMoreMediaData {
                    let count = min(4096, length - positions[i])
                    let samples = try read(audioFiles[i], buffer: buffer, count: count, track: i)
                    let block = try audioBuffer(samples, start: positions[i], rate: rate, format: mono.formatDescription)
                    guard tracks[i].append(block) else { throw writer.error ?? Failure.encode }
                    positions[i] += samples.count
                    if positions[i] == length { tracks[i].markAsFinished() }
                    advanced = true
                }
                guard cursor < length, video.isReadyForMoreMediaData else { return }
                // Keep half a window of lookahead for a centered FFT.
                while window.count < AcousticAnalyzer.count {
                    let count = min(AcousticAnalyzer.count - window.count, length - Int(file.framePosition))
                    if count <= 0 {
                        window.append(contentsOf: repeatElement(0, count: AcousticAnalyzer.count - window.count))
                        break
                    }
                    window.append(contentsOf: try read(file, buffer: buffer, count: count, track: 0))
                }
                let time = Double(frame) / Double(fps)
                let reading = analyzer.analyze(window, rate: Float(rate), forReplay: true)
                var pixel: CVPixelBuffer?
                guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixel) == kCVReturnSuccess,
                      let pixel else { throw Failure.encode }
                try renderer.draw(pixel, reading: reading, stereo: stereo, time: time, duration: duration,
                                  caption: captions.caption(at: time))
                guard pixels.append(pixel, withPresentationTime: CMTime(value: Int64(frame), timescale: Int32(fps)))
                else { throw writer.error ?? Failure.encode }
                frame += 1
                let next = min(length, frame * rate / fps)
                window.removeFirst(next - cursor)
                cursor = next
                if cursor == length { video.markAsFinished() }
                if frame % 6 == 0 { progress(Double(cursor) / Double(length)) }
                advanced = true
            }
            if advanced {
                deadline = ContinuousClock.now + .seconds(30)
            } else {
                guard ContinuousClock.now < deadline else { throw Failure.stalled }
                try await Task.sleep(for: .milliseconds(2))
            }
        }
        writer.endSession(atSourceTime: CMTime(value: Int64(length), timescale: Int32(rate)))
        await writer.finishWriting()
        try Task.checkCancellation()
        guard writer.status == .completed else { throw writer.error ?? Failure.encode }
        complete = true
        return Result(movie: movie, subtitles: srt, stereo: stereo)
    }

    private static func read(_ file: AVAudioFile, buffer: AVAudioPCMBuffer, count: Int, track: Int) throws -> [Float] {
        try file.read(into: buffer, frameCount: AVAudioFrameCount(count))
        guard let data = buffer.floatChannelData, buffer.frameLength > 0 else { throw Failure.source }
        let frames = Int(buffer.frameLength)
        if track == 0 && buffer.format.channelCount == 2 {
            return (0..<frames).map { (data[0][$0] + data[1][$0]) * 0.5 }
        }
        return Array(UnsafeBufferPointer(start: data[max(0, track - 1)], count: frames))
    }

    private static func audioBuffer(_ samples: [Float], start: Int, rate: Int,
                                    format: CMAudioFormatDescription) throws -> CMSampleBuffer {
        let bytes = samples.count * MemoryLayout<Float>.size
        var data: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes,
            blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: bytes,
            flags: 0, blockBufferOut: &data) == noErr, let data else { throw Failure.encode }
        let status = samples.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: data,
                                          offsetIntoDestination: 0, dataLength: bytes)
        }
        var buffer: CMSampleBuffer?
        guard status == noErr, CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil,
            dataBuffer: data, formatDescription: format, sampleCount: samples.count,
            presentationTimeStamp: CMTime(value: Int64(start), timescale: Int32(rate)),
            packetDescriptions: nil, sampleBufferOut: &buffer) == noErr, let buffer else { throw Failure.encode }
        return buffer
    }
}
