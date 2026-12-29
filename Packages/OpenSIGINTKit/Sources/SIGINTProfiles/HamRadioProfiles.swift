// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

// Library profiles for amateur transceivers and receivers that deliver I/Q
// to a computer. Figures come from the manufacturers' published
// specifications and I/Q guides, and from independent lab reports (ARRL
// product reviews and Adam Farson AB4OJ's test notes); each profile lists its
// sources. Anything not published is marked in `uncertainValues`. None of
// these radios has a driver yet: see Docs/ham-radio-profiles.md and
// Docs/future-features.md.
//
// Kenwood and Yaesu: no current model was found with an I/Q output, so they
// have no profiles here. Docs/ham-radio-profiles.md explains the options.

extension ReceiverProfile {
    /// Every built-in profile: the RSPduo reference receiver first, then the
    /// other SDRs, the amateur radio library and the spectrum analyzers
    /// (sweeps only: check `providesIQ`).
    public static var builtInLibrary: [ReceiverProfile] {
        var all: [ReceiverProfile] = [.rspduo]
        all += sdrLibrary
        all += hamRadioLibrary
        all += spectrumAnalyzerLibrary
        return all
    }

    /// The amateur radio library, by manufacturer.
    public static var hamRadioLibrary: [ReceiverProfile] {
        var all: [ReceiverProfile] = [icomIC7610, icomIC7760, icomICR8600]
        all += [elecraftKX3, elecraftK3, elecraftK4]
        all += [flex6400, flex6600, flex6700, flex8400, flex8600, flexAuroraAU520]
        return all
    }

    /// A built-in profile by id, or nil.
    public static func builtIn(id: String) -> ReceiverProfile? {
        builtInLibrary.first { $0.id == id }
    }
}

// MARK: - Shared assumptions

extension ReceiverProfile {
    /// Host-timestamp assumptions shared by the USB and network radios here,
    /// the same planning figures as the RSPduo's.
    static let hostTimestampAssumption =
        "timestampSource and timestampJitterSeconds: NTP host clock and 5 ms buffering jitter assumed, as for the RSPduo; measure once a driver exists."

    static let arrlMDSNote = "MDS is the minimum discernible signal, the receiver's noise floor in the stated bandwidth."
}

// MARK: - Icom

extension ReceiverProfile {
    /// Icom IC-7610 HF/50 MHz SDR transceiver, through its USB I/Q output.
    public static let icomIC7610 = ReceiverProfile(
        id: "icom-ic-7610",
        name: "Icom IC-7610 (USB I/Q)",
        manufacturer: "Icom",
        model: "IC-7610",
        frequencyRanges: [FrequencyRange(lowerHz: 30e3, upperHz: 60e6)],
        inputs: [
            ReceiverInput(name: "ANT 1", range: FrequencyRange(lowerHz: 30e3, upperHz: 60e6), impedanceOhms: 50),
            ReceiverInput(name: "ANT 2", range: FrequencyRange(lowerHz: 30e3, upperHz: 60e6), impedanceOhms: 50),
        ],
        operatingModes: [
            OperatingMode(name: "USB I/Q", channels: 1, sampleRates: .discrete([1.92e6]), maxBandwidthHz: 1.66e6),
        ],
        usableBandwidthFraction: 1.66 / 1.92,
        adcBits: 16,
        referenceAccuracyPPM: 0.5,
        supportsExternalReference: true,
        timestampSource: .ntp,
        timestampJitterSeconds: 0.005,
        gainControl: GainControl(hasAGC: true, notes: "Preamp 1, preamp 2 and attenuator steps. Whether AGC acts on the I/Q stream is not documented: use fixed RF gain for measurements."),
        notes: "I/Q comes from the main or the sub receiver (selectable), one stream at a time, at a fixed 1.92 MS/s with 1.66 MHz usable; HDSDR-style software decimates further on the PC. Receive coverage 0.03 to 60 MHz, guaranteed 0.5 to 29.999 and 50 to 54 MHz. Stability under 0.5 ppm from 0 to 50 C; 10 MHz external reference input. MDS (CW 500 Hz, main receiver) about -133 dBm on 14 MHz with preamp off, -140 dBm with preamp 1 and -142 dBm with preamp 2 (AB4OJ). " + arrlMDSNote,
        iqInterfaces: [
            IQInterface(kind: .usbBulk, name: "USB 2 port, I/Q over a USB 3.0 SuperSpeed FIFO bridge",
                        sampleFormat: "16-bit signed little-endian, I then Q (4 bytes per pair), bulk IN endpoint 0x84",
                        control: "CI-V commands on the same USB link",
                        driverNotes: "Needs a USB 3 host, firmware 1.20 or later, and a bulk reader for the FTDI FT60x bridge (FTDI's D3XX library is binary-only), plus CI-V to start the stream and tune. Icom's own package is Windows-only."),
        ],
        sources: [
            ProfileSource(title: "Icom IC-7610 I/Q output reference guide", url: "https://www.manualslib.com/manual/1508860/Icom-Ic-7610.html?page=3",
                          supports: "1.92 MHz sampling, 16-bit, 1.66 MHz bandwidth, main or sub, USB 3.0 to the USB 2 port, firmware 1.20"),
            ProfileSource(title: "Icom IC-7610 I/Q reference guide, I/Q data format", url: "https://www.manualslib.com/manual/1508860/Icom-Ic-7610.html?page=5",
                          supports: "byte order, sample layout and endpoint"),
            ProfileSource(title: "Icom America IC-7610 product page", url: "https://icomamerica.com/lineup/products/IC-7610/",
                          supports: "receive range, 0.5 ppm stability, 10 MHz reference input"),
            ProfileSource(title: "AB4OJ IC-7610 test notes", url: "https://www.qsl.net/ab4oj/icom/ic7610/7610notes.pdf",
                          supports: "16-bit LTC2208 ADC, external reference jack, MDS"),
            ProfileSource(title: "DF7CB blog, I/Q from the IC-7610 USB 3 port with libftd3xx", url: "https://df7cb.de/blog/posts/2023/ic7610ftdi.html",
                          supports: "FTDI SuperSpeed FIFO bridge, int16 I/Q, works outside Windows"),
        ],
        uncertainValues: [hostTimestampAssumption]
    )

