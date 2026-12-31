import CoreText
import SwiftUI

extension Color {
    static let apricot = Color(red: 1, green: 0.69, blue: 0.39)
    static let lilac = Color(red: 0.78, green: 0.69, blue: 1)
    static let iris = Color(red: 0.56, green: 0.62, blue: 1)
    static let melon = Color(red: 1, green: 0.52, blue: 0.43)
    static let ice = Color(red: 0.93, green: 0.93, blue: 1)
}

extension Channel {
    var tint: Color {
        switch self {
        case .total, .tilt, .pressure: .apricot
        case .x, .pitch, .height: .iris
        case .y, .roll: .lilac
        case .z: .melon
        }
    }
}

extension Font {
    // Register only in this process, once for both iOS and macOS.
    private static let registerAntonio: Void = {
        guard let url = Bundle.main.url(forResource: "Antonio", withExtension: "ttf") else {
            assertionFailure("Antonio.ttf missing from the app bundle")
            return
        }
        CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
    }()

    static func console(_ size: CGFloat) -> Font {
        _ = registerAntonio
        return .custom("Antonio-Regular", fixedSize: size)
    }
}

// The curve has independent inner and outer radii so the rail stays broad
// while its horizontal arm can be very thin.
struct Elbow: Shape {
    var rail: CGFloat
    func path(in rect: CGRect) -> Path {
        let r = min(rect.height, rail * 0.93)
        let inner = min(21, rect.height - 9)
        return Path { p in
            p.move(to: CGPoint(x: 0, y: rect.height))
            p.addLine(to: CGPoint(x: 0, y: r))
            p.addQuadCurve(to: CGPoint(x: r, y: 0), control: .zero)
            p.addLine(to: CGPoint(x: rect.width, y: 0))
            p.addLine(to: CGPoint(x: rect.width, y: 9))
            p.addLine(to: CGPoint(x: rail + inner, y: 9))
            p.addQuadCurve(to: CGPoint(x: rail, y: 9 + inner), control: CGPoint(x: rail, y: 9))
            p.addLine(to: CGPoint(x: rail, y: rect.height))
            p.closeSubpath()
        }
    }
}

struct InstrumentFrame<Content: View>: View {
    var primary: Color
    var secondary: Color
    var label: String
    var switchView: (() -> Void)? = nil
    var canSwitch = true
    @ViewBuilder var content: Content

    var body: some View {
        GeometryReader { proxy in
            let rail = min(64, max(31, proxy.size.width * 0.119))
            ZStack(alignment: .leading) {
                VStack(alignment: .leading, spacing: 4) {
                    arm(rail, primary, secondary).accessibilityHidden(true)
                    if let switchView {
                        Button(action: switchView) {
                            Rectangle().fill(secondary)
                                .overlay {
                                    VStack(spacing: 4) {
                                        Image(systemName: label == "3D" ? "cube" : "square.grid.3x3")
                                            .font(.system(size: 18, weight: .semibold))
                                        Text(label).font(.console(21))
                                    }.foregroundStyle(.black)
                                }
                                .frame(width: rail)
                                .frame(minWidth: 44, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!canSwitch)
                        .accessibilityLabel(label == "3D" ? "Show 3D point cloud" : "Show 2D depth map")
                        .accessibilityHint(label == "3D" ? "Freezes the current depth frame" : "Preserves the current live or frozen state")
                    } else {
                        Rectangle().fill(secondary)
                            .frame(width: rail)
                            .overlay(alignment: .bottomTrailing) {
                                Text(label).font(.console(17)).foregroundStyle(.black).padding(5)
                            }.accessibilityHidden(true)
                    }
                    Rectangle().fill(Color.melon).frame(width: rail, height: 18).accessibilityHidden(true)
                    arm(rail, primary, secondary).scaleEffect(x: 1, y: -1).accessibilityHidden(true)
                }
                content.padding(.leading, rail + 13).padding(.trailing, 3)
                    .padding(.vertical, 19)
            }
        }
    }

    private func arm(_ rail: CGFloat, _ a: Color, _ b: Color) -> some View {
        HStack(alignment: .top, spacing: 4) {
            Elbow(rail: rail).fill(a)
            Rectangle().fill(Color.melon).frame(width: 14, height: 9)
            Rectangle().fill(b).frame(width: rail * 1.4, height: 9)
            UnevenRoundedRectangle(bottomTrailingRadius: 5, topTrailingRadius: 5)
                .fill(a).frame(width: rail * 1.15, height: 9)
        }.frame(height: 48)
    }
}

// Draw the measured XY projection. The ring is the current 3D magnitude,
// so a field pointing mostly through the screen appears near the centre.
struct VectorScope: View {
    let sample: Vector?
    let instrument: Instrument

