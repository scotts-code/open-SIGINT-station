// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

extension ReceiverProfile {
    /// SDRplay RSPduo, the reference test and validation receiver.
    ///
    /// Figures from the SDRplay RSPduo datasheet (v0.5,
    /// https://www.sdrplay.com/docs/RSPduoDatasheetV0.5.pdf): 1 kHz to 2 GHz
    /// on both 50-ohm tuner inputs, 1 kHz to 30 MHz on the tuner 1 Hi-Z
    /// input; 14-bit ADC up to 6.048 MS/s, 12-bit to 8.064, 10-bit to 9.216
    /// and 8-bit above; 2 to 10.66 MS/s single tuner with IF filters up to
    /// 8 MHz; dual tuner gives two 2 MS/s streams with IF filters up to
    /// 1.536 MHz; 0.5 ppm TCXO, trimmable to 0.01 ppm; 24 MHz external
    /// reference input; no PPS input. The noise figures are the datasheet's
    /// typical values on the 50-ohm inputs.
    ///
    /// The 0.8 usable-bandwidth fraction, the NTP timestamps and the 5 ms
    /// host buffering jitter are assumptions for validation to refine (R-06).
    public static let rspduo = ReceiverProfile(
        id: "sdrplay-rspduo",
        name: "SDRplay RSPduo",
        manufacturer: "SDRplay",
        model: "RSPduo",
        frequencyRanges: [FrequencyRange(lowerHz: 1e3, upperHz: 2e9)],
        inputs: [
            ReceiverInput(name: "Tuner 1 50 ohm", range: FrequencyRange(lowerHz: 1e3, upperHz: 2e9), impedanceOhms: 50),
            ReceiverInput(name: "Tuner 1 Hi-Z", range: FrequencyRange(lowerHz: 1e3, upperHz: 30e6), impedanceOhms: 1_000,
                          notes: "Balanced high-impedance input for wire antennas"),
            ReceiverInput(name: "Tuner 2 50 ohm", range: FrequencyRange(lowerHz: 1e3, upperHz: 2e9), impedanceOhms: 50,
                          notes: "Bias-T available on this input"),
        ],
        operatingModes: [
            OperatingMode(name: "single tuner", channels: 1, sampleRates: .range(minimum: 2e6, maximum: 10.66e6), maxBandwidthHz: 8e6),
            OperatingMode(name: "dual tuner", channels: 2, sampleRates: .discrete([2e6]), maxBandwidthHz: 1.536e6),
        ],
        usableBandwidthFraction: 0.8,
        adcBits: 14,
        adcBitsAboveSampleRate: [
            ADCStep(sampleRate: 6.048e6, bits: 12),
            ADCStep(sampleRate: 8.064e6, bits: 10),
            ADCStep(sampleRate: 9.216e6, bits: 8),
        ],
        referenceAccuracyPPM: 0.5,
        supportsExternalReference: true,
        supportsPPS: false,
        timestampSource: .ntp,
        timestampJitterSeconds: 0.005,
        gainControl: GainControl(hasAGC: true, manualGainRangeDB: ValueRange(minimum: 20, maximum: 59),
                                 notes: "IF gain reduction 20 to 59 dB, plus LNA states that depend on frequency"),
        coherentChannels: 2,
        noiseFigureDB: [
            FrequencyPoint(frequencyHz: 2e6, value: 18), FrequencyPoint(frequencyHz: 12e6, value: 15),
            FrequencyPoint(frequencyHz: 40e6, value: 15), FrequencyPoint(frequencyHz: 100e6, value: 3.3),
            FrequencyPoint(frequencyHz: 200e6, value: 3.3), FrequencyPoint(frequencyHz: 340e6, value: 5.8),
            FrequencyPoint(frequencyHz: 660e6, value: 3.6), FrequencyPoint(frequencyHz: 1.5e9, value: 4.3),
            FrequencyPoint(frequencyHz: 1.8e9, value: 5.0),
        ],
        switchableFilters: ReceiverFilter.rspduoNotches,
        frequencyReference: .rspduoInternal,
        notes: "Reference profile from the datasheet. Run a WWV calibration to replace the 0.5 ppm bound with a measured offset.",
        externalClockInput: .rspduo
    )

    /// The RSPduo's clock input takes 24 MHz (MCX, sine or square, 1 to
    /// 3.3 V peak to peak), switched in automatically if present at power-up
    /// (RSPduo datasheet v0.5, "Reference clock"). A 10 MHz GPSDO needs a
    /// 24 MHz output or a synthesizer in between.
    public static let rspduoExternalClockHz = 24e6

    /// A cautious profile for a receiver nobody has described yet (R-04):
    /// an 8-bit ADC, a 50 ppm crystal, 75% usable bandwidth and an
    /// unsynchronised clock. Edit it once the receiver is known.
    public static func conservativeDefault(sampleRate: Double, id: String = "unknown-receiver", name: String = "Unknown receiver") -> ReceiverProfile {
        ReceiverProfile(
            id: id, name: name,
            frequencyRanges: [FrequencyRange(lowerHz: 0, upperHz: 6e9)],
            inputs: [ReceiverInput(name: "Input", range: FrequencyRange(lowerHz: 0, upperHz: 6e9))],
            operatingModes: [OperatingMode(name: "default", channels: 1, sampleRates: .discrete([sampleRate]))],
            usableBandwidthFraction: 0.75, adcBits: 8, referenceAccuracyPPM: 50,
            timestampSource: .hostClock, timestampJitterSeconds: 0.05,
            gainControl: GainControl(hasAGC: false),
            notes: "Conservative default. Measurements are flagged as limited by these assumptions."
        )
    }

    /// An ideal source for synthetic recordings from SIGINTSynthesis: exact
    /// frequency and timing, float samples (24 effective bits) and the whole
    /// band usable. Limits then come only from the sample rate, the FFT and
    /// the noise, which is what generator-driven tests should score against.
    public static func synthetic(sampleRate: Double) -> ReceiverProfile {
        ReceiverProfile(
            id: "synthetic", name: "Synthetic source",
            frequencyRanges: [FrequencyRange(lowerHz: -1e12, upperHz: 1e12)],
            inputs: [ReceiverInput(name: "Synthetic", range: FrequencyRange(lowerHz: -1e12, upperHz: 1e12))],
            operatingModes: [OperatingMode(name: "file", channels: 1, sampleRates: .range(minimum: 1, maximum: 1e12))],
            usableBandwidthFraction: 1, adcBits: 24, referenceAccuracyPPM: 0,
            timestampSource: .gpsPPS, timestampJitterSeconds: 0,
            gainControl: GainControl(hasAGC: false),
            notes: "Ideal profile for synthetic scenes."
        )
    }
}