    /// Icom IC-7760 HF/50 MHz 200 W transceiver, through its USB I/Q output.
    public static let icomIC7760 = ReceiverProfile(
        id: "icom-ic-7760",
        name: "Icom IC-7760 (USB I/Q)",
        manufacturer: "Icom",
        model: "IC-7760",
        frequencyRanges: [FrequencyRange(lowerHz: 30e3, upperHz: 60e6)],
        inputs: [
            ReceiverInput(name: "ANT 1", range: FrequencyRange(lowerHz: 30e3, upperHz: 60e6), impedanceOhms: 50),
            ReceiverInput(name: "ANT 2", range: FrequencyRange(lowerHz: 30e3, upperHz: 60e6), impedanceOhms: 50),
        ],
        operatingModes: [
            OperatingMode(name: "USB I/Q", channels: 1, sampleRates: .discrete([1.92e6]), maxBandwidthHz: 1.66e6),
        ],
        usableBandwidthFraction: 1.66 / 1.92,
        adcBits: 16,
        referenceAccuracyPPM: 0.5,
        supportsExternalReference: true,
        timestampSource: .ntp,
        timestampJitterSeconds: 0.005,
        gainControl: GainControl(hasAGC: true, notes: "Preamp 1, preamp 2 and attenuator steps. Use fixed RF gain for measurements."),
        notes: "Direct-sampling receiver with I/Q on the rear USB-B port, main or sub selected by CI-V command 29. Receive 0.03 to 60 MHz. Stability under 0.5 ppm from 0 to 50 C; REF IN jack for a 10 MHz reference. ARRL MDS (500 Hz) on 14 MHz: -128 dBm preamp off, -137 dBm preamp 1, -141 dBm preamp 2. " + arrlMDSNote,
        iqInterfaces: [
            IQInterface(kind: .usbBulk, name: "USB-B port (USB 3.0, FTDI D3XX)",
                        sampleFormat: "I/Q on bulk IN endpoint 0x84; layout as the IC-7610 (16-bit signed little-endian, I then Q) assumed",
                        control: "CI-V on bulk endpoints 0x82 (in) and 0x02 (out); command 29 selects main or sub",
                        driverNotes: "Same transport as the IC-7610: a USB 3 FT60x bulk reader plus CI-V. One driver should cover both radios."),
        ],
        sources: [
            ProfileSource(title: "Icom IC-7760 I/Q output reference guide", url: "https://www.manualowl.com/m/Icom/IC-7760/Manual/733721",
                          supports: "USB 3.0, FTDI D3XX driver, endpoints, command 29 main/sub"),
            ProfileSource(title: "Icom IC-7760 I/Q-ExtIO setting guide", url: "https://www.manualslib.com/manual/3666735/Icom-Ic-7760.html?page=11",
                          supports: "1.92 MHz sampling rate with 1.66 MHz I/Q range"),
            ProfileSource(title: "RigPix IC-7760 specifications", url: "https://rigpix.com/icom/ic7760.htm",
                          supports: "receive range, 0.5 ppm stability, direct sampling with 12 kHz IF"),
            ProfileSource(title: "ARRL product review, IC-7760 (QST, April 2026)", url: "https://www.arrl.org/files/file/ProductReviewsForDeb/2026/pr042026.pdf",
                          supports: "I/Q output on USB-B, REF IN 10 MHz, MDS"),
        ],
        uncertainValues: [
            "operatingModes: only the 1.92 MS/s setting was found in the guide excerpts read; check the full I/Q reference guide for other rates.",
            "adcBits and sample layout: assumed the same as the IC-7610 (16-bit); not confirmed for the IC-7760.",
            hostTimestampAssumption,
        ]
    )

