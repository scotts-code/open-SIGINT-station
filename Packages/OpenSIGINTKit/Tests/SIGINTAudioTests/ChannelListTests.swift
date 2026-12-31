// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import XCTest
import SIGINTCore
@testable import SIGINTAudio

final class ChannelListTests: XCTestCase {
    private let a = TunerRef(source: SourceID("a")), b = TunerRef(source: SourceID("b"))
    private lazy var heard: [TunerRef: ClosedRange<Double>] = [a: 143.1e6 ... 147.9e6, b: 98e6 ... 104e6]

    private func fm(_ mhz: Double, on tuner: TunerRef? = nil, name: String = "") -> ListenChannel {
        ListenChannel(name: name, tuner: tuner ?? a, demod: DemodSettings(mode: .nfm, vfoFrequency: mhz * 1e6))
    }

    private func ft8(_ mhz: Double) -> ListenChannel {
        ListenChannel(tuner: a, demod: DemodSettings(mode: .usb, vfoFrequency: mhz * 1e6), decoderID: "ft8", decoderBand: 100 ... 3_100)
    }

    // MARK: The list

    func testNumbersAreNotReusedUntilTheListIsEmpty() {
        var list = ChannelList()
        let first = list.add(fm(146.52)), second = list.add(fm(146.94))
        XCTAssertEqual(list.channels.map(\.number), [1, 2])
        XCTAssertEqual(list.selectedID, second)
        list.remove(second)
        let third = list.add(fm(145.23))
        XCTAssertEqual(list[third]?.number, 3)
        list.remove(first)
        list.remove(third)
        XCTAssertNil(list.selectedID)
        let fresh = list.add(fm(146.52))
        XCTAssertEqual(list[fresh]?.number, 1)
    }

    func testRemovingTheSelectedChannelSelectsItsNeighbor() {
        var list = ChannelList()
        let ids = [146.52, 146.94, 145.23].map { list.add(fm($0)) }
        list.select(ids[1])
        list.remove(ids[1])
        XCTAssertEqual(list.selectedID, ids[2])
        list.remove(ids[2])
        XCTAssertEqual(list.selectedID, ids[0])
        list.select(ids[2])
        XCTAssertEqual(list.selectedID, ids[0], "a removed channel can't be selected")
    }

    func testAnUpdateKeepsIdentityAndLimits() {
        var list = ChannelList()
        let id = list.add(fm(146.52))
        list.update(id) {
            $0.id = ChannelID("other")
            $0.name = "  Simplex "
            $0.volume = 3
            $0.balance = -.infinity
        }
        XCTAssertEqual(list[id]?.displayName, "Simplex")
        XCTAssertEqual(list[id]?.volume, 1)
        XCTAssertEqual(list[id]?.balance, 0)
        list.update(id) { $0.name = " " }
        XCTAssertEqual(list[id]?.displayName, "Channel 1")
    }

    func testDecodersStartMutedAndListenersDoNot() {
        XCTAssertTrue(ft8(144.174).isMuted)
        XCTAssertFalse(fm(146.52).isMuted)
    }

    func testAListWithRepeatsIsRepaired() {
        var one = fm(146.52), two = fm(146.94)
        one.number = 4
        two.number = 4
        let list = ChannelList(channels: [one, two, one, fm(145.23)], selectedID: ChannelID("gone"))
        XCTAssertEqual(list.channels.map(\.number), [4, 5, 6])
        XCTAssertEqual(list.selectedID, one.id)
    }

    // MARK: Range

    func testAChannelWaitsAtItsFrequencyAndStartsAgain() {
        var list = ChannelList()
        let id = list.add(fm(146.52))
        XCTAssertEqual(list.state(of: list[id]!, heard: heard), .running)
        let away: [TunerRef: ClosedRange<Double>] = [a: 149e6 ... 153e6, b: 98e6 ... 104e6]
        XCTAssertEqual(list.state(of: list[id]!, heard: away), .waiting)
        XCTAssertEqual(list.waiting(on: a, heard: away).map(\.id), [id])
        XCTAssertEqual(list[id]?.frequencyHz, 146.52e6)
        XCTAssertEqual(list.state(of: list[id]!, heard: [b: 98e6 ... 104e6]), .receiverStopped)
        XCTAssertEqual(list.waiting(on: a, heard: [:]), [])
        XCTAssertEqual(list.state(of: list[id]!, heard: heard), .running)
    }

