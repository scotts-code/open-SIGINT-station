// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(MetalKit) && canImport(SwiftUI)
import Foundation
import SIGINTDecode
import SwiftUI

/// The weather balloons heard between 400 and 406 MHz, one row each.
struct BalloonsTab: View {
    let controller: StationController

    static var band: BandPreset? { BandPlan.band(containing: 403e6) }

    var body: some View {
        let decoders = controller.decoders
        // A recording has its own times: there, "now" is the newest frame.
        let newest: Date = decoders.balloons.map(\.lastHeard).max() ?? Date()
        let now: Date = controller.receiver == nil ? newest : Date()
        let rows: [BalloonRow] = decoders.balloons.map { BalloonRow($0, now: now) }
        VStack(alignment: .leading, spacing: 6) {
            status
            HStack {
                Toggle("Live Weather Balloons", isOn: Binding(get: { decoders.settings.sondeLive }, set: { decoders.settings.sondeLive = $0 }))
                Button("Tune to 400-406 MHz") {
                    if let band = Self.band { controller.tune(toBand: band) }
                }
                .disabled(controller.receiver == nil || Self.band == nil)
                Spacer()
                Text(rows.count == 1 ? "1 balloon" : "\(rows.count) balloons").foregroundStyle(.secondary)
                #if os(macOS)
                Button("Export CSV…") { DecoderPanels.save(text: decoders.balloonsCSV(), name: "balloons.csv") }
                    .disabled(rows.isEmpty)
                    .help("Saves the list as a CSV file. It is kept in memory only until you export it.")
                #endif
                Button("Clear") { decoders.clearBalloons() }
                    .disabled(rows.isEmpty)
            }
            BalloonTable(rows: rows)
            Text("US weather stations release balloons twice a day, up to an hour before 00:00 and 12:00 UTC, and more often in severe weather. Balloons stay on the list for 4 hours after their last message. Gray: not heard for a minute.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var status: some View {
        if controller.decoders.settings.sondeLive {
            LiveStatusView(controller: controller, only: "Weather balloons")
        } else {
            Text("Live weather balloons are off. Turn them on here or in the Decode menu to list balloons heard on 400 to 406 MHz.")
                .foregroundStyle(.secondary)
        }
    }
}

private struct BalloonTable: View {
    let rows: [BalloonRow]
    @State private var selection: BalloonRow.ID?
    @State private var order = [KeyPathComparator(\BalloonRow.lastHeard, order: .reverse)]

    var body: some View {
        Table(rows.sorted(using: order), selection: $selection, sortOrder: $order) {
            Group {
                TableColumn("Type", value: \.sonde.type) { (row: BalloonRow) in BalloonCell(row, row.sonde.type).help(row.typeHelp) }
                    .width(min: 80, ideal: 120)
                TableColumn("Serial number", value: \.serial) { (row: BalloonRow) in BalloonCell(row, row.serial) }
                    .width(min: 70, ideal: 90)
                TableColumn("Frequency", value: \.frequency) { (row: BalloonRow) in BalloonCell(row, row.frequencyText) }
                    .width(min: 80, ideal: 95)
                TableColumn("Height", value: \.height) { (row: BalloonRow) in BalloonCell(row, row.heightText).help(row.heightHelp) }
                    .width(min: 60, ideal: 75)
                TableColumn("Climb", value: \.climb) { (row: BalloonRow) in BalloonCell(row, row.climbText) }
                    .width(min: 80, ideal: 100)
                TableColumn("Speed", value: \.speed) { (row: BalloonRow) in BalloonCell(row, row.speedText) }
                    .width(min: 50, ideal: 60)
                TableColumn("Direction", value: \.direction) { (row: BalloonRow) in BalloonCell(row, row.directionText) }
                    .width(min: 50, ideal: 60)
            }
            Group {
                TableColumn("Position", value: \.positionText) { (row: BalloonRow) in BalloonCell(row, row.positionText).textSelection(.enabled) }
                    .width(min: 110, ideal: 140)
                TableColumn("Temperature", value: \.temperature) { (row: BalloonRow) in BalloonCell(row, row.temperatureText).help(row.sensorHelp) }
                    .width(min: 65, ideal: 80)
                TableColumn("Humidity", value: \.humidity) { (row: BalloonRow) in BalloonCell(row, row.humidityText).help(row.sensorHelp) }
                    .width(min: 55, ideal: 65)
                TableColumn("Pressure", value: \.pressure) { (row: BalloonRow) in
                    BalloonCell(row, row.pressureText).help("Shown for the kinds that measure it (RS41-SGP). Others work it out from the height on the ground.")
                }
                .width(min: 60, ideal: 75)
                TableColumn("Last heard (UTC)", value: \.lastHeard) { (row: BalloonRow) in
                    BalloonCell(row, DecodeClock.shared.utcText(row.lastHeard)).help(row.heardHelp)
                }
                .width(min: 70, ideal: 105)
                TableColumn("Last heard (local)", value: \.lastHeard) { (row: BalloonRow) in
                    BalloonCell(row, DecodeClock.shared.localText(row.lastHeard)).help(row.heardHelp)
                }
                .width(min: 70, ideal: 105)
            }
        }
    }
}

/// One value, gray once its balloon has gone quiet.
private struct BalloonCell: View {
    let text: String
    let isOld: Bool

    init(_ row: BalloonRow, _ text: String) {
        self.text = text
        isOld = row.isOld
    }

    var body: some View {
        Text(text).monospacedDigit().foregroundStyle(isOld ? Color.secondary : Color.primary)
    }
}
#endif