    /// Icom IC-R8600 wideband communications receiver, through its I/Q OUT port.
    public static let icomICR8600 = ReceiverProfile(
        id: "icom-ic-r8600",
        name: "Icom IC-R8600 (USB I/Q)",
        manufacturer: "Icom",
        model: "IC-R8600",
        frequencyRanges: [
            FrequencyRange(lowerHz: 10e3, upperHz: 821.999999e6),
            FrequencyRange(lowerHz: 851e6, upperHz: 866.999999e6),
            FrequencyRange(lowerHz: 896e6, upperHz: 3e9),
        ],
        inputs: [
            ReceiverInput(name: "ANT 1", range: FrequencyRange(lowerHz: 10e3, upperHz: 3e9), impedanceOhms: 50, notes: "N connector"),
            ReceiverInput(name: "ANT 2", range: FrequencyRange(lowerHz: 10e3, upperHz: 30e6), impedanceOhms: 50, notes: "SO-239 connector"),
            ReceiverInput(name: "ANT 3", range: FrequencyRange(lowerHz: 10e3, upperHz: 30e6), notes: "RCA connector"),
        ],
        operatingModes: [
            OperatingMode(name: "I/Q 16-bit", channels: 1,
                          sampleRates: .discrete([5.12e6, 3.84e6, 1.92e6, 0.96e6, 0.48e6, 0.24e6]), maxBandwidthHz: 4.48e6),
            OperatingMode(name: "I/Q 24-bit", channels: 1,
                          sampleRates: .discrete([3.84e6, 1.92e6, 0.96e6, 0.48e6, 0.24e6]), maxBandwidthHz: 3.31e6),
        ],
        usableBandwidthFraction: 0.846,
        adcBits: 14,
        referenceAccuracyPPM: 0.5,
        supportsExternalReference: true,
        timestampSource: .ntp,
        timestampJitterSeconds: 0.005,
        gainControl: GainControl(hasAGC: false, notes: "AGC is off and the mode fixed while I/Q is streaming; preamp and attenuator still apply."),
        notes: "USA version coverage shown (the cellular bands are blocked); the export version covers 0.01 to 3000 MHz. Guaranteed from 0.1 MHz. 14-bit ADC at 122.88 MHz: direct sampling below 30 MHz, superheterodyne above. Stability under 0.5 ppm at 25 C after warm-up. REF I/O jack takes or gives 10 MHz. Usable I/Q bandwidth is about 85% of the sample rate (4.48 MHz at 5.12 MS/s, 1.63 MHz at 1.92 MS/s). Also has a 10.7 MHz IF output and a 12 kHz IF on USB audio. A DC spur sits at the center frequency.",
        iqInterfaces: [
            IQInterface(kind: .usbBulk, name: "I/Q OUT (USB B, USB 2.0 high speed or USB 3.0 host)",
                        sampleFormat: "16-bit signed I and Q at any rate, or 24-bit at 3.84 MS/s and below; I then Q",
                        control: "CI-V and I/Q control commands on the same USB link",
                        driverNotes: "Uses the generic WinUSB class on Windows, so a libusb bulk reader on macOS is likely enough. Needs firmware 1.30 or later."),
        ],
        sources: [
            ProfileSource(title: "Icom IC-R8600 I/Q reference guide", url: "https://www.manualslib.com/manual/1450449/Icom-Ic-R8600.html?page=3",
                          supports: "sample rates, bit depths, bandwidths, firmware 1.30"),
            ProfileSource(title: "SDR-Radio.com, Icom R8600", url: "https://sdr-radio.com/icom-r8600",
                          supports: "rate table, WinUSB driver, AGC off in I/Q mode, DC spur"),
            ProfileSource(title: "Icom America IC-R8600 product page", url: "https://icomamerica.com/lineup/products/IC-R8600/",
                          supports: "coverage, 0.5 ppm stability, 14-bit 122.88 MHz ADC"),
            ProfileSource(title: "Icom IC-R8600 instruction manual, rear panel", url: "https://www.manualslib.com/manual/1254902/Icom-Ic-R8600.html?page=12",
                          supports: "antenna inputs, REF I/O 10 MHz, 10.7 MHz IF out"),
        ],
        uncertainValues: [
            "adcBits: 14 is the ADC; the decimated 24-bit stream can carry more dynamic range than 14 bits, so 14 is conservative until measured.",
            "referenceAccuracyPPM: Icom states 0.5 ppm at 25 C only; no figure over temperature.",
            hostTimestampAssumption,
        ]
    )
}

// MARK: - Elecraft

