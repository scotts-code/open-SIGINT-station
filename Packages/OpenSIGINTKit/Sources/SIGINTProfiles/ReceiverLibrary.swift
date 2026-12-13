// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// How a radio hands I/Q (or something an SDR can turn into I/Q) to a
/// computer.
public struct IQInterface: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        /// Digital I/Q over USB.
        case usb
        /// Digital I/Q over Ethernet.
        case ethernet
        /// Analog baseband I and Q into a sound card.
        case analogAudio
        /// A wideband IF output, for an external SDR.
        case ifOutput
        /// No I/Q path is documented.
        case none

        public var label: String {
            switch self {
            case .usb: return "Digital I/Q over USB"
            case .ethernet: return "Digital I/Q over Ethernet"
            case .analogAudio: return "Analog I/Q to a sound card"
            case .ifOutput: return "IF output for an external SDR"
            case .none: return "No I/Q output"
            }
        }
    }

    public enum Status: String, Codable, Sendable {
        case available
        /// Announced by the maker but not released yet.
        case pending
        case notAvailable
    }

    public var kind: Kind
    public var status: Status
    public var sampleRates: [Double]?
    public var bitDepths: [Int]?
    /// Usable I/Q bandwidth at each sample rate, if the maker gives it.
    public var bandwidthsHz: [Double]?
    /// For `.ifOutput`: the IF center frequency.
    public var ifFrequencyHz: Double?
    /// Simultaneous I/Q streams.
    public var streams: Int?
    public var summary: String

    public init(kind: Kind, status: Status = .available, sampleRates: [Double]? = nil, bitDepths: [Int]? = nil,
                bandwidthsHz: [Double]? = nil, ifFrequencyHz: Double? = nil, streams: Int? = nil, summary: String) {
        self.kind = kind
        self.status = status
        self.sampleRates = sampleRates
        self.bitDepths = bitDepths
        self.bandwidthsHz = bandwidthsHz
        self.ifFrequencyHz = ifFrequencyHz
        self.streams = streams
        self.summary = summary
    }
}

/// Starting profiles for known receivers and transceivers, to copy and
/// refine. The SDRplay RSPduo is the reference platform; the amateur
/// transceivers are here because several of them stream I/Q.
///
/// Figures marked "check" in a profile's notes are planning values that
/// were not confirmed against the maker's specification page when the
/// entry was written; they feed the accuracy model until replaced by a
/// calibration (a WWV ppm correction, a level calibration).
public enum ReceiverLibrary {
    public static var all: [ReceiverProfile] {
        [ReceiverProfile.rspduo] + transceivers
    }

    public static var transceivers: [ReceiverProfile] {
        [icomIC7610, icomICR8600, yaesuFTDX101, kenwoodTS890S, elecraftKX3, elecraftK3, elecraftK4, flex6000, flex8000]
    }

    public static func profile(id: String) -> ReceiverProfile? {
        all.first { $0.id == id }
    }

    private static func hf(_ lower: Double, _ upper: Double) -> FrequencyRange {
        FrequencyRange(lowerHz: lower, upperHz: upper)
    }

    private static func fixedRate(_ name: String, _ rates: [Double], channels: Int = 1, maxBandwidth: Double? = nil) -> OperatingMode {
        OperatingMode(name: name, channels: channels, sampleRates: .discrete(rates), maxBandwidthHz: maxBandwidth)
    }

    // MARK: Icom

    /// Icom IC-7610. I/Q from the main or sub receiver over USB: 1.92 MS/s,
    /// 16 bits, little-endian I then Q, 1.66 MHz usable (IC-7610 I/Q
    /// reference manual, "I/Q data format"; Icom's HDSDR package).
    public static let icomIC7610 = ReceiverProfile(
        id: "icom-ic-7610", name: "Icom IC-7610", manufacturer: "Icom", model: "IC-7610",
        frequencyRanges: [hf(30e3, 60e6)],
        inputs: [ReceiverInput(name: "ANT 1", range: hf(30e3, 60e6), impedanceOhms: 50),
                 ReceiverInput(name: "ANT 2", range: hf(30e3, 60e6), impedanceOhms: 50),
                 ReceiverInput(name: "RX ANT", range: hf(30e3, 60e6), impedanceOhms: 50)],
        operatingModes: [fixedRate("USB I/Q", [1.92e6], maxBandwidth: 1.66e6)],
        usableBandwidthFraction: 1.66 / 1.92, adcBits: 16,
        referenceAccuracyPPM: 0.5, supportsExternalReference: true,
        timestampSource: .ntp, timestampJitterSeconds: 0.005,
        gainControl: GainControl(hasAGC: true, notes: "RF gain, preamps and attenuator set on the radio"),
        coherentChannels: 1,
        frequencyReference: .internalOscillator(ppm: 0.5, label: "Internal oscillator"),
        iqInterface: IQInterface(kind: .usb, sampleRates: [1.92e6], bitDepths: [16], bandwidthsHz: [1.66e6],
                                 summary: "1.92 MS/s, 16-bit I/Q from MAIN or SUB over the rear USB port."),
        notes: "Check: 30 kHz to 60 MHz coverage, 0.5 ppm stability and the 10 MHz reference input against the IC-7610 specifications."
    )

