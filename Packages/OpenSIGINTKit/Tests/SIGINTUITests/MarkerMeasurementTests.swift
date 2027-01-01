// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTDisplay
import SIGINTSources
@testable import SIGINTUI
import XCTest

@MainActor
final class MarkerMeasurementTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeController() -> StationController {
        StationController(drivers: [SimulatedReceiverDriver()],
                          profileDirectory: directory.appendingPathComponent("Profiles"),
                          recordingsDirectory: directory.appendingPathComponent("Recordings"),
                          historyRows: 64,
                          sessionURL: directory.appendingPathComponent("session.json"))
    }

    /// 1000 bins of 1 kHz around 7 MHz (6.5 to 7.5 MHz), noise at -100 dBFS,
    /// signals at bins 300 (-60, 3 bins wide) and 700 (-50, 1 bin).
    private func feed(_ controller: StationController) {
        var bins = [Float](repeating: -100, count: 1_000)
        bins[299] = -66
        bins[300] = -60
        bins[301] = -66
        bins[700] = -50
        controller.receive(WaterfallRow(powerDB: bins, centerFrequency: 7e6, sampleRate: 1e6, sampleIndex: 1_000_000))
    }

    func testPeakSearchMovesTheActiveMarker() async throws {
        let controller = makeController()
        feed(controller)
        XCTAssertTrue(controller.markerToHighestPeak())
        XCTAssertEqual(controller.markers.count, 1)
        XCTAssertEqual(controller.markers[0].frequency, 6.5e6 + 700_500, accuracy: 10)
        XCTAssertTrue(controller.markerToNextPeak(.left))
        XCTAssertEqual(controller.markers[0].frequency, 6.5e6 + 300_500, accuracy: 10)
        XCTAssertFalse(controller.markerToNextPeak(.left))
        XCTAssertTrue(controller.addMarkerAtNextPeak())
        XCTAssertEqual(controller.markers.map(\.name), ["A", "B"])
        XCTAssertEqual(controller.markers[1].frequency, 6.5e6 + 700_500, accuracy: 10)
    }

    func testClickSnapsToANearbyPeakOnlyWhenOn() async throws {
        let controller = makeController()
        feed(controller)
        XCTAssertEqual(controller.markerFrequency(near: 7.2e6 - 2_000, tolerance: 5_000), 7.2005e6, accuracy: 10)
        // Nothing near: where clicked.
        XCTAssertEqual(controller.markerFrequency(near: 7.0e6, tolerance: 5_000), 7.0e6)
        controller.setSnapMarkersToPeaks(false)
        XCTAssertEqual(controller.markerFrequency(near: 7.2e6 - 2_000, tolerance: 5_000), 7.198e6)
    }

    func testMeasurementBetweenTwoPeaks() async throws {
        let controller = makeController()
        feed(controller)
        XCTAssertTrue(controller.measureTwoStrongestPeaks())
        XCTAssertEqual(controller.measurementBars.count, 1)
        let m = try XCTUnwrap(controller.pairMeasurement)
        XCTAssertEqual(m.deltaHz, 400_000, accuracy: 10)
        XCTAssertEqual(m.unit, "dBFS")
        XCTAssertEqual(m.fromPeak ?? 0, -60, accuracy: 0.01)
        XCTAssertEqual(m.toPeak ?? 0, -50, accuracy: 0.01)
        XCTAssertEqual(m.deltaPeakDB ?? 0, 10, accuracy: 0.01)
        // The 3-bin signal's average is under its peak; the 1-bin one's is the peak.
        XCTAssertLessThan(m.fromAverage ?? 0, -60)
        XCTAssertEqual(m.toAverage ?? 0, -50, accuracy: 0.01)
        XCTAssertTrue(m.headline.hasPrefix("B−A  Δf +400.000 kHz · Δpk +10.0 dB"), m.headline)
        XCTAssertTrue(m.detail(for: m.from).hasPrefix("A  pk -60.0 · avg"), m.detail(for: m.from))
        XCTAssertNotNil(m.betweenDetail)
        // The kept bar is drawn once, not again as the live pair's bar.
        XCTAssertEqual(controller.visibleMeasurements.count, 1)
        XCTAssertNotNil(controller.visibleMeasurements.first?.bar)
    }

    /// The bar's text keeps its length whatever the levels are, so it holds
    /// still, and says when a marker is off screen.
    func testBarTextHoldsStillAndNamesAMarkerOffScreen() async throws {
        let controller = makeController()
        feed(controller)
        XCTAssertTrue(controller.measureTwoStrongestPeaks())
        let quiet = try XCTUnwrap(controller.visibleMeasurements.first?.measurement)
        var loud = quiet, lost = quiet
        loud.fromOffsetDB = 35
        loud.toOffsetDB = 25
        lost.fromSignal = nil
        XCTAssertEqual(loud.barHeadline.count, quiet.barHeadline.count)
        XCTAssertEqual(loud.barHeadline.count, quiet.barHeadlineWithLevels.count)
        XCTAssertEqual(loud.barLevels(for: loud.to).count, quiet.barLevels(for: quiet.to).count)
        // No signal at a marker: words, not blanks.
        XCTAssertTrue(lost.barHeadline.hasSuffix(" · no signal at " + quiet.from.name), lost.barHeadline)
        XCTAssertEqual(lost.barLevels(for: lost.from), quiet.from.name + ": no signal")
        XCTAssertEqual(lost.barHeadlineWithLevels, quiet.barHeadlineWithLevels)
        lost.toSignal = nil
        XCTAssertEqual(lost.missingSignalNote, "no signal at \(quiet.from.name) or \(quiet.to.name)")
        XCTAssertEqual(MarkerMeasurement.steady(-69.94, signed: false), "−69.9")
        XCTAssertEqual(MarkerMeasurement.steady(-120.5, signed: true), "−120.5")
        XCTAssertEqual(MarkerMeasurement.steady(9, signed: true), "\u{2007}+9.0")
        let off = quiet.barLevels(for: quiet.to, offScreen: true)
        XCTAssertTrue(off.hasPrefix(quiet.to.name + " is off screen at 7.20"), off)
    }

    /// The badge reads the same level difference as the bar and the list, and
    /// none where a marker has no signal.
    func testBadgeAgreesWithTheBar() async throws {
        let controller = makeController()
        feed(controller)
        XCTAssertTrue(controller.measureTwoStrongestPeaks())
        let measurement = try XCTUnwrap(controller.pairMeasurement)
        let delta = try XCTUnwrap(measurement.deltaPeakDB)
        let readout = try XCTUnwrap(controller.markerReadout)
        XCTAssertTrue(controller.markerReadoutForms.contains { $0.count == readout.count })
        XCTAssertTrue(readout.hasSuffix("Δpk " + MarkerMeasurement.steady(delta, signed: true) + " dB"), readout)
        controller.setMarkerFrequency(id: measurement.to.id, to: 6.95e6)
        XCTAssertNil(controller.pairMeasurement?.deltaPeakDB)
        let quiet = try XCTUnwrap(controller.markerReadout)
        XCTAssertTrue(quiet.hasSuffix(" · " + measurement.to.name + ": no signal"), quiet)
        // The chip leaves room for either text.
        XCTAssertTrue(controller.markerReadoutForms.contains(quiet))
    }

    /// To a marker the receiver doesn't cover there is a distance, but no
    /// level, no band power and nothing made up from the part received.
    func testAMarkerOutsideTheSpanIsNotMeasured() async throws {
        let controller = makeController()
        feed(controller)
        XCTAssertTrue(controller.measureTwoStrongestPeaks())
        let both = try XCTUnwrap(controller.pairMeasurement)
        XCTAssertTrue(both.notReceived.isEmpty)
        XCTAssertNotNil(both.between)

        controller.setMarkerFrequency(id: both.from.id, to: 224.256e6)
        let far = try XCTUnwrap(controller.pairMeasurement)
        XCTAssertEqual(far.notReceived.map(\.id), [both.from.id])
        XCTAssertNil(far.between)
        XCTAssertNotNil(far.toSignal, "the received one keeps its reading")
        XCTAssertEqual(far.detail(for: far.from), "A  not received: outside 6.500–7.500 MHz")
        XCTAssertEqual(far.betweenDetail, "Band A–B  can't be measured: A is not received")
        let readout = try XCTUnwrap(controller.markerReadout)
        XCTAssertTrue(readout.hasSuffix(" · A: not received"), readout)
        XCTAssertTrue(controller.markerReadoutForms.contains(readout))

        // Just past the edge, beside a signal at the edge, is outside too.
        controller.setMarkerFrequency(id: both.from.id, to: 7.5005e6)
        XCTAssertEqual(controller.pairMeasurement?.notReceived.count, 1)
        controller.setMarkerFrequency(id: both.to.id, to: 100e6)
        XCTAssertEqual(controller.pairMeasurement?.betweenDetail, "Band A–B  can't be measured: A and B are not received")
    }

    /// The text holds still between refreshes, a weak signal's flicker does
    /// not reach it, and a signal that really stops is reported.
    func testReadingsAreSteadyAndShared() async throws {
        let controller = makeController()
        var time = 100.0
        var index = 1_000_000
        controller.markerClock = { time }
        func line(weak: Float) {
            var bins = (0 ..< 1_000).map { Float(-100) + Float(($0 * 7 + index / 1_000) % 5) * 0.2 }
            bins[300] = weak
            bins[700] = -50 + Float(index / 1_000 % 3)
            controller.receive(WaterfallRow(powerDB: bins, centerFrequency: 7e6, sampleRate: 1e6, sampleIndex: index))
            index += 1_000
            time += 1.0 / 30
        }
        line(weak: -90)
        let a = controller.placeSpectrumMarker(frequency: 6.8005e6)
        controller.placeSpectrumMarker(frequency: 7.2005e6)
        var texts: [String] = []
        // A line that is under the noise's edge two times in three.
        for i in 0 ..< 150 {
            line(weak: i % 3 == 0 ? -90 : -97)
            let bar = try XCTUnwrap(controller.visibleMeasurements.first?.measurement)
            XCTAssertEqual(bar, controller.pairMeasurement)
            XCTAssertNil(bar.missingSignalNote, "line \(i)")
            XCTAssertEqual(controller.signalMarks(for: bar).count, 2)
            if texts.last != bar.barHeadline { texts.append(bar.barHeadline) }
        }
        XCTAssertLessThanOrEqual(texts.count, 13, "at most about twice a second over 5 s")
        // It stops: still shown a second later, gone within three.
        for _ in 0 ..< 30 { line(weak: -100) }
        XCTAssertNotNil(controller.pairMeasurement?.fromSignal)
        for _ in 0 ..< 60 { line(weak: -100) }
        XCTAssertEqual(controller.pairMeasurement?.missingSignalNote, "no signal at A")
        // One short burst doesn't bring it back; a lasting signal does.
        for _ in 0 ..< 10 { line(weak: -80) }
        for _ in 0 ..< 60 { line(weak: -100) }
        XCTAssertNil(controller.pairMeasurement?.fromSignal)
        for _ in 0 ..< 90 { line(weak: -80) }
        XCTAssertEqual(try XCTUnwrap(controller.pairMeasurement?.fromPeak), -80, accuracy: 0.1)
        // A moved marker is read at once.
        controller.setMarkerFrequency(id: a.id, to: 6.95e6)
        XCTAssertNil(controller.pairMeasurement?.fromSignal)
        line(weak: -80)
        XCTAssertNil(controller.pairMeasurement?.fromSignal)
        controller.clearMarkers()
        line(weak: -80)
        XCTAssertTrue(controller.markerReadings.isEmpty)
    }

    /// Scott's 881 MHz view: a cellular carrier from 0.3 MHz above the lower
    /// end fills the rest of the span, and its level moves with the traffic.
    /// The marker in the middle of it used to say "no signal" now and then,
    /// because the median was the carrier itself.
    func testAWideSignalIsNotTakenForNoise() async throws {
        let controller = makeController()
        var time = 100.0
        controller.markerClock = { time }
        var random = SystemRandomNumberGenerator()
        func ripple() -> Float { Float.random(in: -5 ... 3, using: &random) }
        func line(_ number: Int, carrier: Bool) {
            let load: Float = number / 20 % 2 == 0 ? 0 : -9
            let bins = (0 ..< 2_048).map { i -> Float in
                let edge = Float(min(i, 2_047 - i)) / 2_048
                let slope: Float = edge < 0.1 ? (0.1 - edge) * 300 : 0
                return (carrier && i > 307 ? -75 + load : -96) + ripple() - slope
            }
            controller.receive(WaterfallRow(powerDB: bins, centerFrequency: 881e6, sampleRate: 2e6, sampleIndex: 1_000_000 + number * 66_667))
            time += 1.0 / 30
        }
        line(0, carrier: true)
        controller.placeSpectrumMarker(frequency: 880.15e6)
        let inside = controller.placeSpectrumMarker(frequency: 881.434e6)
        for number in 1 ..< 120 {
            line(number, carrier: true)
            let signal = try XCTUnwrap(controller.pairMeasurement?.toSignal, "line \(number)")
            if number > 40 { XCTAssertEqual(signal.averageDB, -78, accuracy: 6) }
        }
        XCTAssertNil(controller.pairMeasurement?.fromSignal, "the quiet part stays quiet")
        // With the carrier gone it says so: the filter's slopes are not
        // taken for the noise.
        for number in 120 ..< 240 { line(number, carrier: false) }
        XCTAssertEqual(controller.markers.last?.id, inside.id)
        XCTAssertNil(controller.pairMeasurement?.toSignal)
    }

    /// Two markers in one wide signal compare the levels around each, not the
    /// signal with itself.
    func testTwoMarkersInOneSignalReadTheirOwnParts() async throws {
        let controller = makeController()
        var time = 100.0
        controller.markerClock = { time }
        // From bin 1,000 up a carrier at -60, its upper part 5 dB lower.
        // `cut`: a dip between the two parts.
        func line(_ number: Int, cut: Bool = false) {
            let bins = (0 ..< 4_096).map { i -> Float in
                if i < 1_000 || (cut && (2_490 ..< 2_510).contains(i)) { return -90 }
                return (i < 2_500 ? -60 : -65) + (i % 7 == 0 ? 2 : 0)
            }
            controller.receive(WaterfallRow(powerDB: bins, centerFrequency: 882.4e6, sampleRate: 6e6, sampleIndex: number * 200_000))
            time += 1.0 / 30
        }
        line(0)
        controller.placeSpectrumMarker(frequency: 881.65e6)
        controller.placeSpectrumMarker(frequency: 883.97e6)
        for number in 1 ..< 60 { line(number) }
        let m = try XCTUnwrap(controller.pairMeasurement)
        XCTAssertTrue(m.sameSignal)
        XCTAssertEqual(try XCTUnwrap(m.deltaPeakDB), -5, accuracy: 0.1)
        XCTAssertEqual(try XCTUnwrap(m.deltaAverageDB), -5, accuracy: 0.2)
        XCTAssertTrue(m.detail(for: m.from).hasSuffix(" kHz around it"), m.detail(for: m.from))
        // The marks on the trace are of the same parts.
        let marks = controller.signalMarks(for: m)
        XCTAssertEqual(marks.map(\.peakHz)[0], 881.65e6, accuracy: 61e3)
        XCTAssertEqual(marks.map(\.peakHz)[1], 883.97e6, accuracy: 61e3)
        // Cut in two for a moment: nothing changes. For longer: two signals.
        for number in 60 ..< 90 { line(number, cut: true) }
        XCTAssertTrue(try XCTUnwrap(controller.pairMeasurement).sameSignal)
        for number in 90 ..< 200 { line(number, cut: true) }
        let two = try XCTUnwrap(controller.pairMeasurement)
        XCTAssertFalse(two.sameSignal)
        XCTAssertGreaterThan(try XCTUnwrap(two.fromSignal).widthHz, 2e6)
    }

    /// Zoomed inside a wide signal, the noise comes from the whole capture.
    func testNoiseWhenZoomedInsideAWideSignal() async throws {
        let controller = makeController()
        let whole = (0 ..< 8_192).map { Float($0 > 2_000 ? -75 : -96) }
        let zoomed = [Float](repeating: -81, count: 4_096)
        let noise = controller.markerNoise(zoomed, span: 7e6 ... 7.25e6, whole: whole, wholeSpan: 6e6 ... 8e6)
        // Bins a quarter as wide hold a quarter of the noise.
        XCTAssertEqual(try XCTUnwrap(noise), -102, accuracy: 0.1)
        let plain = controller.markerNoise([Float](repeating: -102, count: 4_096), span: 6e6 ... 6.25e6, whole: whole, wholeSpan: 6e6 ... 8e6)
        XCTAssertEqual(try XCTUnwrap(plain), -102, accuracy: 0.1)
    }

    /// A locked marker stays put whatever is done to it, until unlocked.
    func testALockedMarkerCannotBeMovedChangedOrRemoved() async throws {
        let controller = makeController()
        feed(controller)
        XCTAssertTrue(controller.markerToHighestPeak())
        let marker = controller.markers[0]
        controller.setMarkerLocked(id: marker.id, true)
        controller.moveMarker(id: marker.id, to: 6.9e6)
        controller.setMarkerFrequency(id: marker.id, to: 6.9e6)
        controller.renameMarker(id: marker.id, to: "other")
        controller.removeMarker(id: marker.id)
        controller.clearMarkers()
        XCTAssertEqual(controller.markers.map(\.name), ["A"])
        XCTAssertEqual(controller.markers.map(\.frequency), [marker.frequency])
        // Peak search leaves it and measures from it with a new marker.
        XCTAssertTrue(controller.markerToNextPeak(.left))
        XCTAssertEqual(controller.markers.map(\.name), ["A", "B"])
        XCTAssertEqual(controller.markers[0].frequency, marker.frequency)
        XCTAssertEqual(controller.markers[1].frequency, 6.5e6 + 300_500, accuracy: 10)
        controller.setMarkerLocked(id: marker.id, false)
        controller.removeMarker(id: marker.id)
        XCTAssertEqual(controller.markers.map(\.name), ["B"])
    }

    /// Either end of the measured pair can be dragged, like any marker; a
    /// locked one can't, and gives way to a free one beside it.
    func testADragTakesTheNearestMarkerThatCanMove() async throws {
        let controller = makeController()
        feed(controller)
        let width = 1_000.0
        func x(_ frequency: Double) -> Double { controller.viewport.fraction(of: frequency) * width }
        let a = controller.placeSpectrumMarker(frequency: 6.6e6)
        let b = controller.placeSpectrumMarker(frequency: 6.8e6)
        let c = controller.placeSpectrumMarker(frequency: 7.0e6)
        XCTAssertEqual(controller.markerPair?.other.id, c.id)
        for marker in [a, b, c] {
            XCTAssertEqual(controller.markerGrab(atX: x(marker.frequency) + 5, width: width), .marker(marker.id))
        }
        XCTAssertNil(controller.markerGrab(atX: x(6.8e6) + 7, width: width))
        XCTAssertNil(controller.markerGrab(atX: 0, width: 0))

        controller.setMarkerLocked(id: b.id, true)
        XCTAssertEqual(controller.markerGrab(atX: x(6.8e6), width: width), .locked(b.id))
        let hertzPerPoint = controller.viewport.visibleWidth / width
        controller.moveMarker(id: c.id, to: 6.8e6 + 3 * hertzPerPoint)
        XCTAssertEqual(controller.markerGrab(atX: x(6.8e6), width: width), .marker(c.id))
    }

    /// Clear Others leaves what is being measured; both clears come back.
    func testClearingOthersKeepsTheMeasuredPairAndCanBeUndone() async throws {
        let controller = makeController()
        feed(controller)
        for (name, frequency) in [("A", 6.6e6), ("B", 6.7e6), ("C", 6.8e6), ("D", 6.9e6), ("E", 7.0e6), ("F", 7.1e6)] {
            controller.placeMarker(MeasureMarker(name: name, frequency: frequency))
        }
        let ids = controller.markers.map(\.id)
        controller.setMarkerLocked(id: ids[0], true)
        controller.setReferenceMarker(ids[2])
        controller.selectMarker(ids[4])
        XCTAssertNotNil(controller.keepMeasurementBar(from: ids[0], to: ids[1]))
        XCTAssertTrue(controller.hasOtherMarkers)
        controller.clearOtherMarkers()
        XCTAssertEqual(controller.markers.map(\.name), ["A", "B", "C", "E"])
        XCTAssertEqual(controller.markerPair?.reference.id, ids[2])
        XCTAssertEqual(controller.markerPair?.other.id, ids[4])
        XCTAssertFalse(controller.hasOtherMarkers)
        controller.clearOtherMarkers()
        XCTAssertEqual(controller.displayUndo.done.filter(\.isMarkerClear).count, 1, "nothing to clear, nothing to undo")

        controller.clearMarkers()
        XCTAssertEqual(controller.markers.map(\.name), ["A"])
        XCTAssertTrue(controller.measurementBars.isEmpty)
        controller.restoreClearedMarkers()
        XCTAssertEqual(controller.markers.map(\.name), ["A", "B", "C", "E"])
        XCTAssertEqual(controller.measurementBars.count, 1)
        XCTAssertEqual(controller.markerPair?.other.id, ids[4])
        controller.placeMarker(MeasureMarker(name: "new", frequency: 7.2e6))
        controller.restoreClearedMarkers()
        XCTAssertEqual(controller.markers.map(\.name), ["A", "B", "C", "D", "E", "F", "new"])
        XCTAssertFalse(controller.canRestoreMarkers)
        controller.restoreClearedMarkers()
        XCTAssertEqual(controller.markers.count, 7)
    }

    /// Zoomed in, peak searches look only at what is on screen.
    func testPeakSearchLooksOnlyAtTheScreen() async throws {
        let controller = makeController()
        feed(controller)
        XCTAssertTrue(controller.markerToHighestPeak())
        let strongest = try XCTUnwrap(controller.markers.first?.frequency)
        controller.clearMarkers()
        let span = controller.viewport.span
        controller.zoom(to: strongest > (span.lowerBound + span.upperBound) / 2
            ? span.lowerBound ... (strongest - 100_000) : (strongest + 100_000) ... span.upperBound)
        XCTAssertTrue(controller.markerToHighestPeak())
        let found = try XCTUnwrap(controller.markers.first?.frequency)
        XCTAssertTrue(controller.viewport.visible.contains(found))
        XCTAssertNotEqual(found, strongest, accuracy: 50_000)
    }

    func testKeptBarsFollowTheirMarkers() async throws {
        let controller = makeController()
        feed(controller)
        let a = controller.placeSpectrumMarker(frequency: 6.8005e6)
        let b = controller.placeSpectrumMarker(frequency: 7.2005e6)
        XCTAssertEqual(controller.visibleMeasurements.count, 1)
        XCTAssertNil(controller.visibleMeasurements.first?.bar)
        controller.setShowsMarkerBar(false)
        XCTAssertTrue(controller.visibleMeasurements.isEmpty)
        let bar = try XCTUnwrap(controller.keepMeasurementBar())
        XCTAssertNil(controller.keepMeasurementBar(), "the same pair is kept once")
        XCTAssertEqual(controller.visibleMeasurements.count, 1)

        // A third marker: the readout moves to B–C, the A–B bar stays.
        controller.setShowsMarkerBar(true)
        let c = controller.placeSpectrumMarker(frequency: 7.3e6)
        XCTAssertEqual(controller.visibleMeasurements.count, 2)
        controller.moveMarker(id: b.id, to: 7.25e6)
        XCTAssertEqual(controller.measurement(from: bar.fromID, to: bar.toID)?.deltaHz ?? 0, 7.25e6 - 6.8005e6, accuracy: 1)

        // Removing a marker drops its bars; clearing keeps bars between locked markers.
        controller.removeMarker(id: c.id)
        XCTAssertEqual(controller.measurementBars.count, 1)
        controller.setMarkerLocked(id: a.id, true)
        controller.setMarkerLocked(id: b.id, true)
        controller.clearMarkers()
        XCTAssertEqual(controller.measurementBars.count, 1)
        controller.setMarkerLocked(id: b.id, false)
        controller.clearMarkers()
        XCTAssertTrue(controller.measurementBars.isEmpty)
    }

    func testKeptBarsComeBackWithTheAnalysis() async throws {
        let first = makeController()
        let a = first.placeMarker(MeasureMarker(frequency: 7.0e6))
        let b = first.placeMarker(MeasureMarker(frequency: 7.1e6))
        first.placeMarker(MeasureMarker(frequency: 7.2e6))
        first.keepMeasurementBar(from: a.id, to: b.id)
        let url = try first.saveAnalysis(name: "Bars", elements: [.markers])

        let second = makeController()
        XCTAssertTrue(second.measurementBars.isEmpty)
        _ = try second.openAnalysis(url: url)
        XCTAssertEqual(second.measurementBars.count, 1)
        let bar = try XCTUnwrap(second.measurementBars.first)
        XCTAssertEqual(second.marker(id: bar.fromID)?.name, "A")
        XCTAssertEqual(second.marker(id: bar.toID)?.name, "B")
    }

    func testOlderSettingsTurnSnapAndBarOn() async throws {
        let decoded = try JSONDecoder().decode(WaterfallSettings.self, from: Data(#"{"fftSize": 8192}"#.utf8))
        XCTAssertTrue(decoded.snapMarkersToPeaks)
        XCTAssertTrue(decoded.showMarkerBar)
        XCTAssertEqual(decoded.fftSize, 8192)
    }
}
#endif