extension ReceiverProfile {
    /// Elecraft KX3 portable transceiver, through its analog RX I/Q jack and
    /// a computer sound card.
    public static let elecraftKX3 = ReceiverProfile(
        id: "elecraft-kx3",
        name: "Elecraft KX3 (RX I/Q to sound card)",
        manufacturer: "Elecraft",
        model: "KX3",
        frequencyRanges: [
            FrequencyRange(lowerHz: 0.31e6, upperHz: 32e6),
            FrequencyRange(lowerHz: 50e6, upperHz: 54e6),
        ],
        inputs: [ReceiverInput(name: "ANT", range: FrequencyRange(lowerHz: 0.31e6, upperHz: 54e6), impedanceOhms: 50)],
        operatingModes: [
            OperatingMode(name: "RX I/Q sound card", channels: 1, sampleRates: .discrete([48e3, 96e3, 192e3])),
        ],
        usableBandwidthFraction: 0.9,
        adcBits: 16,
        referenceAccuracyPPM: 5,
        supportsExternalReference: false,
        timestampSource: .ntp,
        timestampJitterSeconds: 0.02,
        gainControl: GainControl(hasAGC: false, notes: "RX I/Q is taken from the receive mixer, ahead of the DSP and its AGC. Preamp and attenuator change the level."),
        notes: "Quadrature sampling mixer with analog I/Q on a 2.5 mm stereo jack (MENU: RX I/Q ON). The sound card sets the sample rate: about +/-24, +/-48 or +/-96 kHz around the dial frequency at 48, 96 or 192 kHz. Elecraft gives the response roll-off as about 2.5 dB at +/-24 kHz, 4 dB at +/-48 kHz and 7 dB at +/-96 kHz, so wide captures need an amplitude correction. Coverage 1.5 to 32 MHz, 0.31 to 1.5 MHz with reduced sensitivity, plus 6 m; the optional KX3-2M module adds 2 m. The reference can be calibrated to better than 1 ppm, but is not temperature compensated.",
        iqInterfaces: [
            IQInterface(kind: .soundCardAnalog, name: "RX I/Q (2.5 mm stereo jack)",
                        sampleFormat: "Analog I and Q on the two stereo channels, digitized by the host's sound card input (line in, not a mono mic input)",
                        control: "CAT commands over the KXUSB serial cable for the dial frequency",
                        driverNotes: "Core Audio stereo capture, I/Q gain and phase balance correction, the roll-off correction above, and CAT to read the center frequency."),
        ],
        sources: [
            ProfileSource(title: "Elecraft KX3 owner's manual rev C5", url: "https://ftp.elecraft.com/KX3/Manuals%20Downloads/E740163%20KX3%20Owner%27s%20man%20Rev%20C5.pdf",
                          supports: "RX I/Q jack, menu, sample rates and spans, roll-off, reference calibration to 1 ppm"),
            ProfileSource(title: "Elecraft KX3 data sheet rev E1", url: "https://cdn.shopify.com/s/files/1/2029/4979/files/KX3_Data_Sheet_rev_E1.pdf",
                          supports: "coverage, RX I/Q outputs for a PC sound card, quadrature switching mixer"),
            ProfileSource(title: "Elecraft KX3 product page", url: "https://elecraft.com/products/kx3-transceiver-kit",
                          supports: "coverage, uncompensated reference, 2 m module"),
        ],
        uncertainValues: [
            "referenceAccuracyPPM: no published stability figure. 5 ppm assumed for an uncompensated crystal calibrated to 1 ppm; replace it with a WWV calibration.",
            "adcBits and usableBandwidthFraction: set by the user's sound card, not the KX3. 16 bits and 90% assumed.",
            "frequencyRanges: 6 m taken as 50 to 54 MHz.",
            "timestampJitterSeconds: 20 ms assumed for sound card buffering.",
        ]
    )

