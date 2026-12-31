import Foundation

@main
struct AirportChecks {
    static func expect(_ expected: METARError, _ action: () throws -> Void) {
        do {
            try action()
            fatalError("Expected lookup to fail")
        } catch let actual as METARError {
            precondition(expected == actual)
        } catch {
            fatalError("Unexpected error \(error)")
        }
    }

    @MainActor static func main() throws {
        let altimeter = AirportAltimeter()
        altimeter.showPrompt = true
        altimeter.input = "ZU"
        altimeter.leaveAir()
        precondition(!altimeter.showPrompt && altimeter.input == "ZU")
        altimeter.submit()
        precondition(altimeter.showError && !altimeter.loading)
        altimeter.leaveAir()
        precondition(!altimeter.showError && altimeter.input == "ZU")

        let request = try METAR.request(for: " zuuu\n")
        precondition(request.url?.absoluteString == "https://aviationweather.gov/api/data/metar?ids=ZUUU&format=json")
        for input in ["", "ABC", "ABCDE", "A12D", "aßb", "KJFK&", "D C A"] {
            expect(.code) { _ = try METAR.request(for: input) }
        }
        let time = Date(timeIntervalSince1970: 1798656780)
        func decode(_ json: String, status: Int = 200, elapsed: Double = 45) throws -> AirportReport {
            try METAR.decode(Data(json.utf8), status: status, station: "KMCI", now: time.addingTimeInterval(elapsed))
        }
        let fixture = """
        [{"icaoId":"KJFK","obsTime":1798656781,"altim":999.9},
         {"icaoId":"KMCI","obsTime":1798656780,"altim":1020.1,"slp":1020.2},
         {"icaoId":"KMCI","obsTime":1798650000,"altim":1014}]
        """
        let report = try decode(fixture)
        precondition(report.qnh == 1020.1 && report.station == "KMCI" && report.observationTime == "1853Z")
        precondition(report.altitude(pressure: 1020.1, at: time) == 0)
        precondition(report.altitude(pressure: 1025, at: time)! < 0)
        precondition(report.altitude(pressure: nil, at: time) == nil)
        precondition(report.altitude(pressure: .nan, at: time) == nil)
        precondition(report.altitude(pressure: 970.47, at: time.addingTimeInterval(7201)) == nil)
        let standard = AirportReport(station: "TEST", qnh: 1013.25, observed: time)
        precondition(abs(standard.altitude(pressure: 970.47, at: time)! - 362.36) < 0.01)
        expect(.expired) { _ = try decode(fixture, elapsed: 7201) }
        expect(.invalid) { _ = try decode(fixture, elapsed: -400) }
        expect(.unavailable) { _ = try decode("", status: 204) }
        expect(.unavailable) { _ = try decode("[]") }
        expect(.unavailable) { _ = try decode(#"[{"icaoId":"ZUUU","obsTime":1798656780,"altim":1020}]"#) }
        expect(.limit) { _ = try decode("", status: 429) }
        expect(.service) { _ = try decode("", status: 500) }
        expect(.invalid) { _ = try decode("<html>") }
        expect(.pressure) { _ = try decode(#"[{"icaoId":"KMCI","obsTime":1798656780,"slp":1020.2}]"#) }
        expect(.pressure) { _ = try decode(#"[{"icaoId":"KMCI","obsTime":1798656780,"altim":29.92}]"#) }
        print("PASS airport validation, NOAA parsing, time limits, altitude and errors")
    }
}
