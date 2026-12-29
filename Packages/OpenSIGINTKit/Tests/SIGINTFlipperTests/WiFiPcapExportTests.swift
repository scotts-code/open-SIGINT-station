// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import XCTest
import SIGINTCore
@testable import SIGINTFlipper

// Every address is synthetic and locally administered; every capture is
// built in code.

final class WiFiPcapExportTests: XCTestCase {
    func testWriterRoundTripsThroughTheReader() throws {
        var writer = PcapWriter(linkType: PcapWriter.linkTypeUser0, snapLength: 8)
        writer.append(timestamp: 1_767_225_600.25, data: [1, 2, 3])
        writer.append(timestamp: 12.999_999_9, data: Array(0..<12))
        writer.append(timestamp: -1, data: [])
        XCTAssertEqual(writer.packetCount, 3)
        let file = try PcapFile(bytes: Array(writer.data))
        XCTAssertEqual(file.linkType, 147)
        XCTAssertFalse(file.truncated)
        XCTAssertEqual(file.records.count, 3)
        XCTAssertEqual(file.records[0].timestamp, 1_767_225_600.25, accuracy: 1e-6)
        XCTAssertEqual(file.records[0].data, [1, 2, 3])
        XCTAssertEqual(file.records[1].timestamp, 13, accuracy: 1e-6, "microseconds round up into the next second")
        XCTAssertEqual(file.records[1].data, Array(0..<8), "cut at the snap length")
        XCTAssertEqual(file.records[1].originalLength, 12)
        XCTAssertEqual(file.records[2].timestamp, 0)
    }

    private var frames: [(Double, [UInt8])] {
        [
            (100.0, Fixture.beacon(bssid: Fixture.mac(1), ssid: "Lab", channel: 6)),
            (100.1, Fixture.probeRequest(client: Fixture.mac(7), ssid: "Lab")),
            (100.2, Fixture.dataFrame),
            (100.3, Fixture.beacon(bssid: Fixture.mac(2), ssid: "Cafe", channel: 11)),
            (100.4, Fixture.probeRequest(client: Fixture.mac(8), ssid: "Elsewhere")),
            (100.5, Fixture.beacon(bssid: Fixture.mac(1), ssid: "Lab", channel: 6, subtype: 5)),
        ]
    }

    func testKeepsNetworkFramesAndDropsDataAndProbesByDefault() throws {
        let result = try WiFiPcapExport.export([Fixture.pcap(frames)])
        XCTAssertEqual(result.linkType, 105)
        XCTAssertEqual(result.framesKept, 3)
        XCTAssertEqual(result.framesDropped, 1)
        XCTAssertEqual(result.probeRequestsLeftOut, 2)
        let out = try PcapFile(bytes: Array(result.pcap))
        XCTAssertEqual(out.records.map(\.data), [frames[0].1, frames[3].1, frames[5].1], "bytes are copied unchanged")
        XCTAssertFalse(out.records.contains { $0.data == Fixture.dataFrame })
    }

    func testProbeRequestsWhenAskedAndNetworkFilter() throws {
        let all = try WiFiPcapExport.export([Fixture.pcap(frames)], options: .init(includeProbeRequests: true))
        XCTAssertEqual(all.framesKept, 5)
        XCTAssertEqual(all.probeRequestsLeftOut, 0)

        let lab = try XCTUnwrap(MACAddress(bytes: Fixture.mac(1)))
        let one = try WiFiPcapExport.export([Fixture.pcap(frames)], options: .init(includeProbeRequests: true, networks: [lab]))
        let out = try PcapFile(bytes: Array(one.pcap))
        XCTAssertEqual(out.records.map(\.data), [frames[0].1, frames[1].1, frames[5].1], "the network's frames and probes for its SSID")
    }

    func testMergesInTimeOrderAndShiftsTimes() throws {
        let a = Fixture.pcap([(10, Fixture.beacon(bssid: Fixture.mac(1), ssid: "A", channel: 1)),
                              (30, Fixture.beacon(bssid: Fixture.mac(1), ssid: "A", channel: 1))])
        let b = Fixture.pcap([(20, Fixture.beacon(bssid: Fixture.mac(2), ssid: "B", channel: 6))])
        let result = try WiFiPcapExport.export([a, b], options: .init(timeOffset: 1_767_225_600))
        let out = try PcapFile(bytes: Array(result.pcap))
        XCTAssertEqual(out.records.map(\.timestamp), [1_767_225_610, 1_767_225_620, 1_767_225_630])
    }

    func testRadiotapIsKeptAndMixedTypesAreRefused() throws {
        let beacon = Fixture.beacon(bssid: Fixture.mac(1), ssid: "Lab", channel: 6)
        let tapped = Fixture.radiotap(signal: -40, mhz: 2437, fcs: false) + beacon
        let radio = Fixture.pcap([(1, tapped), (2, Fixture.radiotap(signal: -40, mhz: 2437, fcs: false) + Fixture.dataFrame)], linkType: 127)
        let result = try WiFiPcapExport.export([radio])
        XCTAssertEqual(result.linkType, 127)
        XCTAssertEqual(result.framesKept, 1)
        XCTAssertEqual(try PcapFile(bytes: Array(result.pcap)).records.first?.data, tapped, "the radiotap header stays")

        XCTAssertThrowsError(try WiFiPcapExport.export([radio, Fixture.pcap(frames)])) { error in
            XCTAssertEqual(error as? WiFiPcapExport.ExportError, .mixedLinkTypes([105, 127]))
        }
        XCTAssertThrowsError(try WiFiPcapExport.export([Fixture.pcap([(1, [0])], linkType: 1)])) { error in
            XCTAssertEqual(error as? WiFiPcapExport.ExportError, .unsupportedLinkType(1))
        }
        XCTAssertThrowsError(try WiFiPcapExport.export([[UInt8]]())) { error in
            XCTAssertEqual(error as? WiFiPcapExport.ExportError, .noCaptures)
        }
    }
}
