import SwiftUI

struct AirportControls: View {
    @ObservedObject var altimeter: AirportAltimeter
    let pressure: Double?
    let demo: Bool
    let reset: () -> Void

    var body: some View {
        VStack(spacing: 2) {
            result
                .lineLimit(1).minimumScaleFactor(0.68)
                .frame(maxWidth: .infinity, minHeight: 35)
            HStack(spacing: 6) {
                Button(action: reset) {
                    Text("ZERO HEIGHT")
                        .frame(maxWidth: .infinity).frame(height: 34)
                        .background(Color.lilac, in: Capsule())
                        .frame(height: 44).contentShape(Rectangle())
                }.accessibilityLabel("Reset to zero height")
                Button {
                    altimeter.showPrompt = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "airplane").font(.system(size: 13))
                        Text("GET HEIGHT")
                    }
                    .frame(maxWidth: .infinity).frame(height: 34)
                    .background(Color.apricot, in: Capsule())
                    .frame(height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("Get height approximation from the nearest airport")
                .disabled(altimeter.loading || pressure == nil || demo)
                .opacity(altimeter.loading || pressure == nil || demo ? 0.55 : 1)
            }
            .buttonStyle(.plain).foregroundStyle(.black).font(.console(15))
        }
    }

    @ViewBuilder private var result: some View {
        if demo {
            note("AIRPORT ESTIMATE REQUIRES LIVE PRESSURE")
        } else if pressure == nil {
            note("WAITING FOR BAROMETER")
        } else if altimeter.loading {
            note("REQUESTING METAR  /  " + altimeter.input)
        } else if let report = altimeter.report {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                if let metres = report.altitude(pressure: pressure, at: context.date) {
                    VStack(spacing: 1) {
                        Text(String(format: "EST. ALTITUDE  %.0f m  /  %.0f ft MSL", metres, metres / 0.3048))
                            .font(.console(18)).foregroundStyle(Color.apricot)
                        note(report.station + "   ·   QNH " + String(format: "%.1f", report.qnh)
                             + " hPa   ·   " + report.observationTime)
                    }.accessibilityElement(children: .combine)
                } else {
                    note("METAR EXPIRED  /  TAP GET HEIGHT")
                }
            }
        } else {
            note("ESTIMATE ALTITUDE FROM A NEARBY AIRPORT")
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.console(13)).foregroundStyle(Color.lilac)
    }
}

// Present outside the dashboard. Showing the keyboard can replace the
// dashboard with its scrollable variant while the user is typing.
struct AirportDialogs: ViewModifier {
    @ObservedObject var altimeter: AirportAltimeter
    let active: Bool

    func body(content: Content) -> some View {
        content
            .alert("Get height from the nearest airport", isPresented: $altimeter.showPrompt) {
                TextField("ICAO, e.g. ZUUU", text: $altimeter.input)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .keyboardType(.asciiCapable)
                    .textInputAutocapitalization(.characters)
                    #endif
                Button("Cancel", role: .cancel) {}
                Button("Get Height") { altimeter.submit() }
            } message: {
                Text("Enter the four-letter ICAO code of a nearby airport. Tricorder sends the code to NOAA and uses its METAR QNH to estimate altitude above sea level. For reference only. Do not use for flight navigation.")
            }
            .alert("Airport lookup failed", isPresented: $altimeter.showError) {
                Button("Cancel", role: .cancel) {}
                Button("Edit ICAO") { altimeter.showPrompt = true }
            } message: {
                Text(altimeter.message)
            }
            .onChange(of: active) { _, visible in
                if !visible { altimeter.leaveAir() }
            }
            .onDisappear { altimeter.leaveAir() }
    }
}
