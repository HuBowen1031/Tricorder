import Foundation
import AVFoundation

@main
struct SoundChecks {
    static func main() throws {
        for rate in [Float(44100), 48000] {
            for frequency in [Float(50), 55, 110, 261.626, 440, 880, 1400, 1500] {
                let samples = (0..<AcousticAnalyzer.count).map { i in
                    0.5 * sin(2 * Float.pi * frequency * Float(i) / rate)
                }
                let analyzer = AcousticAnalyzer()
                precondition(analyzer.append(Array(samples.prefix(4096)), rate: rate) == nil)
                let result = analyzer.append(Array(samples.suffix(4096)), rate: rate)!
                precondition(abs(1200 * log2(result.frequency! / frequency)) < 3)
                precondition(abs(result.strongest! - frequency) < 2)
                precondition(abs(result.level + 9.03) < 0.3)
                precondition(abs(result.peak + 6.02) < 0.4)
                precondition(result.spectrum.count == AcousticAnalyzer.bands)
                if frequency == 440 {
                    precondition(result.note!.name == "A4" && abs(result.note!.cents) <= 2)
                    let band = result.spectrum.firstIndex(of: result.spectrum.max()!)!
                    precondition((26...28).contains(band))
                }
            }
        }
        let harmonic = (0..<AcousticAnalyzer.count).map { i -> Float in
            let phase = 2 * Float.pi * 220 * Float(i) / 48000
            return 0.25 * sin(phase) + 0.6 * sin(phase * 2)
        }
        let reading = AcousticAnalyzer().append(harmonic, rate: 48000)!
        precondition(abs(reading.frequency! - 220) < 2 && abs(reading.strongest! - 440) < 2)
        let quiet = AcousticAnalyzer().append(Array(repeating: 0, count: AcousticAnalyzer.count), rate: 48000)!
        precondition(quiet.frequency == nil && quiet.strongest == nil && quiet.level.isFinite)
        let lines = VoiceLine.group([
            VoiceLine(start: 0.2, end: 0.5, text: "First"),
            VoiceLine(start: 0.51, end: 1, text: " line."),
            VoiceLine(start: 1.1, end: 1.5, text: "你"),
            VoiceLine(start: 1.5, end: 2.2, text: "好"),
            VoiceLine(start: 5.4, end: 6.3, text: "三")
        ])
        precondition(lines.map(\.text) == ["First line.", "你好", "三"])
        precondition(VoiceLine.index(at: 0, in: lines) == nil)
        precondition(VoiceLine.index(at: 1.1, in: lines) == 1)
        precondition(VoiceLine.index(at: 5.9, in: lines) == 2)
        let continuous = (0...13).map { second in
            VoiceLine(start: Double(second), end: Double(second + 1), text: " word")
        }
        precondition(VoiceLine.group(continuous).map(\.start) == [0, 5, 10])
        precondition(VoiceLine.index(at: 10, in: []) == nil)
        precondition(VoiceClip.clock(3842) == "64:02")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let library = VoiceLibrary(folder: folder)
        try library.prepare()
        defer { try? FileManager.default.removeItem(at: folder) }
        let clip = VoiceClip(id: UUID(), date: Date(), duration: 1, language: "en-US", lines: lines)
        // Restricted hosts may have an AAC decoder but no system encoder.
        if let path = CommandLine.arguments.dropFirst().first {
            try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: library.audio(clip.id))
        } else {
            try writeSample(to: library.audio(clip.id))
        }
        let recovered = try library.load()
        precondition(recovered.first?.id == clip.id && recovered.first?.lines.isEmpty == true)
        try library.store(clip)
        let saved = try library.load()
        precondition(saved.first?.lines == lines && saved.first?.language == "en-US")
        let playback = try AVAudioPlayer(contentsOf: library.audio(clip.id))
        precondition(abs(playback.duration - 1) < 0.1)
        playback.currentTime = 0.5
        precondition(abs(playback.currentTime - 0.5) < 0.1)
        try library.remove(clip.id)
        let after = try library.load()
        precondition(after.isEmpty)
        print("PASS pitch, harmonics, spectrum, dBFS, silence, bilingual timestamps, AAC recovery, indexing, playback seek and deletion")
    }

    static func writeSample(to url: URL) throws {
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1
        ])
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 44100)!
        buffer.frameLength = 44100
        for i in 0..<44100 { buffer.floatChannelData![0][i] = 0.2 * sin(2 * Float.pi * 440 * Float(i) / 44100) }
        try file.write(from: buffer)
    }
}