    func testADecoderNeedsItsWholeBand() {
        let list = ChannelList(), channel = ft8(144.174)
        XCTAssertEqual(channel.decodedHz, 144_174_100 ... 144_177_100)
        XCTAssertEqual(list.state(of: channel, heard: [a: 143e6 ... 144.176e6]), .waiting)
        XCTAssertEqual(list.state(of: channel, heard: [a: 143e6 ... 144.178e6]), .running)
        XCTAssertNil(fm(146.52).decodedHz)
    }

    func testPrivateBandsAreBlockedPerChannel() {
        let list = ChannelList(), range: [TunerRef: ClosedRange<Double>] = [a: 865e6 ... 872e6]
        guard case .blocked = list.state(of: fm(870), heard: range) else { return XCTFail("listening in a private band") }
        XCTAssertEqual(list.state(of: fm(868), heard: range), .running)
        // Decoding stays blocked where listening has been allowed.
        var policy = PrivacyPolicy.usDefault
        policy.blocksListening = false
        XCTAssertEqual(list.state(of: fm(870), heard: range, policy: policy), .running)
        guard case .blocked = list.state(of: ft8(870), heard: range, policy: policy) else { return XCTFail("decoding in a private band") }
        // The decoder's own band counts, not only the filter.
        var wide = fm(868.99)
        wide.decoderID = "x"
        wide.decoderBand = 0 ... 50_000
        guard case .blocked = list.state(of: wide, heard: range) else { return XCTFail("decoder band reaches in") }
    }

    func testMovingPicksATunerThatHearsIt() {
        var list = ChannelList()
        let id = list.add(fm(146.52))
        XCTAssertEqual(list.move(id, toHz: 146.94e6, heard: heard), .moved)
        XCTAssertEqual(list.move(id, toHz: 101.1e6, heard: heard), .movedToTuner(b))
        XCTAssertEqual(list[id]?.tuner, b)
        let before = list
        XCTAssertEqual(list.move(id, toHz: 446e6, heard: heard), .notHeard)
        XCTAssertEqual(list.move(id, toHz: .nan, heard: heard), .notHeard)
        XCTAssertEqual(list, before)
        // Two others hear it: the one with it nearest its middle.
        let c = TunerRef(source: SourceID("c")), d = TunerRef(source: SourceID("c"), tuner: 1)
        XCTAssertEqual(list.move(id, toHz: 446e6, heard: [c: 440e6 ... 447e6, d: 444e6 ... 448.5e6]), .movedToTuner(d))
    }

    // MARK: Sound

    func testMuteSoloAndMuteAll() {
        var list = ChannelList()
        let one = list.add(fm(146.52)), two = list.add(fm(146.94)), three = list.add(ft8(144.174))
        let all: Set = [one, two, three]
        func audible(_ running: Set<ChannelID>? = nil) -> Set<ChannelID> {
            Set(list.gains(running: running ?? all).filter { !$0.value.isSilent }.keys)
        }
        XCTAssertEqual(audible(), [one, two])
        list.update(two) { $0.isSoloed = true }
        XCTAssertEqual(audible(), [two])
        XCTAssertEqual(audible([one, three]), [one], "a solo that waits silences nobody")
        list.allMuted = true
        XCTAssertEqual(audible(), [])
        list.allMuted = false
        XCTAssertEqual(audible(), [two])
        XCTAssertEqual(list[three]?.isMuted, true, "each channel's own mute is untouched")
    }

    func testVolumeBalanceAndPriority() throws {
        var list = ChannelList()
        let one = list.add(fm(146.52)), two = list.add(fm(146.94))
        list.update(one) { $0.balance = -1; $0.hasPriority = true }
        list.update(two) { $0.volume = 1; $0.balance = 0.4 }
        let quiet = list.gains(running: [one, two])
        XCTAssertEqual(quiet[one], StereoGain(left: 0.25, right: 0))
        XCTAssertEqual(try XCTUnwrap(quiet[two]).left, 0.6, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(quiet[two]).right, 1, accuracy: 1e-6)
        let talking = list.gains(running: [one, two], active: [one])
        XCTAssertEqual(talking[one], quiet[one])
        XCTAssertEqual(try XCTUnwrap(talking[two]).right, 0.17783, accuracy: 1e-4)
        // A priority channel nobody hears lowers nobody.
        list.update(one) { $0.isMuted = true }
        XCTAssertEqual(list.gains(running: [one, two], active: [one])[two], quiet[two])
    }

    // MARK: Files