    /// Icom IC-R8600 (a receiver, listed with the Icom family). I/Q rates
    /// 5.12, 3.84, 1.92, 0.96, 0.48 and 0.24 MS/s at 16 or 24 bits, with
    /// usable bandwidths 4.48 (16-bit only), 3.31, 1.63, 0.815, 0.408 and
    /// 0.203 MHz (IC-R8600 I/Q reference manual).
    public static let icomICR8600 = ReceiverProfile(
        id: "icom-ic-r8600", name: "Icom IC-R8600", manufacturer: "Icom", model: "IC-R8600",
        frequencyRanges: [hf(10e3, 3e9)],
        inputs: [ReceiverInput(name: "ANT 1", range: hf(10e3, 3e9), impedanceOhms: 50),
                 ReceiverInput(name: "ANT 2", range: hf(10e3, 3e9), impedanceOhms: 50),
                 ReceiverInput(name: "ANT 3 (HF)", range: hf(10e3, 30e6), impedanceOhms: 500)],
        operatingModes: [
            fixedRate("I/Q 16-bit", [5.12e6, 3.84e6, 1.92e6, 0.96e6, 0.48e6, 0.24e6], maxBandwidth: 4.48e6),
            fixedRate("I/Q 24-bit", [3.84e6, 1.92e6, 0.96e6, 0.48e6, 0.24e6], maxBandwidth: 3.31e6),
        ],
        usableBandwidthFraction: 0.85, adcBits: 16,
        referenceAccuracyPPM: 0.5, supportsExternalReference: true,
        timestampSource: .ntp, timestampJitterSeconds: 0.005,
        gainControl: GainControl(hasAGC: true),
        frequencyReference: .internalOscillator(ppm: 0.5, label: "Internal oscillator"),
        iqInterface: IQInterface(kind: .usb, sampleRates: [5.12e6, 3.84e6, 1.92e6, 0.96e6, 0.48e6, 0.24e6], bitDepths: [16, 24],
                                 bandwidthsHz: [4.48e6, 3.31e6, 1.63e6, 0.815e6, 0.408e6, 0.203e6],
                                 summary: "Up to 5.12 MS/s I/Q over USB 3.0, 16 or 24 bits."),
        notes: "Check: coverage, input impedances, 0.5 ppm stability and the 10 MHz reference input against the IC-R8600 specifications."
    )

    // MARK: Yaesu

    /// Yaesu FTDX101D / FTDX101MP. No I/Q output; a rear jack gives the
    /// 9 MHz first IF in wideband form, ahead of the roofing filters, for an
    /// external panadapter or SDR (ARRL QST product review, FTDX101D, 2019).
    public static let yaesuFTDX101 = ReceiverProfile(
        id: "yaesu-ftdx101", name: "Yaesu FTDX101 (IF output)", manufacturer: "Yaesu", model: "FTDX101D/MP",
        frequencyRanges: [hf(30e3, 75e6)],
        inputs: [ReceiverInput(name: "ANT", range: hf(30e3, 75e6), impedanceOhms: 50),
                 ReceiverInput(name: "RX ANT", range: hf(30e3, 75e6), impedanceOhms: 50)],
        operatingModes: [OperatingMode(name: "IF output to external SDR", channels: 1, sampleRates: .range(minimum: 48e3, maximum: 10e6))],
        usableBandwidthFraction: 0.8, adcBits: 14,
        referenceAccuracyPPM: 0.1, supportsExternalReference: false,
        timestampSource: .ntp, timestampJitterSeconds: 0.005,
        gainControl: GainControl(hasAGC: true),
        frequencyReference: .internalOscillator(ppm: 0.1, label: "Internal OCXO"),
        iqInterface: IQInterface(kind: .ifOutput, ifFrequencyHz: 9e6,
                                 summary: "Wideband 9 MHz first IF on a rear jack, ahead of the roofing filters. Feed it to an SDR."),
        notes: "Accuracy depends on the SDR on the IF output; build a chain with that SDR. Check: the 0.1 ppm OCXO figure and the IF frequency against the FTDX101 manual."
    )

    // MARK: Kenwood

