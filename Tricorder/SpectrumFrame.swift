import CoreText
import CoreVideo
import Foundation

// Core Graphics and Core Text work directly in the encoder's BGRA pool.
final class SpectrumFrame {
    static let width = 1280, height = 720
    private let black = CGColor(gray: 0, alpha: 1)
    private let orange = CGColor(red: 1, green: 0.69, blue: 0.39, alpha: 1)
    private let coral = CGColor(red: 1, green: 0.52, blue: 0.43, alpha: 1)
    private let lilac = CGColor(red: 0.78, green: 0.69, blue: 1, alpha: 1)
    private let blue = CGColor(red: 0.56, green: 0.62, blue: 1, alpha: 1)
    private let ice = CGColor(red: 0.95, green: 0.95, blue: 1, alpha: 1)
    private let grid = CGColor(red: 0.14, green: 0.14, blue: 0.23, alpha: 1)
    private var fonts: [CGFloat: CTFont] = [:]
    private var peaks = [CGFloat](repeating: 0, count: AcousticAnalyzer.bands)

    private func attributed(_ text: String, _ size: CGFloat, _ color: CGColor) -> NSAttributedString {
        let font = fonts[size] ?? CTFontCreateWithName("Antonio-Regular" as CFString, size, nil)
        fonts[size] = font
        return NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color
        ])
    }

    private func drawCaption(_ text: String, in ctx: CGContext) {
        // Break on word boundaries where possible, with system fallback for
        // glyphs absent from Antonio. Measure actual shaped text for CJK too.
        for size in stride(from: CGFloat(43), through: 15, by: -2) {
            let string = attributed(text, size, ice)
            let setter = CTTypesetterCreateWithAttributedString(string)
            var lines: [CTLine] = []
            var start = 0
            let spacing = size * 1.27
            while start < string.length && CGFloat(lines.count + 1) * spacing <= 114 {
                let count = CTTypesetterSuggestLineBreak(setter, start, 1130)
                guard count > 0 else { break }
                lines.append(CTTypesetterCreateLine(setter, CFRange(location: start, length: count)))
                start += count
            }
            guard start == string.length || size == 15 else { continue }
            let top = 606 - CGFloat(lines.count - 1) * spacing / 2
            for (i, line) in lines.enumerated() {
                let x = 640 - CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) / 2
                ctx.textPosition = CGPoint(x: x, y: top + CGFloat(i) * spacing + size * 0.36)
                CTLineDraw(line, ctx)
            }
            return
        }
    }

    func draw(_ pixel: CVPixelBuffer, reading: AcousticReading, stereo: Bool,
              time: Double, duration: Double, caption: String?) throws {
        guard CVPixelBufferLockBaseAddress(pixel, []) == kCVReturnSuccess else { throw VoiceExport.Failure.encode }
        defer { CVPixelBufferUnlockBaseAddress(pixel, []) }
        let bitmap = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ptr = CVPixelBufferGetBaseAddress(pixel),
              let c = CGContext(data: ptr, width: Self.width, height: Self.height, bitsPerComponent: 8,
                                bytesPerRow: CVPixelBufferGetBytesPerRow(pixel),
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: bitmap)
        else { throw VoiceExport.Failure.encode }
        c.translateBy(x: 0, y: CGFloat(Self.height))
        c.scaleBy(x: 1, y: -1)
        c.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ color: CGColor, radius: CGFloat = 0) {
            c.setFillColor(color)
            let box = CGRect(x: x, y: y, width: w, height: h)
            if radius > 0 {
                c.addPath(CGPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius, transform: nil))
                c.fillPath()
            } else { c.fill(box) }
        }
        func label(_ text: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ color: CGColor, align: CGFloat = 0) {
            let line = CTLineCreateWithAttributedString(attributed(text, size, color))
            c.textPosition = CGPoint(x: x - align * CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)), y: y)
            CTLineDraw(line, c)
        }
        rect(0, 0, 1280, 720, black)
        rect(42, 34, 125, 42, orange, radius: 21)
        label("TR–01", 104, 64, 24, black, align: 0.5)
        label("TRICORDER   /   VOICE LOG", 184, 73, 43, orange)
        rect(594, 36, 78, 38, coral)
        rect(678, 36, 184, 38, blue)
        rect(868, 36, 86, 38, lilac)
        let clock = VoiceClip.clock(time) + "  /  " + VoiceClip.clock(duration)
        label(clock, 1235, 73, clock.count > 15 ? 33 : 41, ice, align: 1)

        // Continuous curved rail, interrupted by the three channel readouts.
        rect(42, 99, 330, 434, lilac, radius: 72)
        rect(110, 99, 1050, 434, lilac)
        rect(163, 115, 1100, 402, black, radius: 33)
        rect(310, 97, 950, 21, black)
        rect(310, 99, 481, 16, blue)
        rect(797, 99, 192, 16, coral)
        rect(995, 99, 241, 16, orange, radius: 8)
        rect(995, 99, 60, 16, orange)
        rect(42, 225, 121, 182, black)
        rect(42, 231, 121, 77, coral)
        rect(42, 314, 121, 87, orange)
        label("AUDIO", 149, 208, 25, black, align: 1)
        label(stereo ? "L + R" : "MONO", 149, 292, 26, black, align: 1)
        label(String(format: "%.1f kHz", reading.sampleRate / 1000), 149, 384, 23, black, align: 1)
        label("64 BANDS", 149, 455, 21, black, align: 1)
        label("SPECTRUM", 203, 163, 32, orange)
        let peak = reading.strongest.map { String(format: "%.0f Hz", $0) } ?? "—"
        label("DOMINANT   " + peak, 524, 162, 23, lilac)
        label(String(format: "RMS   %.1f dBFS", reading.level), 807, 162, 23, ice)
        label(String(format: "PEAK   %.1f dBFS", reading.peak), 1231, 162, 23, coral, align: 1)

        let origin: CGFloat = 246, width: CGFloat = 974, bottom: CGFloat = 404
        for tick in 0...4 {
            let y = bottom - CGFloat(4 - tick) * 54
            rect(origin, y, width, 1, grid)
            label(String(-24 * tick), 232, y + 6, 17, lilac, align: 1)
        }
        for (hz, text) in [(30,"30 Hz"),(100,"100"),(300,"300"),(1000,"1k"),(3000,"3k"),(10000,"10k"),(16000,"16k")] {
            let x = origin + width * CGFloat(log(Double(hz) / 30) / log(16000.0 / 30))
            rect(x, 188, 1, 216, grid)
            label(text, x, 430, 17, lilac, align: 0.5)
        }
        let step = width / CGFloat(AcousticAnalyzer.bands)
        for (i, db) in reading.spectrum.enumerated() {
            let h = max(0, min(216, CGFloat(db + 96) * 2.25))
            let x = origin + step * CGFloat(i) + 1.5
            peaks[i] = max(h, peaks[i] - 3.5)
            for row in 0..<Int(h / 6) {
                let color = row < 13 ? blue : row < 23 ? lilac : row < 30 ? orange : coral
                rect(x, bottom - CGFloat(row + 1) * 6, step - 3, 5, color)
            }
            if peaks[i] > 3 { rect(x, bottom - peaks[i], step - 3, 2, ice) }
        }
        label("25 ms", 230, 481, 17, lilac, align: 1)
        rect(origin, 474, width, 1, grid)
        c.setStrokeColor(orange)
        c.setLineWidth(2.2)
        c.setLineJoin(.round)
        for (i, v) in reading.waveform.enumerated() {
            let point = CGPoint(x: origin + width * CGFloat(i) / CGFloat(reading.waveform.count - 1),
                                y: 474 - 31 * CGFloat(v))
            if i == 0 { c.move(to: point) } else { c.addLine(to: point) }
        }
        c.strokePath()
        rect(320, 517, 922, 16, black)
        rect(326, 517, 152, 16, coral)
        rect(484, 517, 590, 16, blue)
        rect(1080, 517, 156, 16, lilac, radius: 8)
        rect(1080, 517, 32, 16, lilac)
        if let caption { drawCaption(caption, in: c) }
        rect(42, 675, 1194, 10, grid, radius: 5)
        rect(42, 675, max(10, 1194 * CGFloat(time / duration)), 10, orange, radius: 5)
    }
}
