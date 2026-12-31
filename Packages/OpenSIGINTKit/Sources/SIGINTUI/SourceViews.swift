// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(SwiftUI) && canImport(CoreGraphics)
import SwiftUI

/// The sidebar's Sources list: one row per source (each RSPduo tuner).
/// Clicking a row shows it in the main waterfall and puts its settings in
/// the Receiver controls below. Live lanes for the other sources and
/// pop-out windows come with the per-source streams of the core refactor.
struct SourcesList: View {
    @Bindable var controller: StationController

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
        }
    }

    /// Green while samples flow, orange while stalled, grey when stopped or
    /// failed (a failed receiver used to keep its green dots).
    private var statusColor: Color {
        guard controller.isRunning, !controller.needsManualRestart else { return .secondary }
        return controller.stallMessage == nil ? .green : .orange
    }

    private func rowView(_ row: SourceRow) -> some View {
        let selected = row.isShownInMain
        return HStack(spacing: 6) {
            Button {
                controller.showInMain(row.channel)
            } label: {
                HStack(spacing: 8) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 7, height: 7)
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 6) {
                            Text(row.title).fontWeight(.semibold)
                            Text(row.frequency).monospacedDigit()
                        }
                        Text(row.detail)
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
        }
        .foregroundStyle(selected ? Color.white : Color.primary)
        .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Color.accentColor : Color.clear))
    }
}
#endif
