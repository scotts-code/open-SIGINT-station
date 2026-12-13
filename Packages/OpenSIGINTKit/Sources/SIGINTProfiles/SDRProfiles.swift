// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

// Library profiles for general-purpose SDRs and for spectrum analyzers that
// deliver power sweeps. Each lists its sources; anything not published is in
// `uncertainValues`. The HackRF One has a receive-only driver (SIGINTHackRF);
// the tinySA has none yet. See Docs/sdr-and-analyzer-profiles.md.
//
// The app is receive-only. The HackRF One can transmit; its profile and any
// future driver use the receive path only.

extension ReceiverProfile {
    /// General-purpose SDRs other than the RSPduo.
    public static var sdrLibrary: [ReceiverProfile] { [hackrfOne] }

    /// Spectrum analyzers: power sweeps, no I/Q.
    public static var spectrumAnalyzerLibrary: [ReceiverProfile] { [tinySAUltraPlusZS407] }
}

// MARK: - HackRF One

extension ReceiverProfile {
    /// Great Scott Gadgets HackRF One, receive path only.
    ///
    /// 1 MHz to 6 GHz, 2 to 20 MS/s complex, 8-bit (MAX5864), half duplex,
    /// USB 2.0 High Speed, one 50 ohm SMA antenna port (-5 dBm maximum with
    /// the RF amp on), 10 MHz CLKIN and CLKOUT. RX gains: RF amp 0 or about
    /// 11 dB, IF (LNA) 0 to 40 dB in 8 dB steps, baseband (VGA) 0 to 62 dB in
    /// 2 dB steps. libhackrf sets the baseband filter to the widest setting
    /// no more than 75% of the sample rate, so 0.75 is the usable fraction.
    /// Below 8 MS/s the MAX2837's 1.75 MHz minimum filter doesn't stop
    /// aliasing well; sample at 8 MS/s or more and decimate.
    public static let hackrfOne = ReceiverProfile(
        id: "greatscottgadgets-hackrf-one",
        name: "HackRF One (receive only)",
        manufacturer: "Great Scott Gadgets",
        model: "HackRF One",
        frequencyRanges: [FrequencyRange(lowerHz: 1e6, upperHz: 6e9)],
        inputs: [
            ReceiverInput(name: "ANTENNA", range: FrequencyRange(lowerHz: 1e6, upperHz: 6e9), impedanceOhms: 50,
                          notes: "Maximum -5 dBm with the RF amp on (about +10 dBm with it off, but one wrong setting destroys the front end): use an attenuator near strong signals. Software-switched antenna power, 3.0 to 3.3 V up to 50 mA."),
        ],
        operatingModes: [
            OperatingMode(name: "receive", channels: 1, sampleRates: .range(minimum: 2e6, maximum: 20e6)),
        ],
        usableBandwidthFraction: 0.75,
        adcBits: 8,
        referenceAccuracyPPM: 25,
        supportsExternalReference: true,
        supportsPPS: false,
        timestampSource: .ntp,
        timestampJitterSeconds: 0.005,
        gainControl: GainControl(hasAGC: false, manualGainRangeDB: ValueRange(minimum: 0, maximum: 113),
                                 notes: "RF amp 0 or about 11 dB, IF (LNA) 0 to 40 dB in 8 dB steps, baseband (VGA) 0 to 62 dB in 2 dB steps. Start at RF 0, IF 16, baseband 16."),
        coherentChannels: 1,
        frequencyReference: .internalOscillator(ppm: 25, label: "Internal 25 MHz crystal (about 25 ppm)"),
        notes: "Zero-IF receiver: expect a DC spike and LO leakage at the center, so tune the signal of interest off center. Sample at 8 MS/s or more (the baseband filter can't stop aliasing at lower rates) and decimate. USB 2.0 can drop samples at 20 MS/s on a busy host. Take a 10 MHz GPSDO on CLKIN for frequency work: the internal crystal is the weakest part of this receiver's accuracy. Receive only in this app: the transmit path is never used.",
        iqInterfaces: [
            IQInterface(kind: .usbBulk, name: "USB 2.0 High Speed (Micro-B), libhackrf",
                        sampleFormat: "8-bit signed, I then Q interleaved",
                        control: "libhackrf vendor requests on the same USB link",
                        driverStatus: .available,
                        driverNotes: "libhackrf (BSD-3-Clause, so no linking exception needed; packaged by Homebrew) gives receive streaming, tuning, gains, the baseband filter and clock status (hackrf_clock -i). The driver must never start transmit or set transmit gain. Firmware sweep mode (hackrf_sweep) can feed the power-sweep source too."),
        ],
        sources: [
            ProfileSource(title: "HackRF One (Great Scott Gadgets documentation)", url: "https://hackrf.readthedocs.io/en/latest/hackrf_one.html",
                          supports: "1 MHz to 6 GHz, 2 to 20 MS/s, 8 bits, half duplex, USB 2.0, antenna power, -5 dBm maximum input"),
            ProfileSource(title: "External Clock Interface (CLKIN and CLKOUT)", url: "https://hackrf.readthedocs.io/en/latest/external_clock_interface.html",
                          supports: "10 MHz 3.3 V square wave, high-impedance SMA CLKIN, never above 3.3 V or below 0 V, switched in when a stream starts"),
            ProfileSource(title: "Synchronization Checklist", url: "https://hackrf.readthedocs.io/en/latest/synchronization_checklist.html",
                          supports: "CLKIN 0 V to 3.0-3.3 V, sine accepted with more phase noise, hackrf_clock -i"),
            ProfileSource(title: "Sampling Rate and Baseband Filters", url: "https://hackrf.readthedocs.io/en/latest/sampling_rate.html",
                          supports: "MAX5864 and MAX2837 below 8 MS/s, 1.75 MHz minimum filter"),
            ProfileSource(title: "Setting Gain Controls for RX", url: "https://hackrf.readthedocs.io/en/latest/setting_gain.html",
                          supports: "RF, IF and baseband gain ranges and steps"),
            ProfileSource(title: "libhackrf source (hackrf.c)", url: "https://github.com/greatscottgadgets/hackrf/blob/main/host/libhackrf/src/hackrf.c",
                          supports: "baseband filter set to at most 75% of the sample rate; BSD-3-Clause licence"),
            ProfileSource(title: "HackRF One baseband schematic", url: "https://github.com/greatscottgadgets/hackrf/blob/main/hardware/hackrf-one/baseband.kicad_sch",
                          supports: "main crystal X1, Abracon ABM8-25.000MHZ-10-D1G-T"),
            ProfileSource(title: "Abracon ABM8-25.000MHZ-10-D1G-T (DigiKey)", url: "https://www.digikey.ca/en/products/detail/abracon-llc/ABM8-25-000MHZ-10-D1G-T/5980064",
                          supports: "+/-10 ppm tolerance, +/-15 ppm stability, -40 to 85 C"),
        ],
        uncertainValues: [
            "referenceAccuracyPPM: Great Scott Gadgets publish no figure; 25 ppm is the schematic's crystal (10 ppm tolerance plus 15 ppm over temperature), before aging. Clones may use other parts. A WWV calibration or a GPSDO on CLKIN replaces it.",
            "usableBandwidthFraction: 0.75 follows libhackrf's automatic baseband filter; the filter's actual roll-off is not specified.",
            hostTimestampAssumption,
        ],
        dataProducts: [.iq, .powerSweep],
        sweepCapability: SweepCapability(
            resolutionBandwidthsHz: [2_445, 5e6], continuousRBW: true, maximumPointsPerSweep: 4_096, unlimitedPoints: true,
            frequencyAccuracy: .reference, maximumInputDBm: -5,
            interface: "Firmware sweep mode through libhackrf (as hackrf_sweep): FFT bins of 2,445 Hz to 5 MHz, tuning in 20 MHz steps across the range",
            driverNotes: "Levels are uncalibrated dB until a level calibration is applied. hackrf_sweep's points-per-sweep depend on the range and bin width; 4,096 is a planning figure for one block."
        ),
        externalClockInput: .hackrfOne
    )
}

