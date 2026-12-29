// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import XCTest
@testable import SIGINTFlipper

// Every address here is synthetic and locally administered (02:...), and
// every capture is built in code: no real scan is committed.

/// Builds 802.11 frames and pcap files for tests.
enum Fixture {
    static func mac(_ last: UInt8, first: UInt8 = 0x02) -> [UInt8] { [first, 0, 0, 0, 0, last] }

    static func element(_ id: UInt8, _ value: [UInt8]) -> [UInt8] { [id, UInt8(value.count)] + value }

    static let rsnPSK: [UInt8] = [1, 0, 0x00, 0x0F, 0xAC, 4, 1, 0, 0x00, 0x0F, 0xAC, 4, 1, 0, 0x00, 0x0F, 0xAC, 2, 0, 0]
    static let rsnSAE: [UInt8] = [1, 0, 0x00, 0x0F, 0xAC, 4, 1, 0, 0x00, 0x0F, 0xAC, 4, 1, 0, 0x00, 0x0F, 0xAC, 8, 0, 0]
    static let wpaVendor: [UInt8] = [0x00, 0x50, 0xF2, 0x01, 1, 0]

    static func beacon(bssid: [UInt8], ssid: String?, channel: UInt8, privacy: Bool = false, extra: [UInt8] = [], subtype: UInt8 = 8) -> [UInt8] {
        var f: [UInt8] = [subtype << 4, 0, 0, 0]
        let broadcast: [UInt8] = [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]
        let capability: UInt8 = privacy ? 0x11 : 0x01
        f += broadcast
        f += bssid
        f += bssid
        f += [0, 0]
        f += [UInt8](repeating: 0, count: 8)
        f += [0x64, 0x00, capability, 0x00]
        f += element(0, ssid.map { Array($0.utf8) } ?? [])
        f += element(3, [channel])
        f += extra
        return f
    }

    static func probeRequest(client: [UInt8], ssid: String?) -> [UInt8] {
        var f: [UInt8] = [0x40, 0, 0, 0]
        let broadcast: [UInt8] = [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]
        f += broadcast
        f += client
        f += broadcast
        f += [0, 0]
        f += element(0, ssid.map { Array($0.utf8) } ?? [])
        return f
    }

    static let dataFrame: [UInt8] = {
        var f: [UInt8] = [0x08, 0x01, 0, 0]
        f += mac(9)
        f += mac(1)
        f += mac(9)
        f += [0, 0, 1, 2, 3, 4, 5]
        return f
    }()

    static func le32(_ v: UInt32) -> [UInt8] { (0..<4).map { (i: UInt32) -> UInt8 in UInt8((v >> (8 * i)) & 0xFF) } }
    static func be32(_ v: UInt32) -> [UInt8] { le32(v).reversed() }

    static func pcap(_ frames: [(time: Double, data: [UInt8])], linkType: UInt32 = 105, bigEndian: Bool = false) -> [UInt8] {
        let w32 = bigEndian ? be32 : le32
        func w16(_ v: UInt16) -> [UInt8] { bigEndian ? [UInt8(v >> 8), UInt8(v & 0xFF)] : [UInt8(v & 0xFF), UInt8(v >> 8)] }
        var out = w32(0xA1B2_C3D4) + w16(2) + w16(4) + w32(0) + w32(0) + w32(65_535) + w32(linkType)
        for (time, data) in frames {
            let seconds = UInt32(time)
            let micros = UInt32(((time - Double(seconds)) * 1e6).rounded())
            out += w32(seconds) + w32(micros) + w32(UInt32(data.count)) + w32(UInt32(data.count)) + data
        }
        return out
    }

    /// Radiotap header with flags, channel and antenna signal.
    static func radiotap(signal: Int8, mhz: UInt16, fcs: Bool) -> [UInt8] {
        // present: flags (1), channel (3), antenna signal (5) = 0x2A.
        var h: [UInt8] = [0, 0, 0, 0] + le32(0x0000_002A)
        h += [fcs ? 0x10 : 0x00]       // flags at offset 8
        h += [0]                        // pad to 2 for channel
        h += [UInt8(mhz & 0xFF), UInt8(mhz >> 8), 0xA0, 0x00]
        h += [UInt8(bitPattern: signal)]
        h[2] = UInt8(h.count)
        return h
    }
}

