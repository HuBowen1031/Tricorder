import AVFoundation
import CoreText

@main
struct VoiceExportChecks {
    static func main() async throws {
        let captions = VoiceSubtitles([
            .init(start: 0.01, end: 1.5, text: "  First\nline  "),
            .init(start: 0.9, end: 1.1, text: "你好"),
            .init(start: 3600.345, end: 3601.2, text: "End"),
            .init(start: 4, end: 4, text: "Skip")
        ], duration: 3601)
        precondition(captions.caption(at: 0) == nil)
        precondition(captions.caption(at: 0.01) == "First line")
        precondition(captions.caption(at: 0.9) == "你好")
        precondition(captions.caption(at: 1.1) == nil)
        precondition(captions.srt.contains("00:00:00,010 --> 00:00:00,900"))
        precondition(captions.srt.contains("01:00:00,345 --> 01:00:01,000"))
        let font = URL(fileURLWithPath: "Tricorder/Fonts/Antonio.ttf")
        precondition(CTFontManagerRegisterFontsForURL(font as CFURL, .process, nil))
        for count in [1, 2] {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
            defer { try? FileManager.default.removeItem(at: url) }
            try writeSource(url, count)
            let lines = count == 1 ? [] : [VoiceLine(start: 0, end: 0.81, text: "Field log  /  测试")]
            let clip = VoiceClip(id: UUID(), date: Date(), duration: 1.2, language: "en-US", lines: lines)
            let result = try await VoiceExport.render(source: url, clip: clip) { _ in }
            defer { result.remove() }
            precondition(result.stereo == (count == 2))
            if let srt = result.subtitles {
                let string = try String(contentsOf: srt, encoding: .utf8)
                precondition(count == 2 && string.contains("00:00:00,810\r\nField log / 测试"))
            } else { precondition(count == 1) }
            let asset = AVURLAsset(url: result.movie)
            let videos = try await asset.loadTracks(withMediaType: .video)
            let audios = try await asset.loadTracks(withMediaType: .audio)
            precondition(videos.count == 1 && audios.count == (count == 2 ? 3 : 1))
            let size = try await videos[0].load(.naturalSize)
            let fps = try await videos[0].load(.nominalFrameRate)
            precondition(size == CGSize(width: 1280, height: 720) && abs(fps - 30) < 1)
            for (i, track) in audios.enumerated() {
                let enabled = try await track.load(.isEnabled)
                precondition(enabled == (i == 0))
                let duration = try await track.load(.timeRange).duration.seconds
                precondition(abs(duration - 1.2) < 0.034)
            }
            if count == 2 {
                let group = try await asset.loadMediaSelectionGroup(for: .audible)!
                precondition(group.options.count == 3)
                precondition(group.defaultOption?.displayName.contains("Mix") == true)
                precondition(group.options[1].displayName.contains("Left"))
                precondition(group.options[2].displayName.contains("Right"))
            }
        }
        print("PASS cue timing, bilingual SRT, mono, stereo, default mix, channel names, video dimensions and duration")
    }

    static func writeSource(_ url: URL, _ channels: Int) throws {
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: channels
        ])
        let pcm = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 52920)!
        pcm.frameLength = pcm.frameCapacity
        for c in 0..<channels {
            for i in 0..<Int(pcm.frameLength) {
                pcm.floatChannelData![c][i] = 0.2 * sin(2 * Float.pi * Float(300 + 400 * c) * Float(i) / 44100)
            }
        }
        try file.write(from: pcm)
    }
}
