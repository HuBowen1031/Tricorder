import SwiftUI
#if os(iOS)
import CoreMotion
#endif

@MainActor
final class SensorScanner: ObservableObject {
    @Published private(set) var instrument: Instrument
    @Published private(set) var samples: [Sample] = []
    @Published private(set) var paused = false
    @Published private(set) var status = "STARTING"
    @Published private(set) var problem: String?
    @Published private(set) var demo = false
    private var active = false
    private var generation = 0
    private var previousTimestamp: Double?
    private var playback: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private let rate = 15.0
    #if os(iOS)
    private let motion = CMMotionManager()
    private let altimeter = CMAltimeter()
    private var measuringAir = false
    #endif

    init(instrument: Instrument = .magnetic, preview: Bool = false) {
        self.instrument = instrument
        #if os(macOS) || targetEnvironment(simulator)
        seedDemo()
        #else
        if preview { seedDemo() }
        #endif
    }

    var latest: Reading? { samples.last?.reading }
    private var interval: Double { instrument == .air ? 1 : 1 / rate }

    func plot(_ channel: Channel) -> [PlotPoint] {
        guard let end = samples.last?.time else { return [] }
        return samples.compactMap { sample in
            guard let value = sample.reading.value(channel) else { return nil }
            return PlotPoint(fraction: 1 - (end - sample.time) / instrument.window, value: value)
        }
    }

    private func seedDemo() {
        demo = true
        status = "DEMO"
        samples = (0...Int(instrument.window / interval)).map { tick in
            let time = Double(tick) * interval
            return Sample(time: time, reading: .demo(instrument, at: time))
        }
    }

    func select(_ next: Instrument) {
        guard next != instrument else { return }
        instrument = next
        #if os(iOS) && !targetEnvironment(simulator)
        demo = false
        #endif
        reset()
    }

    func setActive(_ value: Bool) {
        guard active != value else { return }
        active = value
        update()
    }

    func toggle() {
        guard problem == nil else { return }
        paused.toggle()
        update()
    }

    func reset() {
        samples.removeAll(keepingCapacity: true)
        paused = false
        update()
    }

    func useDemo() {
        seedDemo()
        paused = false
        update()
    }

    func retrySensor() {
        demo = false
        reset()
    }

    // Base the horizontal axis on sensor timestamps. Exclude paused and background time.
    private func append(_ reading: Reading, timestamp: Double, quality: String = "LIVE") {
        guard timestamp.isFinite,
              instrument.channels.allSatisfy({ reading.value($0)?.isFinite == true }) else { return }
        let delta = previousTimestamp.map { timestamp - $0 } ?? (samples.isEmpty ? 0 : interval)
        guard delta >= 0 else { return }
        previousTimestamp = timestamp
        let time = (samples.last?.time ?? 0) + delta
        let cutoff = time - instrument.window
        if let oldest = samples.first, oldest.time < cutoff {
            samples.removeFirst(samples.prefix { $0.time < cutoff }.count)
        }
        if samples.count >= 512 { samples.removeFirst() }
        samples.append(Sample(time: time, reading: reading))
        if status != quality { status = quality }
        timeout?.cancel()
        timeout = nil
    }

    private func stop() {
        generation += 1
        previousTimestamp = nil
        playback?.cancel()
        timeout?.cancel()
        #if os(iOS)
        motion.stopDeviceMotionUpdates()
        motion.stopAccelerometerUpdates()
        motion.stopGyroUpdates()
        if measuringAir {
            altimeter.stopRelativeAltitudeUpdates()
            measuringAir = false
        }
        #endif
    }

    private func fail(_ message: String) {
        stop()
        status = "OFFLINE"
        problem = message
    }

