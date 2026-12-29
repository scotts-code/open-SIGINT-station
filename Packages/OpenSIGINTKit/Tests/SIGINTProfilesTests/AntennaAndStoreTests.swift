// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import XCTest
import SIGINTCore
@testable import SIGINTProfiles

final class AntennaAndStoreTests: XCTestCase {
    private var directory: URL!
    private var store: ProfileStore!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        store = ProfileStore(directory: directory)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Example profiles. The site uses placeholder values: tests never hold
    /// real locations.
    static let randomWire = AntennaProfile(
        id: "home-random-wire", name: "Home random wire", type: .randomWire,
        usableRange: FrequencyRange(lowerHz: 100e3, upperHz: 30e6), polarization: .mixed,
        lengthMeters: 15, heightAboveGroundMeters: 6,
        feedline: Feedline(type: "RG-58", lengthMeters: 20, lossDBPer100m: [FrequencyPoint(frequencyHz: 10e6, value: 4.6), FrequencyPoint(frequencyHz: 30e6, value: 8)]),
        chain: [ChainElement(kind: .filter, name: "HF low-pass", gainDB: -0.5, passband: FrequencyRange(lowerHz: 0, upperHz: 32e6))],
        site: AntennaSite(latitude: 0, longitude: 0, note: "placeholder")
    )

    static let whip = AntennaProfile(
        id: "field-whip", name: "Field telescopic", type: .telescopic,
        usableRange: FrequencyRange(lowerHz: 100e6, upperHz: 1e9), polarization: .vertical,
        chain: [ChainElement(kind: .lna, name: "915 MHz LNA", gainDB: 20, noiseFigureDB: 0.8)]
    )

    func testAntennaWarnings() {
        let wire = Self.randomWire
        XCTAssertNil(wire.warning(for: FrequencyRange(lowerHz: 5e6, upperHz: 7e6)))
        XCTAssertEqual(wire.warning(for: FrequencyRange(lowerHz: 902e6, upperHz: 928e6)),
                       .outsideUsableRange(band: FrequencyRange(lowerHz: 902e6, upperHz: 928e6), usable: wire.usableRange))
        XCTAssertEqual(wire.warning(for: FrequencyRange(lowerHz: 29e6, upperHz: 31e6)),
                       .partlyOutsideUsableRange(band: FrequencyRange(lowerHz: 29e6, upperHz: 31e6), usable: wire.usableRange))
        var filtered = wire
        filtered.usableRange = FrequencyRange(lowerHz: 100e3, upperHz: 60e6)
        XCTAssertEqual(filtered.warning(for: FrequencyRange(lowerHz: 40e6, upperHz: 41e6)),
                       .blockedByFilter(element: "HF low-pass", passband: FrequencyRange(lowerHz: 0, upperHz: 32e6)))
        XCTAssertTrue(wire.warning(for: FrequencyRange(lowerHz: 902e6, upperHz: 928e6))!.description.contains("902.000 to 928.000 MHz"))
    }

    func testChainGainAndFeedlineLoss() {
        let wire = Self.randomWire
        // 20 m of cable at 6.3 dB/100 m (interpolated at 20 MHz) = 1.26 dB, plus 0.5 dB filter.
        XCTAssertEqual(wire.feedline!.lossDB(atHz: 20e6), 1.26, accuracy: 1e-9)
        XCTAssertEqual(wire.chainGainDB(atHz: 20e6), -1.76, accuracy: 1e-9)
        XCTAssertTrue(wire.passes(10e6))
        XCTAssertFalse(wire.passes(50e6))
        XCTAssertFalse(wire.isCalibrated)
        XCTAssertEqual(Self.whip.chainGainDB(atHz: 915e6), 20)
    }

    func testStoreRoundTripsProfiles() throws {
        XCTAssertEqual(try store.receivers(), [], "an empty or missing directory lists nothing")
        var receiver = ReceiverProfile.rspduo
        receiver.id = "my-rspduo"
        receiver.serialNumber = "TEST-0001"
        try store.save(receiver)
        try store.save(Self.randomWire)
        try store.save(Self.whip)
        XCTAssertEqual(try store.receiver(id: "my-rspduo"), receiver)
        XCTAssertEqual(try store.antennas().map(\.id), ["field-whip", "home-random-wire"])
        XCTAssertEqual(try store.antenna(id: "home-random-wire"), Self.randomWire)
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        XCTAssertEqual(files, ["field-whip.antenna.json", "home-random-wire.antenna.json", "my-rspduo.receiver.json"],
                       "file names match the repository's .gitignore patterns")
        // Saving again replaces.
        receiver.name = "Renamed"
        try store.save(receiver)
        XCTAssertEqual(try store.receiver(id: "my-rspduo").name, "Renamed")
        try store.deleteReceiver(id: "my-rspduo")
        XCTAssertThrowsError(try store.receiver(id: "my-rspduo")) { XCTAssertEqual($0 as? ProfileStore.StoreError, .notFound("my-rspduo")) }
    }

