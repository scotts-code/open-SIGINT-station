// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTCore
import SIGINTDisplay

/// The details pane at the right of the main window: a close look at the
/// active box, kept in step with it while the pane is open.
extension StationController {
    /// What the pane shows, while it is open.
    struct DetailsTarget: Equatable {
        /// The box's number.
        var id: Int
        var region: WaterfallRegion
    }

    // MARK: A detection

    /// Picks a carrier of the list for the details pane. The active box stays
    /// on the waterfall, and comes back to the pane when it is clicked or the
    /// carrier is let go.
    public func selectCarrier(_ carrier: TrackedCarrier?) { selectedCarrier = carrier }

    /// The picked carrier's newest measurements, while it is on.
    func followSelectedCarrier() {
        guard let picked = selectedCarrier else { return }
        if let now = carriers.first(where: { $0.id == picked.id }) {
            if now != picked { selectedCarrier = now }
        } else if picked.isOn {
            selectedCarrier?.isOn = false
        }
    }

    /// A box around the picked carrier over the last 20 seconds at most, for
    /// its close look. It becomes the active box.
    func showSelectedCarrierCloseUp() {
        if let carrier = selectedCarrier { selectBox(around: carrier) }
    }

    /// Check Signal for the picked carrier, which needs a marker on it: one
    /// that is there already, or a new one. Returns the marker.
    @discardableResult
    func checkSelectedCarrier() -> MeasureMarker? {
        guard let carrier = selectedCarrier else { return nil }
        let marker = markers.last { carrier.frequency.contains($0.frequency) } ?? placeSpectrumMarker(frequency: carrier.centerFrequency)
        signalCheck.check(marker: marker.id)
        return marker
    }

    /// The marker of a Check Signal made on the picked carrier.
    var selectedCarrierCheck: MeasureMarker? {
        guard let carrier = selectedCarrier, let id = signalCheck.markerID, let marker = marker(id: id),
              carrier.frequency.contains(marker.frequency) else { return nil }
        return marker
    }

    /// The detected event a box was made from, while it is remembered.
    func detectedEvent(inBox id: Int) -> SpectrumEvent? {
        eventBoxes[id].flatMap { event in spectrumEvents.events.last { $0.id == event } }
    }

    // MARK: A box

    /// Raw samples the pane takes from the buffer by itself; for a larger box
    /// it waits for a click. 40 million are 320 MB for a moment.
    nonisolated static let detailsSampleLimit = 40_000_000
    /// Samples, once cut to the box's band, that it measures by itself.
    nonisolated static let detailsMeasureLimit = 4_000_000

    var detailsTarget: DetailsTarget? {
        guard layout.showsDetails, let box = activeSelection, !box.isHidden else { return nil }
        return DetailsTarget(id: box.id, region: box.region)
    }

    /// The box is large, so its close look waits for a click.
    var detailsWait: Bool {
        guard let target = detailsTarget else { return false }
        return detailsInspector == nil && target.region.samples.count > Self.detailsSampleLimit && hasRawSignal(target.region)
    }

    func hasRawSignal(_ region: WaterfallRegion) -> Bool { coverage(of: region).state != .displayOnly }

    /// Brings the pane's close look in line with the active box: starts one
    /// for a new box, and lets go of the last one's signal.
    /// - Parameter asked: the user asked for it, so a large box is fine.
    func updateDetails(asked: Bool = false) {
        let target = detailsTarget
        if let shown = detailsInspector {
            if let target, shown.selectionID == target.id, detailsRegion == target.region { return }
            shown.stop()
            detailsInspector = nil
        }
        detailsTask?.cancel()
        guard let target, hasRawSignal(target.region), asked || target.region.samples.count <= Self.detailsSampleLimit else { return }
        let inspector = InspectorController(id: 0, station: self, region: target.region)
        inspector.selectionID = target.id
        detailsInspector = inspector
        detailsRegion = target.region
        detailsTask = Task { [weak self] in
            // Going quickly through several boxes cuts out only the last.
            if !asked { try? await Task.sleep(for: .milliseconds(150)) }
            guard !Task.isCancelled else { return }
            await inspector.loadRegion()
            guard self?.detailsInspector === inspector, let extract = inspector.extract, extract.count <= Self.detailsMeasureLimit else { return }
            await inspector.measure()
        }
    }

    /// The pane's box in an inspector window of its own, with the signal the
    /// pane has already cut out. Returns the window's id.
    func openDetailsInWindow() -> Int? {
        guard let target = detailsTarget else { return nil }
        let id = openInspector(for: target.region, with: detailsInspector?.extract)
        if detailsInspector?.hasMeasured == true { inspector(id: id)?.measuresWhenLoaded = true }
        return id
    }

    /// Listens at the box's band, as Listen in its inspector does.
    func listenToDetails() {
        guard let target = detailsTarget else { return }
        (detailsInspector ?? InspectorController(id: 0, station: self, region: target.region)).listen()
    }

    /// The pane's lines about a box: what is known without measuring, then
    /// what the measurement of `signal` adds.
    func detailsFacts(of region: WaterfallRegion) -> [DetailsFact] {
        let center = (region.frequency.lowerBound + region.frequency.upperBound) / 2
        var facts = [DetailsFact(name: "Center", value: FrequencyFormatting.string(hertz: center, decimals: 4)),
                     DetailsFact(name: "Width", value: region.widthText),
                     DetailsFact(name: "Time", value: clockText(startOf: region) + ", " + region.durationText)]
        guard let shown = detailsInspector, detailsRegion == region else { return facts }
        let signals = shown.signalList.filter { $0.signalID != nil }
        let found: String = shown.hasMeasured ? (signals.isEmpty ? "None found" : "\(signals.count) found")
            : shown.isMeasuring || shown.isWorking ? "Measuring…" : "Not measured"
        facts.append(DetailsFact(name: "Signals", value: found))
        return facts
    }
}

/// One line of the details pane.
struct DetailsFact: Identifiable, Equatable {
    var name: String
    var value: String
    var id: String { name }
}

extension InspectorController {
    /// The signal the details pane tells about: the one picked, else the
    /// strongest.
    var detailsSignal: SignalListItem? {
        signalList.first { $0.signalID != nil && $0.signalID == selectedSignalID } ?? signalList.first { $0.signalID != nil }
    }
}
#endif