    private func update() {
        stop()
        guard active && !paused else { return }
        problem = nil
        let session = generation
        if demo {
            status = "DEMO"
            let step = interval
            playback = Task { [weak self] in
                while !Task.isCancelled {
                    guard let self, self.generation == session else { return }
                    let t = self.samples.last.map { $0.time + step } ?? 0
                    self.append(.demo(self.instrument, at: t), timestamp: t, quality: "DEMO")
                    try? await Task.sleep(for: .seconds(step))
                }
            }
            return
        }
        #if os(iOS)
        status = "ACQUIRING"
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard !Task.isCancelled, let self, self.generation == session else { return }
            self.fail("No readings received. Check Motion & Fitness access and retry.")
        }
        switch instrument {
        case .air:
            startAir(session)
        case .acceleration:
            guard motion.isAccelerometerAvailable else { return fail("Accelerometer unavailable.") }
            motion.accelerometerUpdateInterval = interval
            motion.startAccelerometerUpdates(to: .main) { [weak self] data, error in
                guard let self, self.generation == session else { return }
                guard let data, error == nil else { return self.fail(error?.localizedDescription ?? "No acceleration data.") }
                let a = data.acceleration
                self.append(.vector(Vector(x: a.x, y: a.y, z: a.z)), timestamp: data.timestamp)
            }
        case .rotation:
            guard motion.isGyroAvailable else { return fail("Gyroscope unavailable.") }
            motion.gyroUpdateInterval = interval
            motion.startGyroUpdates(to: .main) { [weak self] data, error in
                guard let self, self.generation == session else { return }
                guard let data, error == nil else { return self.fail(error?.localizedDescription ?? "No gyroscope data.") }
                let r = data.rotationRate
                self.append(.gyro(x: r.x, y: r.y, z: r.z), timestamp: data.timestamp)
            }
        case .magnetic, .level:
            startMotion(session)
        }
        #endif
    }

    #if os(iOS)
    private func startMotion(_ session: Int) {
        let frame: CMAttitudeReferenceFrame = instrument == .magnetic ? .xArbitraryCorrectedZVertical : .xArbitraryZVertical
        guard motion.isDeviceMotionAvailable,
              instrument != .magnetic || motion.isMagnetometerAvailable,
              CMMotionManager.availableAttitudeReferenceFrames().contains(frame) else {
            return fail("This device cannot provide the selected motion data.")
        }
        motion.deviceMotionUpdateInterval = interval
        motion.startDeviceMotionUpdates(using: frame, to: .main) { [weak self] data, error in
            guard let self, self.generation == session else { return }
            guard let data, error == nil else { return self.fail(error?.localizedDescription ?? "No motion data.") }
            if self.instrument == .level {
                let g = data.gravity
                self.append(.level(gravity: Vector(x: g.x, y: g.y, z: g.z),
                                   pitch: data.attitude.pitch * 180 / .pi,
                                   roll: data.attitude.roll * 180 / .pi), timestamp: data.timestamp)
                return
            }
            let reading = data.magneticField
            guard reading.accuracy != .uncalibrated else {
                if self.status != "CALIBRATING" {
                    self.status = "CALIBRATING"
                    self.samples.removeAll(keepingCapacity: true)
                }
                return
            }
            let b = reading.field
            self.append(.vector(Vector(x: b.x, y: b.y, z: b.z)), timestamp: data.timestamp,
                        quality: reading.accuracy == .low ? "LOW ACCURACY" : "LIVE")
        }
    }

    private func startAir(_ session: Int) {
        guard CMAltimeter.isRelativeAltitudeAvailable() else { return fail("Barometer unavailable.") }
        let permission = CMAltimeter.authorizationStatus()
        guard permission != .denied, permission != .restricted else {
            return fail("Motion & Fitness access is off. Check Settings → Privacy & Security → Motion & Fitness.")
        }
        // Core Motion resets the height reference whenever a stream starts.
        let offset = latest?.value(.height) ?? 0
        measuringAir = true
        altimeter.startRelativeAltitudeUpdates(to: .main) { [weak self] data, error in
            guard let self, self.generation == session else { return }
            guard let data, error == nil else {
                return self.fail(error?.localizedDescription ?? "No barometer data. Check Motion & Fitness access.")
            }
            self.append(.atmosphere(kPa: data.pressure.doubleValue, metres: offset + data.relativeAltitude.doubleValue),
                        timestamp: data.timestamp)
        }
    }
    #endif
}