    /// Kenwood TS-890S. Kenwood documents no I/Q or IF output; the band scope
    /// samples at 39 MHz with a 14-bit ADC inside the radio, and RX IN /
    /// RX OUT jacks let an SDR share the receive antenna (Kenwood TS-890S
    /// product pages).
    public static let kenwoodTS890S = ReceiverProfile(
        id: "kenwood-ts-890s", name: "Kenwood TS-890S (no I/Q)", manufacturer: "Kenwood", model: "TS-890S",
        frequencyRanges: [hf(130e3, 30e6), hf(50e6, 54e6)],
        inputs: [ReceiverInput(name: "ANT 1", range: hf(130e3, 54e6), impedanceOhms: 50),
                 ReceiverInput(name: "RX IN", range: hf(130e3, 54e6), impedanceOhms: 50)],
        operatingModes: [OperatingMode(name: "none", channels: 1, sampleRates: .discrete([]))],
        usableBandwidthFraction: 0.8, adcBits: 14,
        referenceAccuracyPPM: 0.5,
        timestampSource: .ntp,
        gainControl: GainControl(hasAGC: true),
        iqInterface: IQInterface(kind: .none, status: .notAvailable,
                                 summary: "No documented I/Q or IF output. Use RX OUT to pass the antenna to an SDR."),
        notes: "Listed so the station knows it cannot stream from this radio. Check: coverage and stability figures (placeholders)."
    )

    // MARK: Elecraft

    /// Elecraft KX3. Analog RX I/Q on a 2.5 mm jack to a sound card; span
    /// equals the sound card rate (48, 96 or 192 kHz), with the I/Q gain
    /// down about 2.5 dB at +/-24 kHz, 4 dB at +/-48 kHz and 7 dB at
    /// +/-96 kHz (KX3 owner's manual, "SDR applications").
    public static let elecraftKX3 = ReceiverProfile(
        id: "elecraft-kx3", name: "Elecraft KX3", manufacturer: "Elecraft", model: "KX3",
        frequencyRanges: [hf(0.5e6, 32e6), hf(44e6, 54e6)],
        inputs: [ReceiverInput(name: "ANT", range: hf(0.5e6, 54e6), impedanceOhms: 50)],
        operatingModes: [fixedRate("RX I/Q via sound card", [48e3, 96e3, 192e3])],
        usableBandwidthFraction: 0.8, adcBits: 24,
        referenceAccuracyPPM: 1.0,
        timestampSource: .ntp, timestampJitterSeconds: 0.01,
        gainControl: GainControl(hasAGC: true, notes: "I/Q gain droops toward the span edges; see the chain notes"),
        noiseFigureDB: [],
        frequencyReference: .internalOscillator(ppm: 1.0, label: "Internal oscillator (KXTCXO option improves it)"),
        iqInterface: IQInterface(kind: .analogAudio, sampleRates: [48e3, 96e3, 192e3],
                                 summary: "Analog RX I/Q jack (2.5 mm) into a stereo sound card; span = sound card rate."),
        notes: "ADC bits are the sound card's. Check: coverage and the 1 ppm reference figure (placeholder)."
    )

    /// Elecraft K3 / K3S. No I/Q; the KXV3 option brings out the 8.215 MHz
    /// first IF for a panadapter or external SDR.
    public static let elecraftK3 = ReceiverProfile(
        id: "elecraft-k3", name: "Elecraft K3/K3S (IF output)", manufacturer: "Elecraft", model: "K3/K3S",
        frequencyRanges: [hf(0.5e6, 30e6), hf(48e6, 54e6)],
        inputs: [ReceiverInput(name: "ANT 1", range: hf(0.5e6, 54e6), impedanceOhms: 50),
                 ReceiverInput(name: "RX ANT", range: hf(0.5e6, 54e6), impedanceOhms: 50)],
        operatingModes: [OperatingMode(name: "IF output to external SDR", channels: 1, sampleRates: .range(minimum: 48e3, maximum: 10e6))],
        usableBandwidthFraction: 0.8, adcBits: 14,
        referenceAccuracyPPM: 1.0,
        timestampSource: .ntp,
        gainControl: GainControl(hasAGC: true),
        frequencyReference: .internalOscillator(ppm: 1.0, label: "Internal TCXO"),
        iqInterface: IQInterface(kind: .ifOutput, ifFrequencyHz: 8.215e6,
                                 summary: "First IF (8.215 MHz) out through the KXV3 option, for an SDR or panadapter."),
        notes: "Accuracy depends on the SDR on the IF output. Check: IF frequency, coverage and reference figures (placeholders)."
    )

