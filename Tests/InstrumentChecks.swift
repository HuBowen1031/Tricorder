import Foundation

// Standalone checks for the shared measurement code and generated data on macOS.
@main
struct InstrumentChecks {
    @MainActor static func main() async throws {
        let vector = Vector(x: -3, y: 4, z: 12)
        precondition(vector.magnitude == 13)
        precondition(Vector(x: 0, y: 0, z: -1).tilt == 0)
        precondition(Vector(x: 0, y: 1, z: 0).tilt == 90)
        precondition(Vector(x: 0, y: 0, z: 1).tilt == 180)
        let gyro = Reading.gyro(x: -.pi, y: .pi / 2, z: 0)
        precondition(gyro.value(.x) == -180 && gyro.value(.y) == 90)
        let air = Reading.atmosphere(kPa: 101.325, metres: -3.2)
        precondition(air.value(.pressure) == 1013.25 && air.value(.height) == -3.2)
        precondition(air.value(.total) == nil)
        for sensor in Instrument.allCases {
            let scanner = SensorScanner(instrument: sensor, preview: true)
            for channel in sensor.channels {
                let trace = scanner.plot(channel)
                precondition(trace.first?.fraction == 0 && trace.last?.fraction == 1)
                precondition(trace.allSatisfy { $0.value.isFinite && (0...1).contains($0.fraction) })
            }
            scanner.setActive(true)
            try await Task.sleep(for: .milliseconds(160))
            precondition(scanner.samples.last!.time > sensor.window)
            scanner.toggle()
            let time = scanner.samples.last!.time
            try await Task.sleep(for: .milliseconds(120))
            precondition(scanner.paused && scanner.samples.last?.time == time)
            scanner.reset()
            precondition(scanner.samples.isEmpty && !scanner.paused)
            try await Task.sleep(for: .milliseconds(150))
            precondition(scanner.samples.first?.time == 0)
            scanner.setActive(false)
            let count = scanner.samples.count
            try await Task.sleep(for: .milliseconds(120))
            precondition(scanner.samples.count == count)
            print("PASS", sensor.title)
        }
        let scanner = SensorScanner(preview: true)
        scanner.setActive(true)
        for sensor in Instrument.allCases.reversed() {
            scanner.select(sensor)
            try await Task.sleep(for: .milliseconds(95))
            precondition(scanner.instrument == sensor && scanner.samples.count > 0)
            precondition(scanner.samples.allSatisfy { $0.reading.value(sensor.channels[0]) != nil })
        }
        scanner.setActive(false)
        print("PASS switching instruments")
    }
}
