import Foundation
import Combine

struct AirportReport: Equatable {
    let station: String
    let qnh: Double
    let observed: Date

    // A display policy for this instrument, not an aviation validity guarantee.
    static let maximumAge: TimeInterval = 2 * 60 * 60

    func isCurrent(at now: Date) -> Bool {
        (-300...Self.maximumAge).contains(now.timeIntervalSince(observed))
    }

    func altitude(pressure: Double?, at now: Date) -> Double? {
        guard isCurrent(at: now), let pressure, pressure.isFinite, pressure > 0 else { return nil }
        // ISA troposphere: subtract the pressure altitude of the QNH reference
        // from the pressure altitude at the phone. Both pressures are in hPa.
        return 44330.77 * (pow(qnh / 1013.25, 0.190263) - pow(pressure / 1013.25, 0.190263))
    }

    var observationTime: String {
        let calendar = Calendar(identifier: .gregorian)
        let parts = calendar.dateComponents(in: TimeZone(secondsFromGMT: 0)!, from: observed)
        return String(format: "%02d%02dZ", parts.hour ?? 0, parts.minute ?? 0)
    }
}

enum METARError: LocalizedError {
    case code, unavailable, pressure, expired, invalid, limit, service

    var errorDescription: String? {
        switch self {
        case .code: "Enter exactly four ICAO letters, for example ZUUU."
        case .unavailable: "NOAA has no recent METAR for this station. Check the code or try another nearby airport."
        case .pressure: "The latest observation has no usable altimeter setting. Try a nearby station."
        case .expired: "The observation is over two hours old. Try another nearby airport."
        case .invalid: "The weather report could not be verified. Check the device clock or try again later."
        case .limit: "NOAA’s request limit was reached. Wait a minute and retry."
        case .service: "NOAA’s weather service is unavailable. Try again later."
        }
    }
}

enum METAR {
    // NOAA returns altim in hPa for both Qxxxx and Axxxx reports. The slp
    // field is meteorological sea-level pressure and must not be substituted.
    private struct Observation: Decodable {
        let icaoId: String
        let obsTime: Double
        let altim: Double?
    }

    static func station(_ input: String) throws -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.utf8.count == 4, trimmed.utf8.allSatisfy({
            (65...90).contains($0) || (97...122).contains($0)
        }) else { throw METARError.code }
        return trimmed.uppercased()
    }

    static func request(for input: String) throws -> URLRequest {
        let id = try station(input)
        var components = URLComponents()
        components.scheme = "https"
        components.host = "aviationweather.gov"
        components.path = "/api/data/metar"
        components.queryItems = [URLQueryItem(name: "ids", value: id), URLQueryItem(name: "format", value: "json")]
        guard let url = components.url else { throw METARError.code }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("Tricorder/0.3 (manual airport METAR lookup)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    static func decode(_ data: Data, status: Int, station: String, now: Date) throws -> AirportReport {
        switch status {
        case 204, 404: throw METARError.unavailable
        case 429: throw METARError.limit
        case 200: break
        default: throw METARError.service
        }
        guard let observations = try? JSONDecoder().decode([Observation].self, from: data) else {
            throw METARError.invalid
        }
        guard let latest = observations.filter({ $0.icaoId == station }).max(by: { $0.obsTime < $1.obsTime }) else {
            throw METARError.unavailable
        }
        guard let qnh = latest.altim, (850...1100).contains(qnh) else { throw METARError.pressure }
        let report = AirportReport(station: station, qnh: qnh, observed: Date(timeIntervalSince1970: latest.obsTime))
        guard report.isCurrent(at: now) else {
            throw report.observed > now ? METARError.invalid : METARError.expired
        }
        return report
    }

    static func fetch(_ code: String) async throws -> AirportReport {
        let request = try request(for: code)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw METARError.service }
        return try decode(data, status: http.statusCode, station: station(code), now: Date())
    }
}

@MainActor
final class AirportAltimeter: ObservableObject {
    @Published var input = ""
    @Published var showPrompt = false
    @Published var showError = false
    @Published private(set) var message = ""
    @Published private(set) var report: AirportReport?
    @Published private(set) var loading = false
    private var lookup: Task<Void, Never>?

    func leaveAir() {
        showPrompt = false
        showError = false
        cancel()
    }

    private func cancel() {
        lookup?.cancel()
        loading = false
    }

    func submit() {
        cancel()
        report = nil
        do {
            input = try METAR.station(input)
        } catch {
            message = error.localizedDescription
            showError = true
            return
        }
        loading = true
        lookup = Task { [weak self, station = input] in
            do {
                let result = try await METAR.fetch(station)
                guard !Task.isCancelled else { return }
                self?.report = result
            } catch {
                guard !Task.isCancelled else { return }
                self?.message = (error as? METARError)?.errorDescription ??
                    "Couldn’t reach NOAA. Check network access for Tricorder and try again. Local pressure and height change still work offline."
                self?.showError = true
            }
            self?.loading = false
        }
    }
}
