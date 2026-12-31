// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(MetalKit) && canImport(SwiftUI)
import Foundation
import SIGINTDecode
import SwiftUI

/// The aircraft heard on 1090 MHz, one row each.
struct AircraftTab: View {
    let controller: StationController
    @State private var selection: Aircraft.ID?
    @State private var order = [KeyPathComparator(\AircraftRow.flight)]

    var body: some View {
        let decoders = controller.decoders
        // A recording has its own times: there, "now" is the newest message.
        let newest = decoders.aircraft.map(\.lastHeard).max() ?? Date()
        let now = controller.receiver == nil ? newest : Date()
        let rows = decoders.aircraft.map { AircraftRow($0, now: now) }.sorted(using: order)
        VStack(alignment: .leading, spacing: 6) {
            AircraftStatus(controller: controller)
            HStack {
                Toggle("Live ADS-B", isOn: Binding(get: { decoders.settings.adsbLive }, set: { decoders.settings.adsbLive = $0 }))
                Button("Tune to 1090 MHz") {
                    if let band = AircraftStatus.band { controller.tune(toBand: band) }
                }
                .disabled(controller.receiver == nil || AircraftStatus.band == nil)
                Spacer()
                Text(rows.count == 1 ? "1 aircraft" : "\(rows.count) aircraft").foregroundStyle(.secondary)
                #if os(macOS)
                Button("Export CSV…") { DecoderPanels.save(text: decoders.aircraftCSV(), name: "aircraft.csv") }
                    .disabled(rows.isEmpty)
                    .help("Saves the list as a CSV file. It is kept in memory only until you export it.")
                #endif
                Button("Clear") { decoders.clearAircraft() }
                    .disabled(rows.isEmpty)
            }
            Table(rows, selection: $selection, sortOrder: $order) {
                Group {
                    TableColumn("Flight", value: \.flight) { (row: AircraftRow) in
                        Text(row.flight).bold().foregroundStyle(row.shade)
                    }
                    .width(min: 60, ideal: 75)
                    TableColumn("Aircraft", value: \.name) { (row: AircraftRow) in
                        Text(row.name).monospacedDigit().foregroundStyle(row.shade).help(row.nameHelp)
                    }
                    .width(min: 60, ideal: 75)
                    TableColumn("Type", value: \.type) { (row: AircraftRow) in Text(row.type).foregroundStyle(row.shade) }
                        .width(min: 50, ideal: 80)
                    TableColumn("Altitude", value: \.altitude) { (row: AircraftRow) in
                        Text(row.altitudeText).monospacedDigit().foregroundStyle(row.shade)
                    }
                    .width(min: 70, ideal: 80)
                    TableColumn("Climb", value: \.climb) { (row: AircraftRow) in
                        Text(row.climbText).monospacedDigit().foregroundStyle(row.shade)
                    }
                    .width(min: 80, ideal: 110)
                }
                Group {
                    TableColumn("Speed", value: \.speed) { (row: AircraftRow) in
                        Text(row.speedText).monospacedDigit().foregroundStyle(row.shade).help(row.speedHelp)
                    }
                    .width(min: 60, ideal: 70)
                    TableColumn("Direction", value: \.direction) { (row: AircraftRow) in
                        Text(row.directionText).monospacedDigit().foregroundStyle(row.shade)
                    }
                    .width(min: 50, ideal: 60)
                    TableColumn("Position", value: \.positionText) { (row: AircraftRow) in
                        Text(row.positionText).monospacedDigit().textSelection(.enabled).foregroundStyle(row.shade)
                    }
                    .width(min: 110, ideal: 140)
                    TableColumn("Squawk", value: \.squawk) { (row: AircraftRow) in
                        Text(row.squawk).monospacedDigit().foregroundStyle(row.aircraft.emergency == nil ? row.shade : Color.red)
                            .help(row.aircraft.emergency ?? "The four-digit code the pilot sets for air traffic control.")
                    }
                    .width(min: 50, ideal: 55)
                    TableColumn("Last heard (UTC)", value: \.lastHeard) { (row: AircraftRow) in
                        Text(DecodeClock.shared.utcText(row.lastHeard)).monospacedDigit().foregroundStyle(row.shade).help(row.heardHelp)
                    }
                    .width(min: 70, ideal: 105)
                    TableColumn("Last heard (local)", value: \.lastHeard) { (row: AircraftRow) in
                        Text(DecodeClock.shared.localText(row.lastHeard)).monospacedDigit().foregroundStyle(row.shade).help(row.heardHelp)
                    }
                    .width(min: 70, ideal: 105)
                }
            }
            AircraftOutputRow(output: decoders.aircraftOutput, isLive: decoders.settings.adsbLive, hasReceiver: controller.receiver != nil)
            Text("Aircraft stay on the list for 5 minutes after their last message. Gray: not heard for a minute. Aircraft without ADS-B show only an altitude and a squawk.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// Sends the aircraft to a map program the user installed.
private struct AircraftOutputRow: View {
    @Bindable var output: AircraftOutput
    let isLive: Bool
    let hasReceiver: Bool
    @State private var problem: String?
    @State private var showsPorts = false

    var body: some View {
        HStack {
            Toggle("Send to map programs on this Mac", isOn: Binding(get: { output.isOn }, set: { problem = output.setOn($0) }))
                .help("Only programs on this Mac can connect, and nothing is sent to the internet by this app. Off each time the app starts.")
            Button("Ports…") { showsPorts = true }
                .popover(isPresented: $showsPorts) { AircraftPorts(output: output) }
            if let problem {
                Text(problem).foregroundStyle(.orange)
            } else {
                Text(status).foregroundStyle(.secondary)
            }
        }
        .font(.callout)
    }

    private var status: String { output.status(isLive: isLive, hasReceiver: hasReceiver) }
}

/// Which port to give a map program, by the format it reads.
private struct AircraftPorts: View {
    @Bindable var output: AircraftOutput

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("In the map program, enter the address 127.0.0.1 and the port for the format it reads:")
            HStack {
                Text("Beast (readsb, feeders)")
                Spacer()
                TextField("Beast port", value: $output.beastPort, format: .number.grouping(.never)).frame(width: 70).disabled(output.isOn)
            }
            HStack {
                Text("BaseStation, also called SBS")
                Spacer()
                TextField("BaseStation port", value: $output.baseStationPort, format: .number.grouping(.never)).frame(width: 70).disabled(output.isOn)
            }
            Text("Beast carries the messages as received, BaseStation what they say. To change a port, turn sending off first. A map program or feeder may itself use the internet.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .labelsHidden()
        .frame(width: 340)
        .padding()
    }
}

/// What the ADS-B decoder is doing, always one line at least.
private struct AircraftStatus: View {
    let controller: StationController

    static var band: BandPreset? { BandPlan.band(containing: ADSBDecoder.frequencyHz) }

    var body: some View {
        if controller.decoders.settings.adsbLive {
            LiveStatusView(controller: controller, only: "ADS-B")
        } else {
            Text("Live ADS-B is off. Turn it on here or in the Decode menu to list aircraft heard on 1090 MHz.")
                .foregroundStyle(.secondary)
        }
    }
}

/// An aircraft as the table shows it, with values it can sort by.
struct AircraftRow: Identifiable {
    let aircraft: Aircraft
    /// Gray when it has not been heard for a minute.
    let shade: Color
    var id: String { aircraft.id }

    init(_ aircraft: Aircraft, now: Date) {
        self.aircraft = aircraft
        shade = now.timeIntervalSince(aircraft.lastHeard) > 60 ? .secondary : .primary
    }

    var flight: String { aircraft.flight ?? "" }
    /// The registration if it can be worked out, else the address.
    var name: String { aircraft.registration ?? aircraft.id }
    var type: String { aircraft.category ?? "" }
    var altitude: Int { aircraft.onGround ? -10_000 : aircraft.altitudeFeet ?? -20_000 }
    var climb: Double { aircraft.velocity?.verticalRate ?? 0 }
    var speed: Double { aircraft.velocity?.knots ?? -1 }
    var direction: Double { aircraft.velocity?.direction ?? -1 }
    var squawk: String { aircraft.squawk ?? "" }
    var lastHeard: Date { aircraft.lastHeard }

    var altitudeText: String { aircraft.onGround ? "on ground" : aircraft.altitudeFeet.map { "\($0) ft" } ?? "" }
    var climbText: String {
        guard let rate = aircraft.velocity?.verticalRate else { return "" }
        return rate == 0 ? "level" : "\(rate > 0 ? "up" : "down") \(Int(abs(rate))) ft/min"
    }
    var speedText: String { aircraft.velocity?.knots.map { "\(Int($0.rounded())) kn" } ?? "" }
    var directionText: String { aircraft.velocity?.direction.map { "\(Int($0.rounded()) % 360)°" } ?? "" }
    var positionText: String { aircraft.position.map { String(format: "%.4f, %.4f", $0.latitude, $0.longitude) } ?? "" }

    var nameHelp: String {
        var text = "Address \(aircraft.id)"
        if aircraft.id.hasPrefix("~") { text += ", not the aircraft's registered one" }
        switch aircraft.origin {
        case .aircraft: break
        case .radarRelay: text += ". Seen by radar and relayed by a ground station (TIS-B)"
        case .otherBandRelay: text += ". Transmits on 978 MHz and is relayed by a ground station (ADS-R)"
        }
        return text + "."
    }
    var heardHelp: String {
        let level = aircraft.snrDB.map { String(format: ", the last one %.0f dB above the noise", $0) } ?? ""
        return DecodeClock.shared.full(aircraft.lastHeard) + "\n\(aircraft.frames) messages\(level)."
    }
    var speedHelp: String {
        switch aircraft.velocity?.kind {
        case .trueAir?, .indicatedAir?: return "Speed through the air; the direction is where the nose points."
        default: return "Speed over the ground."
        }
    }
}
#endif
