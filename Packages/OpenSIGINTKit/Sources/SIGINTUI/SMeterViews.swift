// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(SwiftUI) && canImport(CoreGraphics)
import CoreGraphics
import Foundation
import SIGINTProfiles
import SwiftUI

/// The bar of an S meter: noise dim, signal bright, and a thin mark at the
/// recent peak. Gray while the squelch is closed.
private struct SMeterBar: View {
    let reading: SMeter.Reading?
    let open: Bool
    /// Ticks from the top of the bar, as places on the scale.
    let ticks: [Double]
    /// Ticks as tall as the bar.
    var tallTicks = false

    var body: some View {
        Canvas { context, size in
            let width = Double(size.width)
            func bar(_ from: Double, _ to: Double) -> Path {
                Path(CGRect(x: from * width, y: 0, width: max(to - from, 0) * width, height: Double(size.height)))
            }
            context.fill(bar(0, 1), with: .color(.secondary.opacity(0.25)))
            if let reading {
                let color: Color = open ? .green : .gray
                let noise = min(reading.noise ?? 0, reading.level)
                context.fill(bar(0, noise), with: .color(color.opacity(0.45)))
                context.fill(bar(noise, reading.level), with: .color(color))
            }
            for tick in ticks where tick > 0 && tick < 1 {
                context.fill(Path(CGRect(x: tick * width, y: 0, width: 1, height: tallTicks ? Double(size.height) : 4)),
                             with: .color(.primary.opacity(0.6)))
            }
            if let reading {
                let x = min(max(reading.peak * width - 1, 0), width - 2)
                context.fill(Path(CGRect(x: x, y: 0, width: 2, height: Double(size.height))), with: .color(.primary))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 3))
    }
}

/// The signal meter in the sidebar's Listen section, with the squelch on
/// its scale.
struct SMeterCard: View {
    let controller: StationController
    /// Off while HD Radio sound plays, which the squelch doesn't act on.
    let squelchEnabled: Bool
    @Environment(\.openWindow) private var openWindow

    private static let barHeight: CGFloat = 14

    var body: some View {
        let reading = controller.sMeter.reading
        let basis = reading?.basis
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(reading?.name ?? "––")
                    .font(.title2.weight(.bold).monospacedDigit())
                Spacer(minLength: 0)
                Text(reading?.levelText ?? "")
                    .font(.body.monospacedDigit())
            }
            .lineLimit(1)
            .help("Signal strength in the filter, following the peaks. S9 is \u{2212}73 dBm below 30 MHz and \u{2212}93 dBm above; "
                  + "each S unit below it is 6 dB. It stays the same when you change the receiver's gain.")
            VStack(spacing: 0) {
                scaleNames(sUnits: reading == nil || basis != nil)
                SMeterBar(reading: reading, open: controller.squelchOpen, ticks: Self.marks(sUnits: reading == nil || basis != nil).map { $0.place })
                    .frame(height: Self.barHeight)
                    .help("The dim part is noise, the bright part is the signal above it. The thin mark holds the peak for a second. "
                          + "Gray while the squelch is closed.")
                if let squelch = controller.sMeter.squelch { SquelchHandle(controller: controller, place: squelch.place, text: squelch.text) }
            }
            .disabled(!squelchEnabled)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Signal strength \(reading?.name ?? "none")")
            HStack(spacing: 4) {
                Text(reading?.snrDigits ?? "––").frame(width: 24, alignment: .trailing)
                Text("dB SNR")
                Spacer(minLength: 0)
                Text("Overload: gain down")
                    .fontWeight(.semibold)
                    .foregroundStyle(.orange)
                    .opacity(controller.overloadChannels.contains(controller.displayedChannel) ? 1 : 0)
                    .accessibilityHidden(!controller.overloadChannels.contains(controller.displayedChannel))
            }
            .font(.callout.monospacedDigit())
            .lineLimit(1)
            .help("Signal-to-noise ratio (SNR): how far the signal is above the noise in the filter, judged from the spectrum beside it. "
                  + "Dashes mean only noise is there.")
            if reading?.isEstimate == true {
                HStack(spacing: 8) {
                    Text(basis == .typical ? "Not calibrated, so this is an estimate." : "Calibrated at another gain, so this is an estimate.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("Calibrate…") {
                        controller.calibrationTab = "levels"
                        openWindow(id: CalibrationScene.windowID, value: CalibrationScene.windowValue)
                    }
                    .controlSize(.small)
                    .help("Open the level calibration, which makes these figures exact.")
                }
            }
            Divider()
            HStack(spacing: 8) {
                Toggle("Squelch", isOn: Binding(get: { controller.audio.demod.squelchDB != nil }, set: { controller.setSquelch(on: $0) }))
                    .help("Mute the sound while the signal is weaker than the mark under the scale. Turning it on sets the mark 6 dB above "
                          + "the level now; drag it to change that. It closes 3 dB lower than it opens.")
                Spacer(minLength: 0)
                Text(controller.sMeter.squelch?.text ?? "Off")
                    .monospacedDigit()
                    .oneLine()
            }
            .disabled(!squelchEnabled)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.1)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.secondary.opacity(0.3)))
    }

    private static func marks(sUnits: Bool) -> [(name: String, place: Double)] {
        if sUnits { return SMeterScale.marks.map { ($0.name, SMeterScale.position(dBOverS9: $0.dB)) } }
        return stride(from: -120.0, through: -20, by: 20).map { (SMeter.whole($0), SMeter.place(dBFS: $0)) }
    }

    private func scaleNames(sUnits: Bool) -> some View {
        Canvas { context, size in
            for mark in Self.marks(sUnits: sUnits) {
                let text = context.resolve(Text(mark.name).font(.caption2.weight(mark.name == "9" ? .bold : .regular).monospacedDigit())
                    .foregroundStyle(.primary))
                let width = Double(text.measure(in: size).width), room = Double(size.width)
                // The last ones stay inside the card.
                let x = min(max(mark.place * room - width / 2, 0), room - width)
                context.draw(text, at: CGPoint(x: x, y: size.height / 2), anchor: .leading)
            }
        }
        .frame(height: 15)
        .accessibilityHidden(true)
    }
}