    var body: some View {
        Canvas { ctx, size in
            let r = min(size.width, size.height) / 2 - 2
            guard r > 0 else { return }
            ctx.translateBy(x: size.width / 2, y: size.height / 2)
            func circle(_ radius: CGFloat) -> Path {
                Path(ellipseIn: CGRect(x: -radius, y: -radius, width: 2 * radius, height: 2 * radius))
            }
            for f in [0.28, 0.56, 0.84] {
                ctx.stroke(circle(r * f), with: .color(.iris.opacity(0.65)), lineWidth: 1)
            }
            for i in 0..<72 {
                let a = Double(i) * .pi / 36
                let d = i % 6 == 0 ? 0.87 : 0.945
                var tick = Path()
                tick.move(to: CGPoint(x: cos(a) * r * d, y: sin(a) * r * d))
                tick.addLine(to: CGPoint(x: cos(a) * r, y: sin(a) * r))
                ctx.stroke(tick, with: .color(i % 6 == 0 ? .lilac : .iris), lineWidth: i % 6 == 0 ? 2.4 : 1)
            }
            var axes = Path()
            axes.move(to: CGPoint(x: -r * 0.84, y: 0))
            axes.addLine(to: CGPoint(x: r * 0.84, y: 0))
            axes.move(to: CGPoint(x: 0, y: -r * 0.84))
            axes.addLine(to: CGPoint(x: 0, y: r * 0.84))
            ctx.stroke(axes, with: .color(.lilac.opacity(0.7)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            if let sample, sample.magnitude > 0 {
                // Keep the gyro dot near the centre at rest instead of magnifying noise.
                let floor = instrument == .rotation ? 15.0 : 0
                let scale = 0.84 * r / max(floor, sample.magnitude)
                let pt = CGPoint(x: sample.x * scale, y: -sample.y * scale)
                var line = Path()
                line.move(to: .zero)
                line.addLine(to: pt)
                ctx.stroke(line, with: .color(.apricot), lineWidth: 2.5)
                ctx.fill(circle(3), with: .color(.ice))
                ctx.translateBy(x: pt.x, y: pt.y)
                ctx.fill(circle(10), with: .color(.apricot.opacity(0.25)))
                ctx.fill(circle(5), with: .color(.apricot))
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityLabel("Vector projected onto the phone’s X and Y axes")
    }
}

struct HistoryPlot: View {
    let points: [PlotPoint]
    let instrument: Instrument
    let channel: Channel
    private var tint: Color { channel.tint }

    var body: some View {
        let values = points.map(\.value)
        let minimum = values.min() ?? 0
        let maximum = values.max() ?? 0
        let step = pow(10.0, -Double(instrument.precision))
        let margin = max(3 * step, (maximum - minimum) * 0.15)
        let low = floor((minimum - margin) / step) * step
        let high = ceil((maximum + margin) / step) * step
        Canvas { ctx, size in
            let width = size.width - (instrument == .air ? 60 : 51)
            let height = size.height - 16
            guard width > 0, height > 0 else { return }
            ctx.translateBy(x: 1, y: 8)
            var grid = Path()
            for i in 0...12 {
                let x = width * CGFloat(i) / 12
                grid.move(to: CGPoint(x: x, y: 0))
                grid.addLine(to: CGPoint(x: x, y: height))
            }
            for i in 0...4 {
                let f = Double(i) / 4
                let y = height * f
                grid.move(to: CGPoint(x: 0, y: y))
                grid.addLine(to: CGPoint(x: width, y: y))
                if height > 95 || i % 2 == 0 {
                    let number = instrument.format(high - (high - low) * f)
                    ctx.draw(Text(number).font(.console(13)).foregroundColor(.lilac),
                             at: CGPoint(x: size.width - 2, y: y), anchor: .trailing)
                }
            }
            ctx.stroke(grid, with: .color(.iris.opacity(0.32)), lineWidth: 0.8)
            guard let first = points.first else { return }
            let start = first.fraction * width
            var trace = Path()
            var last = CGPoint.zero
            for (index, point) in points.enumerated() {
                last = CGPoint(x: point.fraction * width, y: height * (high - point.value) / (high - low))
                if index == 0 { trace.move(to: last) } else { trace.addLine(to: last) }
            }
            var fill = trace
            fill.addLine(to: CGPoint(x: width, y: height))
            fill.addLine(to: CGPoint(x: start, y: height))
            fill.closeSubpath()
            ctx.fill(fill, with: .linearGradient(Gradient(colors: [tint.opacity(0.42), tint.opacity(0.02)]),
                                               startPoint: .zero, endPoint: CGPoint(x: 0, y: height)))
            ctx.stroke(trace, with: .color(tint), style: StrokeStyle(lineWidth: 2.3, lineJoin: .round))
            ctx.fill(Path(ellipseIn: CGRect(x: last.x - 4, y: last.y - 4, width: 8, height: 8)), with: .color(tint))
        }
        .accessibilityLabel("Recent \(channel.rawValue) history in \(instrument.unit(channel))")
    }
}
