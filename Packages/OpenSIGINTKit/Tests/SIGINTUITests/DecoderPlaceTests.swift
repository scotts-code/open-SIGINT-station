// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTCore
@testable import SIGINTDecode
@testable import SIGINTMesh
import SIGINTOperations
@testable import SIGINTUI
import XCTest

/// Where each live decoder looks: its usual place, the Listen filter or the
/// analysis band.
@MainActor
final class DecoderPlaceTests: XCTestCase {
    private let registry = DecoderRegistry.station(keyring: MeshtasticKeyring())

    private func plan(_ change: (inout DecoderSettings) -> Void, center: Double = 3.7e6, listen: Double? = 3.585e6,
                      filter: ClosedRange<Double> = 100 ... 3_000, band: ClosedRange<Double>? = nil) -> DecoderPlan {
        var settings = DecoderSettings()
        change(&settings)
        return DecoderPlan.make(settings: settings, centerHz: center, sampleRate: 2e6, usableHalfWidth: 0.9e6, listenHz: listen,
                                listenFilter: filter, analysisBand: band, registry: registry)
    }

    private func bands(_ plan: DecoderPlan) -> [[Double]] { plan.jobs.map { [$0.lowerHz.rounded(), $0.upperHz.rounded()] } }

    func testFT8LooksOnlyWhereItIsTold() async {
        let usual = plan { $0.ft8Live = true }
        XCTAssertEqual(bands(usual), [[3_573_100, 3_576_100]])
        XCTAssertFalse(usual.jobs[0].followsListen)
        let listen = plan { ($0.ft8Live, $0.places["ft8"]) = (true, .listen) }
        XCTAssertEqual(bands(listen), [[3_585_100, 3_588_000]], "the whole filter, also off the standard frequencies")
        XCTAssertTrue(listen.jobs[0].followsListen)
        let narrow = plan({ ($0.ft8Live, $0.places["ft8"]) = (true, .analysis) }, band: 3.5640e6 ... 3.5641e6)
        XCTAssertEqual(bands(narrow), [[3_563_950, 3_564_150]], "room for one signal")
        XCTAssertGreaterThanOrEqual(2e6 / Double(narrow.jobs[0].decimation), 6_400, "FT8 needs 6400 S/s")
        let wide = plan({ ($0.ft8Live, $0.places["ft8"]) = (true, .analysis) }, band: 3.5e6 ... 3.575e6)
        XCTAssertEqual(bands(wide), [[3_573_100, 3_575_000]], "never outside the band")
        XCTAssertTrue(wide.notes.isEmpty)
    }

    func testItSaysWhyADecoderHasNothingToRead() async {
        func notes(_ id: String, _ live: WritableKeyPath<DecoderSettings, Bool>, band: ClosedRange<Double>?, center: Double = 3.7e6) -> String {
            let p = plan({ $0[keyPath: live] = true; $0.places[id] = .analysis }, center: center, band: band)
            XCTAssertTrue(p.jobs.isEmpty, "\(p.jobs)")
            return p.notes.joined(separator: " ")
        }
        XCTAssertTrue(notes("ft8", \.ft8Live, band: nil).contains("no analysis band is set"))
        XCTAssertTrue(notes("rtty", \.rttyLive, band: nil).contains("no analysis band is set"))
        XCTAssertTrue(notes("sstv", \.sstvLive, band: nil).contains("no analysis band is set"))
        XCTAssertTrue(notes("aprs", \.aprsLive, band: nil).contains("no analysis band is set"))
        XCTAssertTrue(notes("ft8", \.ft8Live, band: 3.6e6 ... 3.7e6).contains("no standard frequency is in the analysis band"))
        XCTAssertTrue(notes("rtty", \.rttyLive, band: 3.6e6 ... 3.64e6).contains("The analysis band is 40 kHz wide"))
        XCTAssertTrue(notes("cw", \.cwLive, band: 7.0e6 ... 7.001e6).contains("move the analysis band"))
        XCTAssertTrue(notes("aprs", \.aprsLive, band: 144.5e6 ... 144.6e6, center: 144.5e6).contains("not in the analysis band"))
        let away = plan({ $0.ft8Live = true }, center: 12.0e6)
        XCTAssertTrue(away.jobs.isEmpty)
        XCTAssertEqual(away.notes, ["FT8: no standard frequency is inside the capture. The nearest is 10.136 MHz."])
        let kept = plan({ ($0.aprsLive, $0.sstvLive, $0.places) = (true, true, ["aprs": .standard, "sstv": .standard]) }, center: 50.5e6, listen: 50.62e6)
        XCTAssertTrue(kept.jobs.isEmpty, "\(kept.jobs)")
        XCTAssertEqual(kept.notes.map { String($0.prefix(4)) }, ["APRS", "SSTV"])
    }