// MARK: - tinySA Ultra+

extension ReceiverProfile {
    /// tinySA Ultra+ ZS407 handheld spectrum analyzer: power sweeps over USB,
    /// no I/Q.
    ///
    /// 100 kHz to 900 MHz in normal mode and to 7.3 GHz in Ultra mode; RBW
    /// 0.2, 1, 3, 10, 30, 100, 300, 600 and 850 kHz; frequency accuracy
    /// specified as the selected RBW; level within +/-2 dB after
    /// calibration (linearity +/-2 dB below 5.3 GHz, +/-5 dB from 5.3 to
    /// 6 GHz), 0.5 dB detector resolution; over 1000 points/s at the widest
    /// RBW; 50 us shortest burst at 850 kHz RBW in zero span; +6 dBm
    /// absolute maximum at 0 dB attenuation; 20 dB LNA with 5 dB noise
    /// figure to 6 GHz; no external reference input (tinySA wiki,
    /// TinySA4 specification).
    public static let tinySAUltraPlusZS407 = ReceiverProfile(
        id: "tinysa-ultra-plus-zs407",
        name: "tinySA Ultra+ ZS407 (sweeps only)",
        manufacturer: "tinySA",
        model: "Ultra+ ZS407",
        frequencyRanges: [FrequencyRange(lowerHz: 100e3, upperHz: 7.3e9)],
        inputs: [
            ReceiverInput(name: "RF", range: FrequencyRange(lowerHz: 100e3, upperHz: 7.3e9), impedanceOhms: 50,
                          notes: "50 ohms with 10 dB or more attenuation. +6 dBm absolute maximum at 0 dB attenuation, +/-5 V DC. Best accuracy below -25 dBm. Normal mode to 900 MHz; Ultra mode (harmonic mixing) above, where images and spurs need the spur-removal setting."),
        ],
        operatingModes: [],
        usableBandwidthFraction: 1,
        adcBits: 0,
        referenceAccuracyPPM: 5,
        supportsExternalReference: false,
        timestampSource: .hostClock,
        timestampJitterSeconds: 0.05,
        gainControl: GainControl(hasAGC: true, manualGainRangeDB: ValueRange(minimum: 0, maximum: 31),
                                 notes: "Input attenuator 0 to 31 dB in 1 dB steps (automatic by default), plus a switchable 20 dB LNA. Set the attenuation manually for measurements."),
        noiseFigureDB: [FrequencyPoint(frequencyHz: 100e3, value: 5), FrequencyPoint(frequencyHz: 6e9, value: 5)],
        frequencyReference: .internalOscillator(ppm: 5, label: "Internal reference (not published, 5 ppm assumed)"),
        notes: "A swept spectrum analyzer: it gives power against frequency, not I/Q, so pulse width, PRI, time of arrival, modulation and decoding are out of reach. Useful as a wide, calibrated-level survey to 7.3 GHz and as a level check for the SDRs. Lowest discernible signal at 30 MHz: -102 dBm (30 kHz RBW, no LNA), -145 dBm (200 Hz RBW, LNA on). Spur-free dynamic range 70 dB at 30 kHz RBW. Noise figure is with the LNA on.",
        sources: [
            ProfileSource(title: "tinySA wiki, TinySA4 specification", url: "https://tinysa.org/wiki/pmwiki.php?n=TinySA4.Specification",
                          supports: "frequency ranges, ZS407 Ultra mode to 7.3 GHz, RBW filters, frequency accuracy equal to RBW, level accuracy, input limits, points, scan speed, LNA, no reference input"),
            ProfileSource(title: "tinySA wiki, USB interface", url: "https://tinysa.org/wiki/pmwiki.php?n=Main.USBInterface",
                          supports: "scan (450 points on the Ultra), scanraw (unlimited points, binary), hop, rbw, USB serial IDs; no I/Q output"),
            ProfileSource(title: "Elektor tinySA Ultra+ ZS407 listing", url: "https://www.elektor.com/products/tinysa-ultra-zs407-spectrum-analyzer",
                          supports: "ZS407 figures: 100 kHz to 7.3 GHz, 50 us minimum burst, IIP3 and compression"),
        ],
        uncertainValues: [
            "referenceAccuracyPPM: not published. The specification gives frequency accuracy as the RBW instead; 5 ppm is assumed so that the reference term stays honest at high frequency with a narrow RBW. Measure a known carrier to replace it.",
            "levelAccuracyDB above 6 GHz: not specified; +/-5 dB (the 5.3 to 6 GHz figure) assumed.",
            "timestampJitterSeconds: readings are timed per sweep by the host; 50 ms assumed.",
        ],
        dataProducts: [.powerSweep],
        sweepCapability: SweepCapability(
            resolutionBandwidthsHz: [200, 1e3, 3e3, 10e3, 30e3, 100e3, 300e3, 600e3, 850e3],
            maximumPointsPerSweep: 450, unlimitedPoints: true, pointsPerSecondAtWidestRBW: 1_000,
            levelAccuracyDB: [FrequencyPoint(frequencyHz: 0, value: 2), FrequencyPoint(frequencyHz: 5.3e9, value: 5)],
            levelResolutionDB: 0.5, frequencyAccuracy: .resolutionBandwidth, minimumBurstSeconds: 50e-6, maximumInputDBm: 6,
            interface: "USB CDC serial (VID 1781 PID 0A44 from firmware V1.4273; older units 0483:5740). scan returns up to 450 points as text; scanraw returns any number as binary: '{', then per point 'x' and a little-endian uint16, then '}'; dBm = value / 32 - 174 on the Ultra.",
            driverNotes: "A small serial driver: set rbw and attenuation, then loop scanraw over the span and convert. No vendor library is needed."
        )
    )
}
