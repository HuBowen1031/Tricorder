import Foundation
import Accelerate

struct AcousticReading {
    var level: Float = -100
    var peak: Float = -100
    var frequency: Float?
    var strongest: Float?
    var spectrum: [Float] = []
    var waveform: [Float] = []
    var sampleRate: Float = 0

    var note: (name: String, cents: Int)? {
        guard let frequency, frequency > 0 else { return nil }
        let midi = 69 + 12 * log2(frequency / 440)
        let key = Int(midi.rounded())
        let names = ["C", "C♯", "D", "D♯", "E", "F", "F♯", "G", "G♯", "A", "A♯", "B"]
        return (names[(key % 12 + 12) % 12] + String(key / 12 - 1), Int(((midi - Float(key)) * 100).rounded()))
    }

    static func decibels(_ amplitude: Float) -> Float { 20 * log10(max(0.00001, amplitude)) }
}

// Confined to a single analysis queue. The tap passes only copies of its samples.
final class AcousticAnalyzer {
    static let count = 8192
    static let bands = 64
    static let low: Float = 30
    static let high: Float = 16000
    private let fft = vDSP_create_fftsetup(13, FFTRadix(kFFTRadix2))!
    private let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized,
                                      count: count, isHalfWindow: false)
    private var samples: [Float] = []
    private var elapsed = 0

    deinit { vDSP_destroy_fftsetup(fft) }

    func append(_ block: [Float], rate: Float) -> AcousticReading? {
        guard rate.isFinite, rate >= 8000, !block.isEmpty else { return nil }
        samples.append(contentsOf: block)
        elapsed += block.count
        if samples.count > Self.count { samples.removeFirst(samples.count - Self.count) }
        guard samples.count == Self.count, elapsed >= Int(rate / 12) else { return nil }
        elapsed = 0
        return analyze(samples, rate: rate, forReplay: false)
    }

    func analyze(_ input: [Float], rate: Float, forReplay: Bool) -> AcousticReading {
        let n = Self.count
        precondition(input.count == n)
        let signal = vDSP.add(-vDSP.mean(input), input)
        let peak = vDSP.maximumMagnitude(signal)
        var result = AcousticReading(level: AcousticReading.decibels(vDSP.rootMeanSquare(signal)),
                                     peak: AcousticReading.decibels(peak), sampleRate: rate)
        // Show a short waveform with automatic vertical gain, independent of the level meter.
        let length = min(n, Int(rate * 0.025))
        let stride = max(1, length / 240)
        // Live input shows the newest samples. Movie frames are centered on the playhead.
        let start = forReplay ? (n - length) / 2 : n - length
        result.waveform = Swift.stride(from: start, to: start + length, by: stride).map { i in
            signal[i] / max(0.002, peak)
        }
        var real = vDSP.multiply(signal, window)
        var imag = [Float](repeating: 0, count: n)
        var magnitude = [Float](repeating: 0, count: n / 2)
        real.withUnsafeMutableBufferPointer { re in
            imag.withUnsafeMutableBufferPointer { im in
                var split = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                vDSP_fft_zip(fft, &split, 1, 13, FFTDirection(FFT_FORWARD))
                vDSP_zvabs(&split, 1, &magnitude, 1, vDSP_Length(n / 2))
            }
        }
        let bin = rate / Float(n)
        func edge(_ index: Int) -> Int {
            let hz = Self.low * pow(Self.high / Self.low, Float(index) / Float(Self.bands))
            return max(1, Int((hz / bin).rounded()))
        }
        // One-sided amplitude, compensating for the Hann window's coherent gain.
        result.spectrum = (0..<Self.bands).map { band in
            let begin = edge(band)
            guard begin < n / 2 else { return -100 }
            let end = min(n / 2, max(begin + 1, edge(band + 1)))
            return AcousticReading.decibels((magnitude[begin..<end].max() ?? 0) * 4 / Float(n))
        }
        guard result.level > -75 else { return result }
        if let index = (1..<(n / 2 - 1)).max(by: { magnitude[$0] < magnitude[$1] }) {
            let a = magnitude[index - 1], b = magnitude[index], c = magnitude[index + 1]
            let correction = 2 * (c - a) / max(0.000001, a + 2 * b + c)
            result.strongest = (Float(index) + correction) * bin
        }
        if !forReplay { result.frequency = pitch(signal, rate: rate) }
        return result
    }

    // YIN cumulative mean normalized difference. Reject unpitched sounds instead
    // of labeling the loudest spectral bin as a musical fundamental.
    private func pitch(_ input: [Float], rate: Float) -> Float? {
        let step = max(1, Int(rate / 12000))
        let hz = rate / Float(step)
        let x = stride(from: 0, through: input.count - step, by: step).map { i in
            input[i..<(i + step)].reduce(0, +) / Float(step)
        }
        let last = min(x.count / 2, Int(ceil(hz / 50)) + 1)
        let first = max(2, Int(hz / 1500))
        guard last > first + 1 else { return nil }
        var distances = [Float](repeating: 0, count: last + 1)
        var scores = [Float](repeating: 1, count: last + 1)
        var total: Float = 0
        x.withUnsafeBufferPointer { buffer in
            let base = buffer.baseAddress!
            for lag in 1...last {
                var d: Float = 0
                vDSP_distancesq(base, 1, base + lag, 1, &d, vDSP_Length(x.count - last))
                distances[lag] = d
                total += d
                if total > 0 { scores[lag] = d * Float(lag) / total }
            }
        }
        for i in first..<last where scores[i] < 0.15 && scores[i] <= scores[i + 1] && scores[i] <= scores[i - 1] {
            // Refine the lag on the unnormalized curve to reduce high-note tuning bias.
            let a = distances[i - 1], b = distances[i], c = distances[i + 1]
            let offset = (a - c) / max(0.000001, 2 * (a + c - 2 * b))
            let f = hz / (Float(i) + offset)
            return (49.5...1510).contains(f) ? f : nil
        }
        return nil
    }
}