final class FlipperImportTests: XCTestCase {
    func testMarauderPcapSurvey() throws {
        let frames: [(Double, [UInt8])] = [
            (100.000_000, Fixture.beacon(bssid: Fixture.mac(1), ssid: "Lab WPA2", channel: 6, privacy: true, extra: Fixture.element(48, Fixture.rsnPSK))),
            (100.102_400, Fixture.beacon(bssid: Fixture.mac(2), ssid: "Lab WPA3", channel: 11, privacy: true, extra: Fixture.element(48, Fixture.rsnSAE))),
            (100.204_800, Fixture.beacon(bssid: Fixture.mac(3), ssid: "Old WPA", channel: 1, privacy: true, extra: Fixture.element(221, Fixture.wpaVendor))),
            (100.300_000, Fixture.beacon(bssid: Fixture.mac(4), ssid: "Ancient", channel: 1, privacy: true)),
            (100.400_000, Fixture.beacon(bssid: Fixture.mac(5), ssid: "Cafe", channel: 6)),
            (100.500_000, Fixture.beacon(bssid: Fixture.mac(6), ssid: nil, channel: 36, privacy: true, extra: Fixture.element(48, Fixture.rsnPSK))),
            (100.600_000, Fixture.beacon(bssid: Fixture.mac(1), ssid: "Lab WPA2", channel: 6, privacy: true, extra: Fixture.element(48, Fixture.rsnPSK) + [0xDE, 0xAD, 0xBE, 0xEF])),
            (100.700_000, Fixture.probeRequest(client: Fixture.mac(7), ssid: "Home")),
            (100.800_000, Fixture.probeRequest(client: Fixture.mac(7), ssid: nil)),
            (100.900_000, Fixture.dataFrame),
            (101.000_000, Fixture.beacon(bssid: Fixture.mac(8), ssid: "Answer", channel: 6, subtype: 5)),
        ]
        let result = try WiFiPcapImporter.load(Fixture.pcap(frames))
        XCTAssertEqual(result.framesSkipped, 1, "the data frame is not read")
        XCTAssertFalse(result.truncated)
        XCTAssertEqual(result.observations.count, 10)
        XCTAssertEqual(result.observations[0].time ?? -1, 0, accuracy: 1e-9)
        XCTAssertEqual(result.observations[1].time ?? -1, 0.1024, accuracy: 1e-6)

        let survey = WiFiSurvey(result.observations)
        XCTAssertEqual(survey.accessPoints.count, 7)
        let bySSID = Dictionary(uniqueKeysWithValues: survey.accessPoints.compactMap { ap in ap.ssid.map { ($0, ap) } })
        XCTAssertEqual(bySSID["Lab WPA2"]?.security, .wpa2)
        XCTAssertEqual(bySSID["Lab WPA2"]?.framesSeen, 2, "the trailing junk element is ignored")
        XCTAssertEqual(bySSID["Lab WPA3"]?.security, .wpa3)
        XCTAssertEqual(bySSID["Old WPA"]?.security, .wpa)
        XCTAssertEqual(bySSID["Ancient"]?.security, .wep)
        XCTAssertEqual(bySSID["Cafe"]?.security, .open)
        XCTAssertEqual(bySSID["Answer"]?.channel, 6)
        let hidden = try XCTUnwrap(survey.accessPoints.first { $0.ssid == nil })
        XCTAssertEqual(hidden.channel, 36)
        XCTAssertEqual(hidden.frequencyMHz, 5180)
        XCTAssertEqual(bySSID["Lab WPA2"]?.frequencyMHz, 2437)

        XCTAssertEqual(survey.clients.count, 1)
        XCTAssertEqual(survey.clients[0].requestedSSIDs, ["Home"])
        XCTAssertEqual(survey.clients[0].probes, 2)
        XCTAssertTrue(survey.clients[0].isRandomised)
    }

    func testRadiotapAddsSignalAndChannel() throws {
        let frame = Fixture.beacon(bssid: Fixture.mac(1), ssid: "Radio", channel: 6, privacy: true, extra: Fixture.element(48, Fixture.rsnPSK))
        let withFCS = Fixture.radiotap(signal: -58, mhz: 2437, fcs: true) + frame + [0x11, 0x22, 0x33, 0x44]
        let probe = Fixture.radiotap(signal: -71, mhz: 2412, fcs: false) + Fixture.probeRequest(client: Fixture.mac(9), ssid: "Anywhere")
        let result = try WiFiPcapImporter.load(Fixture.pcap([(5, withFCS), (6, probe)], linkType: 127))
        XCTAssertEqual(result.observations.count, 2)
        XCTAssertEqual(result.observations[0].rssiDBm, -58)
        XCTAssertEqual(result.observations[0].security, .wpa2)
        XCTAssertEqual(result.observations[1].rssiDBm, -71)
        XCTAssertEqual(result.observations[1].channel, 1, "probe channel from the radio header")
    }

