// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(SwiftUI) && canImport(Observation)
import SwiftUI

/// The band list shared by the sidebar's Band menu, the Receiver menu and
/// the scan plan's Add menu: an optional Recent list, then one submenu per
/// service group, then the user's own bands. Each item shows the band's
/// centre frequency, and bands the open receiver cannot tune are greyed out.
struct BandMenuItems: View {
    let controller: StationController
    var showsRecent = true
    let pick: (BandPreset) -> Void

    var body: some View {
        if showsRecent, !controller.recentBands.isEmpty {
            Section("Recent") {
                ForEach(controller.recentBands) { band in item(band) }
            }
            Divider()
        }
        ForEach(BandPlan.groups, id: \.self) { group in
            let bands = BandPlan.presets(in: group)
            Menu(group) {
                ForEach(bands) { band in item(band) }
            }
            .disabled(!bands.contains { controller.canTune($0) })
        }
        if !controller.userBands.isEmpty {
            Menu("Mine") {
                ForEach(controller.userBands) { band in item(band) }
            }
        }
    }

    private func item(_ band: BandPreset) -> some View {
        Button(BandPlan.menuLabel(for: band)) { pick(band) }
            .disabled(!controller.canTune(band))
    }
}
#endif