    /// Elecraft K3 and K3S, through the IF output of the KXV3/KXV3B module
    /// and an external I/Q digitizer.
    public static let elecraftK3 = ReceiverProfile(
        id: "elecraft-k3-if-out",
        name: "Elecraft K3 / K3S (IF output)",
        manufacturer: "Elecraft",
        model: "K3, K3S",
        frequencyRanges: [
            FrequencyRange(lowerHz: 0.1e6, upperHz: 30e6),
            FrequencyRange(lowerHz: 44e6, upperHz: 54e6),
        ],
        inputs: [
            ReceiverInput(name: "ANT 1", range: FrequencyRange(lowerHz: 0.1e6, upperHz: 54e6), impedanceOhms: 50),
            ReceiverInput(name: "ANT 2", range: FrequencyRange(lowerHz: 0.1e6, upperHz: 54e6), impedanceOhms: 50),
            ReceiverInput(name: "RX ANT IN", range: FrequencyRange(lowerHz: 0.1e6, upperHz: 54e6), notes: "Receive-only input"),
        ],
        operatingModes: [
            OperatingMode(name: "IF out to sound card I/Q digitizer", channels: 1, sampleRates: .discrete([48e3, 96e3, 192e3])),
        ],
        usableBandwidthFraction: 0.9,
        adcBits: 16,
        referenceAccuracyPPM: 5,
        supportsExternalReference: true,
        timestampSource: .ntp,
        timestampJitterSeconds: 0.02,
        gainControl: GainControl(hasAGC: false, notes: "The IF output is buffered from the first IF, ahead of the DSP AGC. Preamp and attenuator change its level."),
        notes: "There is no I/Q from the radio itself: the KXV3 (K3) or KXV3B module gives a buffered IF output on a BNC jack, centered on the first IF near 8.215 MHz, made for the P3 panadapter. A downconverting sound card I/Q board (such as an LP-PAN) or an SDR turns it into I/Q. Standard TCXO 5 ppm from 0 to 50 C; the optional TCXO is 1 ppm (0.5 ppm typical). The K3EXREF option locks to a 10 MHz reference on the REF IN jack. Coverage 0.1 to 30 MHz and 44 to 54 MHz; full general coverage below 1.7 MHz needs the KBPF3A option. MDS (500 Hz) -133 dBm on HF, -138 dBm with preamp 1 and -145 dBm with preamp 2 on 12, 10 and 6 m.",
        iqInterfaces: [
            IQInterface(kind: .ifOutput, name: "IF OUT (BNC on the KXV3/KXV3B module)",
                        sampleFormat: "Analog IF near 8.215 MHz; the digitizer decides the I/Q format",
                        control: "CAT over the serial port for the dial frequency; the I/Q center is the dial frequency",
                        driverNotes: "With a sound card I/Q board, the same Core Audio path as the KX3. With an SDR such as the RSPduo on the IF, use the SDR's driver and sample rates, map IF offset to RF with CAT, and add the K3 and SDR reference errors together."),
        ],
        sources: [
            ProfileSource(title: "Elecraft K3S owner's manual rev A1", url: "https://ftp.elecraft.com/K3S/Manuals%20Downloads/K3S%20Owner's%20man%20A1.pdf",
                          supports: "coverage, TCXO stability, K3EXREF, IF OUT on the KXV3B, MDS"),
            ProfileSource(title: "Elecraft, K3S 8.215 MHz first IF crystal filter response curves", url: "https://elecraft.com/pages/k3s-8-215-mhz-first-if-crystal-filter-response-curves",
                          supports: "8.215 MHz first IF"),
            ProfileSource(title: "Elecraft K3S product page", url: "https://www.elecraft.com/products/k3s-transceiver",
                          supports: "KXV3B buffered IF output for the P3 panadapter, K3EXREF"),
            ProfileSource(title: "ARRL QST review, Elecraft K3S", url: "https://cdn.shopify.com/s/files/1/2029/4979/files/K3S_QST_Review_-_RMDR_updated.pdf",
                          supports: "rear-panel IF out and REF IN, measured MDS"),
        ],
        uncertainValues: [
            "IF output frequency: taken as the 8.215 MHz first IF. The exact center, its level, its bandwidth and whether the spectrum is inverted were not found in the documents read.",
            "operatingModes, adcBits and usableBandwidthFraction: set by the external digitizer. A 48/96/192 kHz sound card with 16 bits and 90% is assumed.",
            "supportsExternalReference: only with the optional K3EXREF module.",
            "timestampJitterSeconds: 20 ms assumed for sound card buffering.",
        ]
    )