    /// Elecraft K4 (K4, K4D, K4HD). A direct-sampling SDR. Raw I/Q over
    /// Ethernet is listed as "pending" in the K4 programmer's reference
    /// (rev. D4); a K4D or K4HD may give a second stream.
    public static let elecraftK4 = ReceiverProfile(
        id: "elecraft-k4", name: "Elecraft K4", manufacturer: "Elecraft", model: "K4/K4D/K4HD",
        frequencyRanges: [hf(100e3, 54e6)],
        inputs: [ReceiverInput(name: "ANT 1", range: hf(100e3, 54e6), impedanceOhms: 50),
                 ReceiverInput(name: "RX ANT", range: hf(100e3, 54e6), impedanceOhms: 50)],
        operatingModes: [OperatingMode(name: "Ethernet I/Q (pending)", channels: 2, sampleRates: .discrete([]))],
        usableBandwidthFraction: 0.8, adcBits: 16,
        referenceAccuracyPPM: 0.5,
        timestampSource: .ntp,
        gainControl: GainControl(hasAGC: true),
        coherentChannels: 2,
        frequencyReference: .internalOscillator(ppm: 0.5, label: "Internal reference"),
        iqInterface: IQInterface(kind: .ethernet, status: .pending, streams: 2,
                                 summary: "Raw I/Q over Ethernet announced as pending; two streams possible on K4D/K4HD."),
        notes: "Sample rates unknown until Elecraft publishes the I/Q protocol. Check: coverage, ADC and reference (placeholders)."
    )

    // MARK: FlexRadio

    /// FlexRadio FLEX-6000 series (6400, 6600 and others). DAX IQ streams at
    /// 24, 48, 96 or 192 kHz over Ethernet. FLEX-6400/6600: 30 kHz to 54 MHz,
    /// 16-bit ADC at 122.88 (6400) or 245.76 (6600) MS/s, 0.5 ppm TCXO,
    /// 10 MHz reference input (1 to 3.3 V p-p), GPSDO option at 5e-12
    /// locked and about 2e-8 in holdover; 6400 has one SCU, 6600 two
    /// (FLEX-6400/6600 hardware reference manual).
    public static let flex6000 = ReceiverProfile(
        id: "flexradio-flex-6000", name: "FlexRadio FLEX-6000 series", manufacturer: "FlexRadio", model: "FLEX-6400/6600",
        frequencyRanges: [hf(30e3, 54e6)],
        inputs: [ReceiverInput(name: "ANT 1", range: hf(30e3, 54e6), impedanceOhms: 50),
                 ReceiverInput(name: "ANT 2", range: hf(30e3, 54e6), impedanceOhms: 50),
                 ReceiverInput(name: "RX A", range: hf(30e3, 54e6), impedanceOhms: 50)],
        operatingModes: [fixedRate("DAX IQ", [24e3, 48e3, 96e3, 192e3], channels: 4)],
        usableBandwidthFraction: 0.9, adcBits: 16,
        referenceAccuracyPPM: 0.5, supportsExternalReference: true,
        timestampSource: .ntp, timestampJitterSeconds: 0.005,
        gainControl: GainControl(hasAGC: true),
        coherentChannels: 2,
        frequencyReference: .internalOscillator(ppm: 0.5, label: "Internal 0.5 ppm TCXO"),
        iqInterface: IQInterface(kind: .ethernet, sampleRates: [24e3, 48e3, 96e3, 192e3], streams: 4,
                                 summary: "DAX IQ over Ethernet at 24 to 192 kHz, one stream per panadapter."),
        notes: "With the GPSDO option set the reference to GPSDO (locked 5e-6 ppm, holdover 0.02 ppm). Coherent channels: one per SCU."
    )

    /// FlexRadio FLEX-8000 series (8400, 8600). DAX IQ at 24, 48, 96 or
    /// 192 kHz; the 8600 offers up to four independent IQ streams.
    public static let flex8000 = ReceiverProfile(
        id: "flexradio-flex-8000", name: "FlexRadio FLEX-8000 series", manufacturer: "FlexRadio", model: "FLEX-8400/8600",
        frequencyRanges: [hf(30e3, 54e6)],
        inputs: [ReceiverInput(name: "ANT 1", range: hf(30e3, 54e6), impedanceOhms: 50),
                 ReceiverInput(name: "ANT 2", range: hf(30e3, 54e6), impedanceOhms: 50)],
        operatingModes: [fixedRate("DAX IQ", [24e3, 48e3, 96e3, 192e3], channels: 4)],
        usableBandwidthFraction: 0.9, adcBits: 16,
        referenceAccuracyPPM: 0.5, supportsExternalReference: true,
        timestampSource: .ntp, timestampJitterSeconds: 0.005,
        gainControl: GainControl(hasAGC: true),
        coherentChannels: 2,
        frequencyReference: .internalOscillator(ppm: 0.5, label: "Internal oscillator"),
        iqInterface: IQInterface(kind: .ethernet, sampleRates: [24e3, 48e3, 96e3, 192e3], streams: 4,
                                 summary: "DAX IQ over Ethernet at 24 to 192 kHz, up to four streams."),
        notes: "Check: coverage, ADC, reference and GPSDO figures against the FLEX-8000 hardware manual (placeholders from the 6000 series)."
    )
}