    func testBigEndianAndTruncatedFiles() throws {
        let frame = Fixture.beacon(bssid: Fixture.mac(1), ssid: "BE", channel: 3)
        let big = Fixture.pcap([(1, frame), (2, frame)], bigEndian: true)
        XCTAssertEqual(try WiFiPcapImporter.load(big).observations.count, 2)
        let cut = Array(big.dropLast(5))
        let result = try WiFiPcapImporter.load(cut)
        XCTAssertTrue(result.truncated)
        XCTAssertEqual(result.observations.count, 1)
        XCTAssertThrowsError(try WiFiPcapImporter.load([1, 2, 3]))
        XCTAssertThrowsError(try WiFiPcapImporter.load(Fixture.pcap([], linkType: 1))) {
            XCTAssertEqual($0 as? WiFiPcapImporter.ImportError, .unsupportedLinkType(1))
        }
    }

    func testMarauderSerialLog() {
        let log = """
        > scanap
        Starting AP scan. Stop with stopscan
        -67 Ch: 6 02:00:00:00:00:01 ESSID: Lab Network
        -80 Ch: 11 02:00:00:00:00:02 ESSID:
        \u{1B}[32m-71 Ch: 1 Client: 02:00:00:00:00:07 Requesting: Home Wi-Fi\u{1B}[0m
        -75 Ch: 1 Client: 02:00:00:00:00:07 Requesting:
        stopscan
        [0][CH:6] Lab Network -66
        [1][CH:11]  -79 (selected)
           ESSID: Lab Network
           BSSID: 02:00:00:00:00:01
         Channel: 6
            RSSI: -64
          Frames: 120
        Stations: 2
        garbage line
        """
        let result = MarauderLogParser.parse(log)
        XCTAssertEqual(result.linesSkipped, 4, "prompt, banner, stopscan and garbage")
        let kinds = result.observations.map(\.kind)
        XCTAssertEqual(kinds, [.beacon, .beacon, .probeRequest, .probeRequest, .accessPointSummary, .accessPointSummary, .accessPointSummary])
        XCTAssertEqual(result.observations[0], WiFiObservation(kind: .beacon, address: MACAddress("02:00:00:00:00:01"), ssid: "Lab Network", channel: 6, rssiDBm: -67))
        XCTAssertNil(result.observations[1].ssid)
        XCTAssertEqual(result.observations[2].ssid, "Home Wi-Fi")
        XCTAssertEqual(result.observations[4].ssid, "Lab Network")
        XCTAssertNil(result.observations[5].ssid)
        XCTAssertEqual(result.observations[5].rssiDBm, -79)
        XCTAssertEqual(result.observations[6].address, MACAddress("02:00:00:00:00:01"))
        XCTAssertEqual(result.observations[6].rssiDBm, -64)

        let survey = WiFiSurvey(result.observations)
        let lab = survey.accessPoints.first { $0.bssid == MACAddress("02:00:00:00:00:01") }
        XCTAssertEqual(lab?.strongestRSSIDBm, -64)
        XCTAssertEqual(lab?.framesSeen, 2)
        XCTAssertEqual(survey.clients.first?.requestedSSIDs, ["Home Wi-Fi"])
    }

    func testDetectionsForSignalLog() throws {
        let log = """
        -50 Ch: 1 02:00:00:00:00:01 ESSID: Near
        -80 Ch: 149 02:00:00:00:00:02 ESSID: Far
        """
        let summary = try FlipperImport.load(Array(log.utf8))
        let detections = summary.survey.detections
        XCTAssertEqual(detections.count, 2)
        XCTAssertEqual(detections[0].label, "Wi-Fi access point \"Near\" on channel 1")
        XCTAssertEqual(detections[0].frequencyHz, 2_412e6)
        XCTAssertEqual(detections[0].bandwidthHz, 20e6)
        XCTAssertEqual(detections[0].levelDBm, -50)
        XCTAssertEqual(detections[1].frequencyHz, 5_745e6)
        XCTAssertEqual(detections[0].source, "Flipper Zero (ESP32 Marauder)")

        // The same entry point takes pcap bytes.
        let pcap = Fixture.pcap([(0, Fixture.beacon(bssid: Fixture.mac(1), ssid: "P", channel: 6))])
        XCTAssertEqual(try FlipperImport.load(pcap).survey.accessPoints.first?.ssid, "P")
    }

    func testAddressesAndChannels() {
        XCTAssertEqual(MACAddress("02-00-00-00-00-0A")?.description, "02:00:00:00:00:0a")
        XCTAssertNil(MACAddress("02:00:00:00:00"))
        XCTAssertNil(MACAddress("zz:00:00:00:00:00"))
        XCTAssertFalse(MACAddress("00:11:22:33:44:55")!.isLocallyAdministered)
        XCTAssertEqual(WiFiChannel.frequencyMHz(channel: 14), 2484)
        XCTAssertNil(WiFiChannel.frequencyMHz(channel: 20))
        XCTAssertEqual(WiFiChannel.channel(frequencyMHz: 5180), 36)
        XCTAssertEqual(WiFiChannel.channel(frequencyMHz: 2484), 14)
    }
}