    /// Elecraft K4, K4D and K4HD direct-sampling transceivers, through the
    /// announced Ethernet I/Q stream.
    public static let elecraftK4 = ReceiverProfile(
        id: "elecraft-k4",
        name: "Elecraft K4 / K4D / K4HD (Ethernet I/Q)",
        manufacturer: "Elecraft",
        model: "K4, K4D, K4HD",
        frequencyRanges: [FrequencyRange(lowerHz: 100e3, upperHz: 54e6)],
        inputs: [
            ReceiverInput(name: "ANT 1", range: FrequencyRange(lowerHz: 100e3, upperHz: 54e6), impedanceOhms: 50),
            ReceiverInput(name: "ANT 2", range: FrequencyRange(lowerHz: 100e3, upperHz: 54e6), impedanceOhms: 50),
            ReceiverInput(name: "ANT 3", range: FrequencyRange(lowerHz: 100e3, upperHz: 54e6), impedanceOhms: 50),
        ],
        operatingModes: [
            OperatingMode(name: "Ethernet I/Q (pending)", channels: 1, sampleRates: .range(minimum: 6e3, maximum: 368e3)),
        ],
        usableBandwidthFraction: 0.9,
        adcBits: 16,
        referenceAccuracyPPM: 0.1,
        supportsExternalReference: true,
        timestampSource: .ntp,
        timestampJitterSeconds: 0.005,
        gainControl: GainControl(hasAGC: true, notes: "Preamp and attenuator steps. Use fixed RF gain for measurements."),
        notes: "Direct sampling with a 16-bit ADC at about 122 MHz. Receive 100 kHz to 54 MHz. TCXO 0.1 ppm typical; the internal oscillator locks to a 10 MHz reference when one is connected. The K4D adds a second ADC for diversity; the K4HD adds a superhet module with an 8 MHz IF ahead of the ADC. Elecraft lists I/Q over Ethernet, but the programmer's reference (rev D5) still marks raw I/Q streaming as pending and offers the protocol on request. The USB-B jack is a sound card (audio, not I/Q).",
        iqInterfaces: [
            IQInterface(kind: .network, name: "Ethernet raw I/Q stream",
                        sampleFormat: "Not published",
                        control: "K4 text commands over TCP; FI$ sets the center frequency for panadapter and I/Q streaming",
                        driverStatus: .awaitingDocumentation,
                        driverNotes: "Each stream is a separate network port. Port numbers, rates and packet format are available from Elecraft on request; a K4D or K4HD may give two streams from different bands."),
        ],
        sources: [
            ProfileSource(title: "Elecraft K4 product page", url: "https://elecraft.com/products/k4-transceiver",
                          supports: "coverage, 16-bit ADC, 0.1 ppm typical TCXO, I/Q over Ethernet, K4D and K4HD"),
            ProfileSource(title: "Elecraft K4 operating manual rev D14", url: "https://ftp.elecraft.com/K4/Manuals%20Downloads/K4%20Built-In%20Operating%20Manual,%20rev%20D14.pdf",
                          supports: "coverage, 10 MHz reference lock, USB sound card"),
            ProfileSource(title: "Elecraft K4 programmer's reference rev D5", url: "https://ftp.elecraft.com/K4/Manuals%20Downloads/K4ProgrammersReferencerev.D5.html",
                          supports: "raw I/Q pending, FI$, panadapter span 6 to 368 kHz, network audio formats"),
            ProfileSource(title: "Elecraft mailing list, Wayne Burdick N6KR on K4 I/Q streams", url: "https://www.mail-archive.com/elecraft%40mailman.qth.net/msg231508.html",
                          supports: "I/Q stream planned; two streams possible on K4D/K4HD"),
        ],
        uncertainValues: [
            "operatingModes: Elecraft has not published the I/Q sample rate; the 6 to 368 kHz range is the panadapter span setting, used as a placeholder.",
            "referenceAccuracyPPM: 0.1 ppm is a typical figure, not a guaranteed bound.",
            "usableBandwidthFraction: 90% assumed.",
            hostTimestampAssumption,
        ]
    )
}

// MARK: - FlexRadio

extension ReceiverProfile {
    static let flexDAXIQRates: [Double] = [24e3, 48e3, 96e3, 192e3]

    static func flexDAXInterface() -> IQInterface {
        IQInterface(kind: .network, name: "DAX IQ (VITA-49 over UDP)",
                    sampleFormat: "VITA-49 packets from UDP port 4991; I/Q believed to be 32-bit float pairs (confirm against a capture)",
                    control: "SmartSDR TCP API on port 4992: 'stream create type=dax_iq daxiq_channel=N' and 'dax iq set N pan=<id> rate=24|48|96|192'; radios announce themselves by UDP discovery",
                    driverNotes: "A DAX IQ channel follows one panadapter and is centered on it. A driver needs discovery, the TCP command API, a VITA-49 parser, and the panadapter center to place the I/Q in frequency.")
    }

    static let flexSources: [ProfileSource] = [
        ProfileSource(title: "FlexRadio SmartSDR API docs (GitHub wiki): Ethernet API, stream and dax commands", url: "https://github.com/flexradio/smartsdr-api-docs/wiki",
                      supports: "VITA-49 on UDP 4991, TCP command port 4992, discovery, DAX IQ rates 24/48/96/192 kHz"),
        ProfileSource(title: "FlexRadio Community, format of DAX IQ data", url: "https://community.flexradio.com/discussion/8014641/what-is-format-of-daxiq-data",
                      supports: "DAX IQ is VITA-49 on UDP port 4991"),
    ]

    static let flexUncertain: [String] = [
        "usableBandwidthFraction: 90% of the DAX IQ rate assumed; FlexRadio does not publish the DAX IQ filter edge.",
        "DAX IQ sample format: 32-bit float is believed but not confirmed from a published document.",
        "timestampSource: VITA-49 packets carry the radio's own timestamps, which may beat host timestamps once a driver reads them. " + hostTimestampAssumption,
    ]