    func testTextDecodersLeaveListenForTheAnalysisBand() async {
        let p = plan({
            ($0.rttyLive, $0.cwLive, $0.psk31Live) = (true, true, true)
            $0.places = ["rtty": .analysis, "cw": .analysis]
        }, band: 3.600e6 ... 3.602e6)
        XCTAssertEqual(bands(p), [[3_600_000, 3_602_000], [3_600_000, 3_602_000], [3_585_100, 3_588_000]])
        XCTAssertEqual(p.jobs.map(\.followsListen), [false, false, true])
        // Listen outside the capture does not matter to one that looks elsewhere.
        XCTAssertEqual(plan({ ($0.rttyLive, $0.places) = (true, ["rtty": .analysis]) }, listen: nil, band: 3.6e6 ... 3.602e6).jobs.count, 1)
    }

    func testAPRSAndSSTVCanBeKeptToOneChannel() async {
        func ids(_ id: String, _ place: DecoderPlace, band: ClosedRange<Double>? = nil) -> [String] {
            plan({ ($0.aprsLive, $0.sstvLive) = (id == "aprs", id == "sstv"); $0.places[id] = place }, center: 145.1e6, listen: 145.050e6,
                 filter: -6_250 ... 6_250, band: band).jobs.map { $0.id + ($0.followsListen ? " L" : "") }
        }
        XCTAssertEqual(ids("aprs", .usual), ["aprs@144390000", "aprs@145825000", "aprs@145050000 L"])
        XCTAssertEqual(ids("aprs", .standard), ["aprs@144390000", "aprs@145825000"], "Listen on a packet channel is left alone")
        XCTAssertEqual(ids("aprs", .listen), ["aprs@145050000 L"])
        XCTAssertEqual(ids("aprs", .analysis, band: 145.0e6 ... 145.02e6), ["aprs@145010000"])
        XCTAssertEqual(ids("aprs", .analysis, band: 144.3e6 ... 144.6e6), ["aprs@144390000"])
        XCTAssertEqual(ids("sstv", .usual), ["sstv@space", "sstv@145050000 L"])
        XCTAssertEqual(ids("sstv", .standard), ["sstv@space"])
        XCTAssertEqual(ids("sstv", .listen), ["sstv@145050000 L"])
        XCTAssertEqual(ids("sstv", .analysis, band: 145.49e6 ... 145.51e6), ["sstv@145500000"])
        func hf(_ place: DecoderPlace, _ listen: Double?, center: Double = 14.2e6) -> [String] {
            plan({ ($0.sstvLive, $0.places["sstv"]) = (true, place) }, center: center, listen: listen).jobs.map { $0.id + ($0.followsListen ? " L" : "") }
        }
        // Listen near 14.230 needs no search of its own; elsewhere it gets one beside it.
        for near in [14.2295e6, 14.230e6, 14.231e6] { XCTAssertEqual(hf(.usual, near), ["sstv@dial14230000"]) }
        XCTAssertEqual(hf(.usual, nil), ["sstv@dial14230000"])
        XCTAssertEqual(hf(.usual, 14.240e6), ["sstv@dial14230000", "sstv@14240000 L"])
        XCTAssertEqual(hf(.standard, 14.240e6), ["sstv@dial14230000"])
        XCTAssertEqual(hf(.listen, 14.231e6), ["sstv@14231000 L"])
        // Lower sideband below 10 MHz.
        XCTAssertEqual(hf(.usual, 7.1705e6, center: 7.2e6), ["sstv@dial7171000"])
        XCTAssertEqual(bands(plan({ $0.sstvLive = true }, center: 7.2e6, listen: nil)), [[7_167_200, 7_171_500]])
    }

    func testThePrivacyPolicyStillComesFirst() async {
        var policy = PrivacyPolicy.usDefault
        policy.blockedBands.append(BlockedBand(name: "test band", lowerHz: 3.60e6, upperHz: 3.61e6, reason: "test"))
        var settings = DecoderSettings()
        (settings.ft8Live, settings.rttyLive, settings.places) = (true, true, ["ft8": .analysis, "rtty": .analysis])
        let p = DecoderPlan.make(settings: settings, centerHz: 3.7e6, sampleRate: 2e6, analysisBand: 3.602e6 ... 3.604e6,
                                 registry: .station(policy: policy, keyring: MeshtasticKeyring()))
        XCTAssertTrue(p.jobs.isEmpty)
        XCTAssertEqual(p.blocked.count, 2)
    }

