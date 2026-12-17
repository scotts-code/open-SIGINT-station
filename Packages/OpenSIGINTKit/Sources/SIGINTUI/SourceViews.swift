// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(SwiftUI) && canImport(CoreGraphics)
import SIGINTCore
import SIGINTDisplay
import SwiftUI

/// The sidebar's Sources list: one row per source (each RSPduo tuner).
/// Clicking a row shows it in the main waterfall and puts its settings in
/// the Receiver controls below; the window button moves it into its own
/// window.
struct SourcesList: View {
    @Bindable var controller: StationController
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        let rows = controller.sourceRows
        VStack(alignment: .leading, spacing: 2) {
            if let profile = controller.receiver?.profile {
                Text(SourceList.deviceTitle(profile: profile, channels: controller.channelSettings.count))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(rows) { row in
                rowView(row)
            }
            if rows.count > 1 {
                Toggle("Show other sources under the waterfall", isOn: $controller.showSourceLanes)
                    .font(.caption)
                    .padding(.top, 2)
                    .help("Draws a small live waterfall for each source the main waterfall isn't showing. Off saves their processing.")
            }
        }
    }

    private func rowView(_ row: SourceRow) -> some View {
        let selected = row.isShownInMain
        return HStack(spacing: 6) {
            Button {
                if row.isPoppedOut { dismissWindow(id: SourceScene.windowID, value: row.channel) }
                controller.showInMain(row.channel)
            } label: {
                HStack(spacing: 8) {
                    Circle()
                        .fill(controller.isRunning ? Color.green : Color.secondary)
                        .frame(width: 7, height: 7)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(row.title).fontWeight(.semibold)
                        Text(row.isPoppedOut ? row.detail + " · own window" : row.detail)
                            .font(.caption)
                            .foregroundStyle(selected ? Color.white.opacity(0.85) : Color.secondary)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(selected ? "Shown in the main waterfall; its settings are below." : "Show this source in the main waterfall and set it up below.")
            if controller.channelSettings.count > 1 {
                Button {
                    if row.isPoppedOut {
                        dismissWindow(id: SourceScene.windowID, value: row.channel)
                        controller.bringBack(row.channel)
                    } else {
                        controller.popOut(row.channel)
                        openWindow(id: SourceScene.windowID, value: row.channel)
                    }
                } label: {
                    Image(systemName: row.isPoppedOut ? "arrow.down.right.and.arrow.up.left" : "macwindow.on.rectangle")
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(row.isPoppedOut ? "Bring \(row.title) back" : "Pop out \(row.title)")
                .help(row.isPoppedOut ? "Close its window and bring it back under the main waterfall."
                                      : "Show this source in its own window.")
                .padding(.trailing, 4)
            }
        }
        .foregroundStyle(selected ? Color.white : Color.primary)
        .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Color.accentColor : Color.clear))
        .contextMenu {
            Button("Show in Main Waterfall") { controller.showInMain(row.channel) }
                .disabled(selected)
            if row.isPoppedOut {
                Button("Bring Back") {
                    dismissWindow(id: SourceScene.windowID, value: row.channel)
                    controller.bringBack(row.channel)
                }
            } else {
                Button("Pop Out") {
                    controller.popOut(row.channel)
                    openWindow(id: SourceScene.windowID, value: row.channel)
                }
                .disabled(!controller.canPopOut(row.channel))
            }
        }
    }
}

/// A source's small live waterfall, as a lane under the main waterfall or
/// filling its own window.
struct SourceLaneView: View {
    let controller: StationController
    let channel: Int