    static func flexProfile(
        id: String, model: String, adcRate: Double, spectralCaptureUnits: Int, daxIQChannels: Int,
        ranges: [FrequencyRange], referencePPM: Double, externalReference: Bool,
        notes: String, sources: [ProfileSource], uncertain: [String]
    ) -> ReceiverProfile {
        let hf = FrequencyRange(lowerHz: ranges[0].lowerHz, upperHz: ranges[0].upperHz)
        var inputs: [ReceiverInput] = [
            ReceiverInput(name: "ANT 1", range: hf, impedanceOhms: 50),
            ReceiverInput(name: "ANT 2", range: hf, impedanceOhms: 50),
            ReceiverInput(name: "RX A", range: hf, impedanceOhms: 50, notes: "Receive-only input to spectral capture unit A"),
        ]
        if spectralCaptureUnits > 1 {
            inputs.append(ReceiverInput(name: "RX B", range: hf, impedanceOhms: 50, notes: "Receive-only input to spectral capture unit B"))
        }
        let adcText = String(format: "16-bit ADC at %.2f MS/s, direct sampling", adcRate / 1e6)
        var profileSources = sources
        profileSources += flexSources
        var profileUncertain = uncertain
        profileUncertain += flexUncertain
        return ReceiverProfile(
            id: id, name: "FlexRadio \(model) (DAX IQ)", manufacturer: "FlexRadio", model: model,
            frequencyRanges: ranges,
            inputs: inputs,
            operatingModes: [
                OperatingMode(name: "DAX IQ", channels: daxIQChannels, sampleRates: .discrete(flexDAXIQRates)),
            ],
            usableBandwidthFraction: 0.9,
            adcBits: 16,
            referenceAccuracyPPM: referencePPM,
            supportsExternalReference: externalReference,
            timestampSource: .ntp,
            timestampJitterSeconds: 0.005,
            gainControl: GainControl(hasAGC: false, notes: "Preamp and attenuator per spectral capture unit; DAX IQ is taken ahead of the slice receivers' AGC."),
            coherentChannels: spectralCaptureUnits,
            notes: adcText + ". " + notes,
            iqInterfaces: [flexDAXInterface()],
            sources: profileSources,
            uncertainValues: profileUncertain
        )
    }

    static let flexGPSDONote = "The optional GPS-disciplined oscillator gives about 5e-12 over 24 hours when locked (about 2e-8 in holdover); enter it as a calibration when fitted."

    /// FlexRadio FLEX-6400 and FLEX-6400M.
    public static let flex6400 = flexProfile(
        id: "flexradio-flex-6400", model: "FLEX-6400", adcRate: 122.88e6, spectralCaptureUnits: 1, daxIQChannels: 2,
        ranges: [FrequencyRange(lowerHz: 30e3, upperHz: 54e6)], referencePPM: 0.5, externalReference: true,
        notes: "One spectral capture unit, two receivers and up to two panadapters. Receive 30 kHz to 54 MHz. 0.5 ppm TCXO; 10 MHz REF IN; optional GPSDO. " + flexGPSDONote + " ARRL MDS (400 Hz) on 14 MHz for the FLEX-6400M: -114 dBm preamp 0, -129 dBm +16 dB, -138 dBm +32 dB.",
        sources: [
            ProfileSource(title: "FLEX-6400 and FLEX-6600 hardware reference manual", url: "https://www.flexradio.com/wp-content/uploads/assets/FLEX-6400-and-FLEX-6600-Hardware-Reference-Manual.pdf",
                          supports: "ADC rate, TCXO, GPSDO, REF IN, coverage, inputs"),
            ProfileSource(title: "FlexRadio FLEX-6400/6600 model comparison", url: "https://www.flexradio.com/6400-6600-model-comparison/",
                          supports: "spectral capture units, receivers, panadapters"),
            ProfileSource(title: "ARRL product review, FLEX-6400M (QST, February 2019)", url: "https://www.arrl.org/files/file/ProductReviewsForDeb/2019/PR0219.pdf",
                          supports: "MDS"),
        ],
        uncertain: ["operatingModes: two DAX IQ channels assumed (one per panadapter); not stated in the documents read."]
    )

    /// FlexRadio FLEX-6600 and FLEX-6600M.
    public static let flex6600 = flexProfile(
        id: "flexradio-flex-6600", model: "FLEX-6600", adcRate: 245.76e6, spectralCaptureUnits: 2, daxIQChannels: 4,
        ranges: [FrequencyRange(lowerHz: 30e3, upperHz: 54e6)], referencePPM: 0.5, externalReference: true,
        notes: "Two spectral capture units, four receivers and up to four panadapters. Receive 30 kHz to 54 MHz. 0.5 ppm TCXO; 10 MHz REF IN; optional GPSDO. " + flexGPSDONote,
        sources: [
            ProfileSource(title: "FLEX-6400 and FLEX-6600 hardware reference manual", url: "https://www.flexradio.com/wp-content/uploads/assets/FLEX-6400-and-FLEX-6600-Hardware-Reference-Manual.pdf",
                          supports: "ADC rate, TCXO, GPSDO, REF IN, coverage, inputs"),
            ProfileSource(title: "FlexRadio FLEX-6400/6600 model comparison", url: "https://www.flexradio.com/6400-6600-model-comparison/",
                          supports: "spectral capture units, receivers, panadapters"),
        ],
        uncertain: [
            "operatingModes: four DAX IQ channels assumed (one per panadapter); not stated in the documents read.",
            "coherentChannels: the two capture units share one clock; treated as two coherent channels.",
        ]
    )