    func testAListComesBackFromJSON() throws {
        var list = ChannelList()
        let one = list.add(fm(146.52, name: "Simplex"))
        list.add(ft8(144.174))
        list.add(fm(101.1, on: b))
        list.remove(list.selectedID!)
        list.select(one)
        list.update(one) { $0.demod.squelchDB = -80; $0.demod.bandwidth = 15_000; $0.demod.agc = .fast; $0.hasPriority = true }
        list.allMuted = true
        var back = try JSONDecoder().decode(ChannelList.self, from: JSONEncoder().encode(list))
        XCTAssertEqual(back, list)
        let next = back.add(fm(145))
        XCTAssertEqual(back[next]?.number, 4, "a removed number stays used")
    }

    func testAShortFileGetsTheUsualSettings() throws {
        let json = #"{"channels":[{"id":"x","tuner":{"source":"a","tuner":0},"frequencyHz":7030000,"mode":"cw"}]}"#
        let list = try JSONDecoder().decode(ChannelList.self, from: Data(json.utf8))
        let channel = try XCTUnwrap(list.selected)
        XCTAssertEqual(channel.demod, DemodSettings(mode: .cw, vfoFrequency: 7.03e6))
        XCTAssertEqual(channel.number, 1)
        XCTAssertFalse(channel.isMuted)
        XCTAssertThrowsError(try JSONDecoder().decode(ChannelList.self, from: Data(json.replacingOccurrences(of: "7030000", with: "0").utf8)))
    }

    private func withFolder(_ body: (URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("channel-sets-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder)
    }

    func testSetsAreSavedNamedAndRemoved() throws {
        try withFolder { folder in
            var list = ChannelList()
            list.add(fm(146.52))
            let receivers = [ChannelSetReceiver(tuner: a, name: "RSPduo", centerFrequencyHz: 145.5e6, sampleRate: 6e6)]
            var store = ChannelSetStore(directory: folder)
            XCTAssertNil(store.problem)
            let first = try store.add(name: "Two meters", list: list, receivers: receivers)
            let second = try store.add(name: " two meters", list: list, receivers: [])
            XCTAssertEqual(second.name, "two meters 2")
            try store.rename(first.id, to: "Two meters")
            XCTAssertEqual(store[first.id]?.name, "Two meters", "its own name is not taken")
            try store.rename(second.id, to: "")
            list.add(fm(146.94))
            try store.replace(second.id, list: list, receivers: receivers)
            let again = ChannelSetStore(directory: folder)
            XCTAssertEqual(again.sets, store.sets)
            XCTAssertEqual(again.sets.map(\.name), ["Two meters", "Channel set"])
            XCTAssertEqual(again.sets[1].list.channels.count, 2)
            let mode = try FileManager.default.attributesOfItem(atPath: store.url.path)[.posixPermissions] as? NSNumber
            XCTAssertEqual(mode?.intValue, 0o600)
            try store.remove(first.id)
            XCTAssertEqual(ChannelSetStore(directory: folder).sets.map(\.id), [second.id])
        }
    }

    func testAnUnreadableFileIsKeptAside() throws {
        try withFolder { folder in
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent(ChannelSetStore.fileName)
            for (index, text) in ["not json", #"{"version":99,"sets":[]}"#].enumerated() {
                try Data(text.utf8).write(to: file)
                var store = ChannelSetStore(directory: folder)
                XCTAssertNotNil(store.problem)
                XCTAssertEqual(store.sets, [])
                let aside = folder.appendingPathComponent(index == 0 ? "channel-sets-unreadable.json" : "channel-sets-unreadable-2.json")
                XCTAssertEqual(try String(contentsOf: aside, encoding: .utf8), text)
                try store.add(name: "New", list: ChannelList(), receivers: [])
                XCTAssertEqual(ChannelSetStore(directory: folder).sets.count, 1)
            }
        }
    }

    func testOpeningASetOnTheTunersOfToday() {
        var list = ChannelList()
        list.add(fm(146.52))
        list.add(fm(101.1, on: b))
        let set = ChannelSet(name: "Mixed", list: list, receivers: [
            ChannelSetReceiver(tuner: a, name: "RSPduo", centerFrequencyHz: 145.5e6, sampleRate: 6e6),
            ChannelSetReceiver(tuner: b, name: "HackRF", centerFrequencyHz: 101e6, sampleRate: 8e6),
        ])
        // The two trade places: each channel must change once, not twice.
        let swapped = set.onTuners { $0.name == "RSPduo" ? self.b : self.a }
        XCTAssertEqual(swapped.list.channels.map(\.tuner), [b, a])
        XCTAssertEqual(swapped.receivers.map(\.tuner), [b, a])
        let now = TunerRef(source: SourceID("now"))
        let partial = set.onTuners { $0.name == "RSPduo" ? now : nil }
        XCTAssertEqual(partial.list.channels.map(\.tuner), [now, b], "a missing receiver's channels stay")
    }
}
