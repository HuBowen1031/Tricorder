import Foundation

enum Instrument: String, CaseIterable, Identifiable {
    case magnetic = "MAG", acceleration = "ACCEL", rotation = "GYRO", level = "LEVEL", air = "AIR"
    var id: Self { self }

    var title: String {
        switch self {
        case .magnetic: "MAGNETIC FIELD"
        case .acceleration: "ACCELEROMETER"
        case .rotation: "GYROSCOPE"
        case .level: "INCLINOMETER"
        case .air: "BAROMETER"
        }
    }

    var caption: String {
        switch self {
        case .magnetic: "FIELD STRENGTH"
        case .acceleration: "TOTAL ACCELERATION"
        case .rotation: "ANGULAR SPEED"
        case .level: "TILT FROM FACE UP"
        case .air: "LOCAL PRESSURE"
        }
    }

    var explanation: String {
        switch self {
        case .magnetic:
            "Core Motion measures magnetic field strength in microteslas. Nearby electronics, chargers and magnetic cases can affect the reading."
        case .acceleration:
            "The accelerometer includes gravity. A stationary phone should read close to 1 g. Move the phone gently to see individual axes change."
        case .rotation:
            "The gyroscope measures rotation in degrees per second. Turn the phone around an axis to see its signed rate. The total is angular speed."
        case .level:
            "Tilt is 0° when the screen faces straight up, 90° on edge and 180° face down. The dot shows the direction of gravity projected onto the screen. Pitch and roll follow the device axes."
        case .air:
            "The barometer reports local air pressure in hectopascals. Height is the change in metres since the first reading. Paused intervals are excluded. Reset sets a new reference. Weather can cause drift."
        }
    }

    var channels: [Channel] {
        switch self {
        case .air: [.pressure, .height]
        case .level: [.tilt, .pitch, .roll]
        default: [.total, .x, .y, .z]
        }
    }

    var window: Double { self == .air ? 60 : 12 }
    var precision: Int {
        switch self {
        case .acceleration: 3
        case .rotation, .air: 2
        default: 1
        }
    }

    func unit(_ channel: Channel) -> String {
        switch self {
        case .magnetic: "µT"
        case .acceleration: "g"
        case .rotation: "°/s"
        case .level: "°"
        case .air: channel == .height ? "m" : "hPa"
        }
    }

    func format(_ value: Double?) -> String {
        guard let value else { return "—" }
        let string = String(format: "%.*f", precision, value)
        return string.hasPrefix("-") && Double(string) == 0 ? String(string.dropFirst()) : string
    }
}

enum Channel: String, Identifiable {
    case total = "ALL", x = "X", y = "Y", z = "Z"
    case tilt = "TILT", pitch = "PITCH", roll = "ROLL"
    case pressure = "PRESSURE", height = "HEIGHT"
    var id: Self { self }
}

struct Vector {
    let x, y, z: Double
    var magnitude: Double { hypot(hypot(x, y), z) }
    var tilt: Double { atan2(hypot(x, y), -z) * 180 / .pi }
}

enum Reading {
    case vector(Vector)
    case level(gravity: Vector, pitch: Double, roll: Double)
    case air(pressure: Double, height: Double)

    var projection: Vector? {
        switch self {
        case .vector(let v), .level(let v, _, _): v
        case .air: nil
        }
    }

    func value(_ channel: Channel) -> Double? {
        switch (self, channel) {
        case (.vector(let v), .total): v.magnitude
        case (.vector(let v), .x): v.x
        case (.vector(let v), .y): v.y
        case (.vector(let v), .z): v.z
        case (.level(let v, _, _), .tilt): v.tilt
        case (.level(_, let pitch, _), .pitch): pitch
        case (.level(_, _, let roll), .roll): roll
        case (.air(let pressure, _), .pressure): pressure
        case (.air(_, let height), .height): height
        default: nil
        }
    }

    static func gyro(x: Double, y: Double, z: Double) -> Self {
        let scale = 180 / Double.pi
        return .vector(Vector(x: x * scale, y: y * scale, z: z * scale))
    }

    static func atmosphere(kPa: Double, metres: Double) -> Self {
        .air(pressure: kPa * 10, height: metres)
    }

    static func demo(_ instrument: Instrument, at t: Double) -> Self {
        switch instrument {
        case .magnetic:
            let pulse = exp(-pow((t.truncatingRemainder(dividingBy: 5.8) - 3.8) / 0.48, 2))
            return .vector(Vector(x: 14 + 6 * sin(t * 1.35) + 3 * cos(t * 3.1),
                                  y: 24 + 3 * cos(t * 1.8) + 2 * sin(t * 4.6),
                                  z: -38 - 9 * pulse - 2.2 * sin(t * 2.4) + 0.8 * cos(t * 11) + 0.5 * cos(t * 21)))
        case .acceleration:
            return .vector(Vector(x: 0.13 * sin(t), y: 0.22 * cos(t), z: -0.96 + 0.08 * sin(3 * t)))
        case .rotation:
            return .gyro(x: 0.3 * cos(t), y: 0.5 * sin(t), z: 0.2 * sin(2.3 * t))
        case .level:
            let p = 0.22 * cos(t), r = 0.55 * sin(t * 0.6)
            return .level(gravity: Vector(x: sin(r) * cos(p), y: -sin(p), z: -cos(r) * cos(p)),
                          pitch: p * 180 / .pi, roll: r * 180 / .pi)
        case .air:
            let metres = 1.4 * sin(t / 7) + t * 0.05
            return .air(pressure: 1013.25 - metres * 0.12, height: metres)
        }
    }
}

struct Sample {
    let time: Double
    let reading: Reading
}

struct PlotPoint {
    let fraction: Double
    let value: Double
}