    var body: some View {
        let lane = controller.lanes[channel]
        let image = lane.flatMap { WaterfallImage.make(lines: $0.lines, columns: SourceLanes.fftSize, scale: $0.scale,
                                                     colorMap: controller.waterfall.colorMap) }
        let drawn = CGFloat(lane?.lines.count ?? 0) / CGFloat(SourceLanes.lineLimit)
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))
            guard let image else { return }
            context.draw(Image(decorative: image, scale: 1).interpolation(.medium),
                         in: CGRect(x: 0, y: 0, width: size.width, height: size.height * drawn))
            if let lane, lane.sampleRate > 0, let center = lane.centerFrequency {
                let low = FrequencyFormatting.compact(hertz: center - lane.sampleRate / 2)
                let high = FrequencyFormatting.compact(hertz: center + lane.sampleRate / 2)
                let style = { (text: String) in Text(text).font(.caption2).foregroundColor(.white.opacity(0.8)) }
                context.draw(style(low), at: CGPoint(x: 4, y: size.height - 3), anchor: .bottomLeading)
                context.draw(style(high), at: CGPoint(x: size.width - 4, y: size.height - 3), anchor: .bottomTrailing)
            }
        }
        .overlay {
            if lane == nil {
                Text(controller.isRunning ? "Waiting for lines…" : "Not streaming")
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.7))
            }
        }
    }
}

/// A lane under the main waterfall: the source's name, buttons to swap it
/// into the main waterfall or pop it out, and its waterfall.
struct SourceLaneStrip: View {
    let controller: StationController
    let channel: Int
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let row = controller.sourceRows.first { $0.channel == channel }
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(row.map { "\($0.title) · \($0.detail)" } ?? controller.sourceTitle(channel))
                    .font(.caption)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                Spacer()
                Button("Show in Main Waterfall") { controller.showInMain(channel) }
                    .help("Swap: this source goes into the main waterfall and the one there becomes a lane.")
                Button("Pop Out") {
                    controller.popOut(channel)
                    openWindow(id: SourceScene.windowID, value: channel)
                }
                .help("Show this source in its own window.")
            }
            .controlSize(.small)
            .buttonStyle(.borderless)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            SourceLaneView(controller: controller, channel: channel)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { controller.showInMain(channel) }
                .help("A live preview of this source (1024-point FFT, 15 lines a second, its own colour range). Double-click to show it in the main waterfall.")
        }
    }
}

/// A source in its own window.
public struct SourceScene: Scene {
    public static let windowID = "source"
    let controller: StationController

    public init(controller: StationController) {
        self.controller = controller
    }

    public var body: some Scene {
        WindowGroup("Source", id: Self.windowID, for: Int.self) { $channel in
            SourceWindow(controller: controller, channel: channel ?? 1)
                #if os(macOS)
                .frame(minWidth: 520, minHeight: 280)
                #endif
        }
        #if os(macOS)
        .defaultSize(width: 900, height: 420)
        #endif
    }
}

struct SourceWindow: View {
    @Bindable var controller: StationController
    let channel: Int
    @Environment(\.dismiss) private var dismiss
    @State private var frequencyText = ""

    var body: some View {
        let row = controller.sourceRows.first { $0.channel == channel }
        Group {
            if let row {
                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        Text(row.title).font(.headline)
                        Text(row.detail).foregroundStyle(.secondary).lineLimit(1)
                        Spacer()
                        Text("MHz")
                        TextField("Frequency", text: $frequencyText)
                            .textFieldStyle(.roundedBorder)
                            .monospacedDigit()
                            .frame(width: 120)
                            .onSubmit(retune)
                            .help("This source's center frequency in MHz. Type a value and press Return.")
                        Button("Show in Main Waterfall") {
                            controller.showInMain(channel)
                            dismiss()
                        }
                        .help("Close this window and show the source in the main waterfall.")
                    }
                    .padding(10)
                    Divider()
                    SourceLaneView(controller: controller, channel: channel)
                }
                .navigationTitle("\(row.title) · \(row.detail)")
            } else {
                Text("This source isn't open: turn on Dual tuner, or open the receiver again.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear {
            // A window brought back when the app reopens.
            if !controller.poppedOutSources.contains(channel) { controller.popOut(channel) }
            syncFrequencyText()
        }
        .onChange(of: controller.channelSettings) { syncFrequencyText() }
        .onDisappear { controller.bringBack(channel) }
    }

    private func syncFrequencyText() {
        guard controller.channelSettings.indices.contains(channel) else { return }
        frequencyText = String(format: "%.6f", controller.channelSettings[channel].centerFrequencyHz / 1e6)
    }

    private func retune() {
        if let mhz = Double(frequencyText) {
            controller.updateSettings(forChannel: channel) { $0.centerFrequencyHz = mhz * 1e6 }
        }
        syncFrequencyText()
    }
}
#endif