/// The squelch threshold as a pointer under the scale; drag it anywhere
/// along the scale.
private struct SquelchHandle: View {
    let controller: StationController
    let place: Double
    let text: String
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        GeometryReader { geometry in
            let width = Double(geometry.size.width)
            Pointer()
                .fill(Color.primary.opacity(isEnabled ? 1 : 0.4))
                .frame(width: 14, height: 14)
                .offset(x: place * width - 7, y: 2)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                    guard isEnabled, width > 0 else { return }
                    controller.setSquelch(place: Double(drag.location.x) / width)
                })
        }
        .frame(height: 18)
        .help("Squelch: the sound opens when the signal reaches this mark. Drag it along the scale.")
        .accessibilityElement()
        .accessibilityLabel("Squelch level")
        .accessibilityValue(text)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: controller.nudgeSquelch(dB: 1)
            case .decrement: controller.nudgeSquelch(dB: -1)
            @unknown default: break
            }
        }
    }

    private struct Pointer: Shape {
        func path(in rect: CGRect) -> Path {
            Path { path in
                path.move(to: CGPoint(x: rect.midX, y: rect.minY))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + 0.45 * rect.height))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
                path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
                path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + 0.45 * rect.height))
                path.closeSubpath()
            }
        }
    }
}

/// The small meter in the Listen Zoom line, after the frequency: SNR, bar,
/// S value, each in a width of its own so nothing moves.
struct SMeterStrip: View {
    let controller: StationController

    var body: some View {
        let reading = controller.sMeter.reading
        let overload = controller.overloadChannels.contains(controller.displayedChannel)
        HStack(spacing: 8) {
            ZStack(alignment: .trailing) {
                // The widest it gets keeps the room.
                Text("000 dB SNR").hidden()
                Text(overload ? "Overload" : (reading?.snrDigits ?? "––") + " dB SNR")
                    .foregroundStyle(overload ? Color.orange : Color.primary)
            }
            SMeterBar(reading: reading, open: controller.squelchOpen, ticks: [place(of: reading)], tallTicks: true)
                .frame(width: 84, height: 10)
            ZStack(alignment: .trailing) {
                Text(widest(reading)).hidden()
                Text(reading?.shortName ?? "––")
            }
            .fontWeight(.bold)
        }
        .font(.callout.monospacedDigit())
        .oneLine()
        .padding(.leading, 2)
        .padding(.trailing, 8)
        .padding(.vertical, 2)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.12)))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Signal strength \(reading?.name ?? "none"), " + (reading?.snrDB.map { "\($0) dB above the noise" } ?? "only noise")
                            + (overload ? ", receiver overloaded" : ""))
        .help(overload ? "The receiver is overloaded: turn its gain down."
              : "Signal-to-noise ratio, then signal strength on the S scale (the tick is S9). The Listen section in the sidebar has the full meter.")
    }

    private func place(of reading: SMeter.Reading?) -> Double {
        reading != nil && reading?.basis == nil ? 0 : SMeterScale.position(dBOverS9: 0)
    }

    private func widest(_ reading: SMeter.Reading?) -> String {
        guard let reading, reading.basis == nil else { return reading?.isEstimate == true ? "about S9+00" : "S9+00" }
        return "\u{2212}100 dBFS"
    }
}
#endif
