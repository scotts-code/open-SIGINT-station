// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import XCTest
@testable import SIGINTProfiles

final class HamRadioProfileTests: XCTestCase {
    func testLibraryIDsAreUniqueAndValid() {
        let ids = ReceiverProfile.builtInLibrary.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count, "duplicate profile id")
        for id in ids {
            XCTAssertTrue(ProfileStore.isValidID(id), "\(id) is not a valid file name")
        }
        XCTAssertEqual(ReceiverProfile.builtInLibrary.first?.id, ReceiverProfile.rspduo.id)
        XCTAssertEqual(ReceiverProfile.builtIn(id: "icom-ic-7610")?.model, "IC-7610")
        XCTAssertNil(ReceiverProfile.builtIn(id: "no-such-radio"))
    }

    func testEveryLibraryProfileIsDocumented() {
        for profile in ReceiverProfile.hamRadioLibrary {
            let name = profile.id
            XCTAssertFalse(profile.sources?.isEmpty ?? true, "\(name) has no sources")
            XCTAssertTrue(profile.sources?.allSatisfy { $0.url?.hasPrefix("https://") ?? false } ?? false, "\(name) has a source without an https link")
            XCTAssertFalse(profile.iqInterfaces?.isEmpty ?? true, "\(name) does not say how I/Q is delivered")
            XCTAssertNotNil(profile.uncertainValues, "\(name) should list its assumptions, even if empty")
            XCTAssertNil(profile.serialNumber, "\(name): library profiles never carry a serial")
            XCTAssertFalse(profile.operatingModes.isEmpty, name)
            XCTAssertFalse(profile.frequencyRanges.isEmpty, name)
            XCTAssertGreaterThan(profile.referenceAccuracyPPM, 0, name)
            XCTAssertTrue(profile.usableBandwidthFraction > 0 && profile.usableBandwidthFraction <= 1, name)
            for input in profile.inputs {
                XCTAssertTrue(profile.frequencyRanges.contains { $0.overlaps(input.range) }, "\(name) input \(input.name) outside coverage")
            }
            for mode in profile.operatingModes {
                XCTAssertGreaterThan(mode.sampleRates.maximum, 0, "\(name) mode \(mode.name)")
                if let cap = mode.maxBandwidthHz {
                    XCTAssertLessThanOrEqual(cap, mode.sampleRates.maximum, "\(name) mode \(mode.name) wider than its rate")
                }
            }
        }
    }

    func testIcomUsableBandwidthMatchesPublishedFigures() {
        XCTAssertEqual(ReceiverProfile.icomIC7610.usableBandwidth(sampleRate: 1.92e6), 1.66e6, accuracy: 1)
        let r8600 = ReceiverProfile.icomICR8600
        XCTAssertEqual(r8600.usableBandwidth(sampleRate: 1.92e6, modeName: "I/Q 24-bit"), 1.63e6, accuracy: 10e3)
        XCTAssertEqual(r8600.usableBandwidth(sampleRate: 0.24e6, modeName: "I/Q 24-bit"), 203e3, accuracy: 1e3)
        XCTAssertLessThanOrEqual(r8600.usableBandwidth(sampleRate: 5.12e6, modeName: "I/Q 16-bit"), 4.48e6)
        XCTAssertFalse(r8600.mode(named: "I/Q 24-bit")!.sampleRates.supports(5.12e6), "24-bit stops at 3.84 MS/s")
        XCTAssertTrue(r8600.covers(1090e6))
        XCTAssertFalse(r8600.covers(840e6), "US version blocks the cellular band")
    }

    func testSettingsChecksWorkOnLibraryProfiles() {
        let flex = ReceiverProfile.flex6600
        let good = ReceiverSettings(sampleRate: 96e3, centerFrequencyHz: 14.1e6, inputName: "ANT 1", gain: .fixed(dB: 0))
        XCTAssertEqual(flex.issues(with: good), [])
        var tooFast = good
        tooFast.sampleRate = 1e6
        XCTAssertEqual(flex.issues(with: tooFast), [.sampleRateNotSupported(rate: 1e6, mode: "DAX IQ")])

        let kx3 = ReceiverProfile.elecraftKX3
        let kx3Settings = ReceiverSettings(sampleRate: 48e3, centerFrequencyHz: 7.1e6, inputName: "ANT", gain: .fixed(dB: 0))
        XCTAssertEqual(kx3.issues(with: kx3Settings), [])
    }

    func testReferenceUncertaintyFollowsSpec() {
        XCTAssertEqual(ReceiverProfile.flex6700.referenceStandardUncertaintyPPM, 0.02 / 3.0.squareRoot(), accuracy: 1e-12)
        XCTAssertEqual(ReceiverProfile.elecraftK4.referenceStandardUncertaintyPPM, 0.1 / 3.0.squareRoot(), accuracy: 1e-12)
    }

    func testLibraryProfilesRoundTripThroughJSON() throws {
        for profile in ReceiverProfile.builtInLibrary {
            let data = try JSONEncoder().encode(profile)
            let decoded = try JSONDecoder().decode(ReceiverProfile.self, from: data)
            XCTAssertEqual(decoded, profile, profile.id)
        }
    }

    func testProfilesWrittenBeforeTheNewFieldsStillLoad() throws {
        let data = try JSONEncoder().encode(ReceiverProfile.rspduo)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["iqInterfaces"] = nil
        object["sources"] = nil
        object["uncertainValues"] = nil
        let old = try JSONSerialization.data(withJSONObject: object)
        let decoded = try JSONDecoder().decode(ReceiverProfile.self, from: old)
        XCTAssertNil(decoded.iqInterfaces)
        XCTAssertEqual(decoded.id, ReceiverProfile.rspduo.id)
    }

    func testNetworkAndAnnouncedInterfacesAreMarked() {
        XCTAssertEqual(ReceiverProfile.elecraftK4.iqInterfaces?.first?.driverStatus, .awaitingDocumentation)
        XCTAssertEqual(ReceiverProfile.flex8600.iqInterfaces?.first?.kind, .network)
        XCTAssertEqual(ReceiverProfile.elecraftK3.iqInterfaces?.first?.kind, .ifOutput)
        XCTAssertEqual(ReceiverProfile.elecraftKX3.iqInterfaces?.first?.kind, .soundCardAnalog)
        XCTAssertEqual(ReceiverProfile.flex6600.coherentChannels, 2)
        XCTAssertEqual(ReceiverProfile.flex6600.operatingModes.first?.channels, 4)
    }
}