    func testPlacesAreSavedAndUnknownOnesIgnored() async throws {
        var settings = DecoderSettings()
        settings.places = ["ft8": .listen]
        XCTAssertEqual(try JSONDecoder().decode(DecoderSettings.self, from: JSONEncoder().encode(settings)), settings)
        let odd = try JSONDecoder().decode(DecoderSettings.self, from: Data(#"{"places":{"ft8":"channel 2","cw":"analysis","rtty":"usual"}}"#.utf8))
        XCTAssertEqual(odd.places, ["cw": .analysis, "rtty": .usual])
        XCTAssertEqual(odd.place("rtty"), .listen, "RTTY has no standard frequencies")
        XCTAssertEqual(try JSONDecoder().decode(DecoderSettings.self, from: Data("{}".utf8)), DecoderSettings())
    }

    func testTheWindowNamesPlaceBandAndListenOff() async throws {
        let station = StationController(), decoders = station.decoders
        decoders.settings = DecoderSettings() // not what an earlier run left saved
        (decoders.settings.ft8Live, decoders.settings.rttyLive) = (true, true)
        decoders.runner.applyPlan(plan { ($0.ft8Live, $0.rttyLive) = (true, true) })
        XCTAssertFalse(station.audio.enabled)
        let rows = decoders.liveRows()
        XCTAssertEqual(rows.map(\.name), ["FT8", "RTTY"])
        XCTAssertEqual(rows.map(\.place), [.usual, .listen])
        XCTAssertEqual(rows.map { LiveDecoderRow.band(of: $0.jobs[0]) }, ["3.5731 to 3.5761 MHz", "3.5851 to 3.5880 MHz"])
        XCTAssertFalse(rows[0].status(of: rows[0].jobs[0]) { _ in "" }.contains("Listen"))
        XCTAssertTrue(rows[1].status(of: rows[1].jobs[0]) { _ in "" }.hasSuffix("(Listen is off, decoding goes on)"))
        XCTAssertEqual(LiveDecoderRow.summary(rows), "FT8: standard frequencies, RTTY: Listen filter")
        XCTAssertFalse(rows.contains(where: \.needsAttention))
        let ft8 = try XCTUnwrap(PlacedDecoder.all.first)
        decoders.setPlace(.analysis, of: ft8)
        XCTAssertEqual(decoders.liveRows().first?.place, .analysis)
        XCTAssertTrue(decoders.settings.usesAnalysisBand)
        decoders.setPlace(.usual, of: ft8)
        XCTAssertTrue(decoders.settings.places.isEmpty)
        decoders.settings = DecoderSettings()
    }

    /// A transmission off the standard frequencies is read once FT8 is told to look there.
    func testFT8IsReadInTheAnalysisBand() async throws {
        let rate = 48_000.0, center = 3.6e6
        let iq = try FT8Scene.samples(rate: rate, centerHz: center, duration: 16, signals: [("CQ K1ABC FN42", 3.6052e6, 0.5)])
        var settings = DecoderSettings()
        (settings.ft8Live, settings.places) = (true, ["ft8": .analysis])
        func read(_ band: ClosedRange<Double>) -> [String] {
            let p = DecoderPlan.make(settings: settings, centerHz: center, sampleRate: rate, analysisBand: band, registry: registry)
            let pipeline = DecoderPipeline(plan: p, registry: registry, centerHz: center, sampleRate: rate,
                                           timeBase: DecoderTimeBase(referenceIndex: 0, referenceTime: 0, sampleRate: rate))
            var events = pipeline.ingest(iq, startIndex: 0) ?? []
            events += pipeline.finish()
            return events.flatMap { event -> [String] in
                if case let .decoded(_, list) = event { return list.map(\.text) }
                return []
            }
        }
        XCTAssertEqual(read(3.6050e6 ... 3.6056e6), ["CQ K1ABC FN42"])
        XCTAssertEqual(read(3.6000e6 ... 3.6040e6), [], "a signal beside the band is left alone")
    }

    /// The slot under way is read again when the place changes, now under another label.
    func testAMessageIsListedOnceWhenThePlaceChanges() async throws {
        let rate = 48_000.0, center = 3.58e6
        let iq = try FT8Scene.samples(rate: rate, centerHz: center, duration: 16, signals: [("CQ K1ABC FN42", 3.5742e6, 0.5)])
        let controller = DecoderController(directory: nil)
        var settings = DecoderSettings()
        settings.ft8Live = true
        var labels: [String] = []
        for places in [[:], ["ft8": DecoderPlace.analysis]] {
            settings.places = places
            let p = DecoderPlan.make(settings: settings, centerHz: center, sampleRate: rate, analysisBand: 3.5738e6 ... 3.5748e6, registry: registry)
            labels += p.jobs.map(\.label)
            let pipeline = DecoderPipeline(plan: p, registry: registry, centerHz: center, sampleRate: rate,
                                           timeBase: DecoderTimeBase(referenceIndex: 0, referenceTime: 0, sampleRate: rate))
            controller.runner.apply(pipeline.ingest(iq, startIndex: 0) ?? [])
            controller.runner.apply(pipeline.finish())
        }
        XCTAssertEqual(Set(labels).count, 2, "\(labels)")
        XCTAssertEqual(controller.entries.map(\.text), ["CQ K1ABC FN42"])
    }
}
#endif