    func testOneActionAntennaSwitching() throws {
        try store.save(Self.randomWire)
        try store.save(Self.whip)
        XCTAssertNil(try store.activeAntenna(receiverID: "sdrplay-rspduo", inputName: "Tuner 2 50 ohm"))
        try store.switchAntenna(to: "field-whip", receiverID: "sdrplay-rspduo", inputName: "Tuner 2 50 ohm")
        try store.switchAntenna(to: "home-random-wire", receiverID: "sdrplay-rspduo", inputName: "Tuner 1 Hi-Z")
        XCTAssertEqual(try store.activeAntenna(receiverID: "sdrplay-rspduo", inputName: "Tuner 2 50 ohm")?.name, "Field telescopic")
        XCTAssertEqual(try store.activeAntenna(receiverID: "sdrplay-rspduo", inputName: "Tuner 1 Hi-Z")?.name, "Home random wire")
        XCTAssertThrowsError(try store.switchAntenna(to: "missing", receiverID: "sdrplay-rspduo", inputName: "Tuner 1 Hi-Z"))
        // Deleting an antenna clears its assignment.
        try store.deleteAntenna(id: "field-whip")
        XCTAssertNil(try store.assignments().antennaID(receiverID: "sdrplay-rspduo", inputName: "Tuner 2 50 ohm"))
        XCTAssertEqual(try store.assignments().antennaID(receiverID: "sdrplay-rspduo", inputName: "Tuner 1 Hi-Z"), "home-random-wire")
    }

    func testRejectsUnsafeIDsAndNewerFiles() throws {
        for id in ["", "../escape", "a/b", ".hidden", "spaces here"] {
            XCTAssertFalse(ProfileStore.isValidID(id), id)
        }
        XCTAssertTrue(ProfileStore.isValidID("home-wire_2.v1"))
        var bad = Self.whip
        bad.id = "../escape"
        XCTAssertThrowsError(try store.save(bad)) { XCTAssertEqual($0 as? ProfileStore.StoreError, .invalidID("../escape")) }

        var future = Self.whip
        future.schemaVersion = AntennaProfile.currentSchemaVersion + 1
        try store.save(future)
        XCTAssertThrowsError(try store.antenna(id: "field-whip")) { error in
            guard case ProfileStore.StoreError.newerSchema = error else { return XCTFail("expected newerSchema, got \(error)") }
        }
    }

    func testProfilesInSigMFLeaveOutSerialAndSiteByDefault() throws {
        var receiver = ReceiverProfile.rspduo
        receiver.serialNumber = "TEST-0001"
        let settings = ReceiverSettings(sampleRate: 2e6, centerFrequencyHz: 10e6, inputName: "Tuner 1 Hi-Z", gain: .fixed(dB: 40))
        let fields = try ProfileMetadata.globalFields(receiver: receiver, settings: settings, antenna: Self.randomWire)
        XCTAssertEqual(fields["core:hw"], .string("SDRplay RSPduo, input Tuner 1 Hi-Z, antenna Home random wire"))

        let base = directory.appendingPathComponent("capture")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let writer = try SigMFWriter(baseURL: base, sampleRate: 2e6, centerFrequency: 10e6, extraGlobal: fields)
        try writer.append([0, 0, 0, 0])
        let recording = try writer.finish()
        let stored = ProfileMetadata.read(from: recording.metadata)
        XCTAssertEqual(stored.settings, settings)
        XCTAssertNil(stored.receiver?.serialNumber)
        XCTAssertNil(stored.antenna?.site)
        XCTAssertEqual(stored.antenna?.name, "Home random wire")
        XCTAssertEqual(stored.receiver?.referenceAccuracyPPM, 0.5)
        let text = try String(contentsOf: recording.metadataURL, encoding: .utf8)
        XCTAssertFalse(text.contains("latitude"))
        XCTAssertFalse(text.contains("TEST-0001"))
        guard case .array(let extensions)? = recording.metadata.global["core:extensions"] else { return XCTFail("no core:extensions") }
        XCTAssertEqual(extensions.count, 1)

        let withPrivate = try ProfileMetadata.globalFields(receiver: receiver, settings: settings, antenna: Self.randomWire,
                                                           privacy: .init(includeSerialNumber: true, includeAntennaSite: true))
        XCTAssertEqual(try withPrivate[ProfileMetadata.antennaProfileKey]?.decode(as: AntennaProfile.self).site, Self.randomWire.site)
        XCTAssertEqual(try withPrivate[ProfileMetadata.receiverProfileKey]?.decode(as: ReceiverProfile.self).serialNumber, "TEST-0001")
    }

    func testDirectionalityAndGainCoding() throws {
        var yagi = Self.whip
        yagi.type = .yagi
        yagi.directionality = .directional(bearingDegrees: 270, beamwidthDegrees: 40)
        yagi.gainDBi = [FrequencyPoint(frequencyHz: 915e6, value: 11)]
        let data = try JSONEncoder.profiles.encode(yagi)
        XCTAssertEqual(try JSONDecoder.profiles.decode(AntennaProfile.self, from: data), yagi)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("\"kind\" : \"directional\""))
    }
}