    /// FlexRadio FLEX-6700 (discontinued; still common).
    public static let flex6700 = flexProfile(
        id: "flexradio-flex-6700", model: "FLEX-6700", adcRate: 245.76e6, spectralCaptureUnits: 2, daxIQChannels: 4,
        ranges: [FrequencyRange(lowerHz: 30e3, upperHz: 72e6), FrequencyRange(lowerHz: 135e6, upperHz: 165e6)],
        referencePPM: 0.02, externalReference: false,
        notes: "Two spectral capture units, eight slice receivers and up to eight panadapters of up to 14 MHz. Receive 30 kHz to 72 MHz and 135 to 165 MHz. 0.02 ppm OCXO 10 MHz reference; 983.04 MHz master clock. Four DAX IQ channels of 24 to 192 kHz.",
        sources: [
            ProfileSource(title: "FlexRadio FLEX-6700 brochure (2020-11)", url: "https://www.flexradio.com/wp-content/uploads/assets/FLEX-6700_Brochure-202011.pdf",
                          supports: "ADC, coverage, OCXO, capture units, slices, panadapters, DAX IQ channels"),
        ],
        uncertain: [
            "supportsExternalReference: the brochure read does not mention a 10 MHz input, so none is assumed.",
            "coherentChannels: the two capture units share one clock; treated as two coherent channels.",
        ]
    )

    /// FlexRadio FLEX-8400 and FLEX-8400M.
    public static let flex8400 = flexProfile(
        id: "flexradio-flex-8400", model: "FLEX-8400", adcRate: 122.88e6, spectralCaptureUnits: 1, daxIQChannels: 2,
        ranges: [FrequencyRange(lowerHz: 30e3, upperHz: 54e6)], referencePPM: 0.5, externalReference: true,
        notes: "Two receivers. Receive 30 kHz to 54 MHz. 0.5 ppm TCXO (0 to 50 C); 10 MHz reference input; optional GPSDO, about 5e-12 over 24 hours. Two DAX and two DAX IQ channels.",
        sources: [
            ProfileSource(title: "FlexRadio FLEX-8400 product page", url: "https://www.flexradio.com/products/flex-8400-signature-series-sdr-transceiver/",
                          supports: "coverage, ADC, TCXO, GPSDO, reference input, receivers, DAX IQ channels"),
        ],
        uncertain: ["coherentChannels: one spectral capture unit assumed (two receivers from one ADC)."]
    )

    /// FlexRadio FLEX-8600 and FLEX-8600M.
    public static let flex8600 = flexProfile(
        id: "flexradio-flex-8600", model: "FLEX-8600", adcRate: 245.76e6, spectralCaptureUnits: 2, daxIQChannels: 4,
        ranges: [FrequencyRange(lowerHz: 30e3, upperHz: 54e6)], referencePPM: 0.5, externalReference: true,
        notes: "Four receivers and up to four 14 MHz panadapters. Receive 30 kHz to 54 MHz. 0.5 ppm TCXO (0 to 50 C); 10 MHz reference input; built-in GNSS receiver and optional GPSDO, about 5e-12 over 24 hours. Four DAX and four DAX IQ channels.",
        sources: [
            ProfileSource(title: "FlexRadio FLEX-8600 product page", url: "https://www.flexradio.com/products/flex-8600-signature-series-sdr-transceiver/",
                          supports: "coverage, ADC, TCXO, GPSDO, reference input, receivers, panadapters, DAX IQ channels"),
        ],
        uncertain: ["coherentChannels: two spectral capture units sharing one clock assumed, as in the FLEX-6600."]
    )

    /// FlexRadio Aurora AU-520 and AU-520M (500 W, two capture units).
    public static let flexAuroraAU520 = flexProfile(
        id: "flexradio-aurora-au-520", model: "Aurora AU-520", adcRate: 245.76e6, spectralCaptureUnits: 2, daxIQChannels: 4,
        ranges: [FrequencyRange(lowerHz: 30e3, upperHz: 54e6)], referencePPM: 0.5, externalReference: true,
        notes: "Two spectral capture units, four slice receivers, up to four panadapters from 5 kHz to 14 MHz wide. Receive 30 kHz to 54 MHz. 0.5 ppm TCXO, 0.001 ppm when GNSS disciplined (0 to 50 C); 10 MHz reference input; optional GPSDO. Four DAX and four DAX IQ channels. The AU-510 is not profiled: its page gives no figures.",
        sources: [
            ProfileSource(title: "FlexRadio Aurora AU-520 product page", url: "https://www.flexradio.com/products/aurora-au-520-signature-series/",
                          supports: "coverage, ADC, stability, GPSDO, reference input, capture units, slices, panadapters, DAX IQ channels"),
        ],
        uncertain: []
    )
}
