// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Radars between 2 and 6 GHz, as a HackRF One at 20 MS/s would hear them,
/// for scoring the radar work before it goes on the air.
///
/// Each builder gives the emitters of one radar class from published
/// parameters; Docs/radar-test-scenes.md lists the source of every figure
/// and marks the ones that are assumptions. They are typical of the class,
/// not copies of any one site's settings. Frequencies are inside each
/// radar's US allocation, but placed close together so that several fit in
/// one 20 MHz capture.
///
/// Every builder takes the time of a main-beam peak, so that a short
/// scene (a tenth of a second) can still hold a whole beam pass: scans
/// take seconds, and 20 MS/s fills memory fast.
public enum MicrowaveRadars {
    /// The sample rate of every scene here: the HackRF One's highest.
    public static let sampleRate = 20e6
    /// Noise in these scenes: about one ADC step of an 8-bit receiver, so
    /// that quantization doesn't swamp it.
    public static let noisePowerDBFS = -40.0

    // MARK: Airport surveillance radar (ASR-9 class)

    /// ASR-9 class airport surveillance radar: 1 us pulses, block-staggered
    /// CPIs of 10 pulses at the high PRF and 8 at the low PRF (PRFs in the
    /// ratio 9:7, about 1 kHz on average), 12.5 rpm (4.8 s), 1.4 degree
    /// azimuth beam. With `diversityOffsetHz` a second carrier sends the
    /// same pulse train `diversityDelay` later (3 us by default, an
    /// assumption), as in frequency-diversity operation.
    ///
    /// The real radar also sends fill pulses so that CPI pairs start on 256
    /// fixed azimuths per rotation; those are left out, so the pattern is
    /// a plain two-dwell switch.
    public static func asr(id: String = "asr", offsetHz: Double, diversityOffsetHz: Double? = nil, diversityDelay: Double = 3e-6,
                           level: SignalLevel = .snr(25), beamPeakTime: Double) -> [EmitterSpec] {
        let highPRI = 0.9e-3
        let pri = PRIPattern.dwellSwitch(dwells: [
            PRIDwell(pri: highPRI, pulseCount: 10),
            PRIDwell(pri: highPRI * 9 / 7, pulseCount: 8),
        ])
        let period = 60 / 12.5
        let scan = ScanSpec.circular(period: period, illuminationTime: 1.4 / 360 * period,
                                     sidelobeLevelDB: -25, firstPeakTime: beamPeakTime)
        func emitter(_ suffix: String, _ offset: Double, _ delay: Double) -> EmitterSpec {
            .pulsed(PulsedSpec(
                id: id + suffix, label: "ASR-9 class airport surveillance radar" + (suffix.isEmpty ? "" : ", diversity carrier"),
                offsetHz: offset, level: level, pulseWidth: 1.0e-6, riseTime: 0.1e-6, fallTime: 0.1e-6,
                pri: pri, firstPulseTime: highPRI / 2 + delay, scan: scan
            ))
        }
        var result = [emitter("", offsetHz, 0)]
        if let diversityOffsetHz { result.append(emitter("-b", diversityOffsetHz, diversityDelay)) }
        return result
    }

    // MARK: NEXRAD (WSR-88D)

    /// The elevation angles of NEXRAD volume coverage patterns 12 and 212,
    /// in degrees.
    public static let vcp212Elevations: [Double] = [0.5, 0.9, 1.3, 1.8, 2.4, 3.1, 4.0, 5.1, 6.4, 8.0, 10.0, 12.5, 15.6, 19.5]

    /// A NEXRAD (WSR-88D) radar running a VCP 212-like volume: short
    /// 1.57 us pulses throughout; the three lowest elevations are split
    /// cuts, a surveillance rotation at a low PRF (322 Hz) followed by a
    /// Doppler rotation at a high PRF (1014 Hz); the eleven higher cuts are
    /// one Doppler rotation each. Rotations take 20 s (surveillance), 16 s
    /// (Doppler, split cuts) and 15.4 s (higher cuts), so one volume takes
    /// about 4.6 minutes. 0.925 degree beam.
    ///
    /// The received main-beam level falls as the beam climbs away from a
    /// receiver on the horizon: -12 (de / 0.925)^2 dB for an elevation de
    /// above the lowest cut, floored at -30 dB falling to -35 dB at 19.5
    /// degrees (an illustrative elevation sidelobe level, not a published
    /// one).
    ///
    /// `firstPeakTime` is when the main beam first passes the receiver, in
    /// the first surveillance rotation. A time within the first 20 s puts
    /// the start of the volume at 0; a later one starts the volume later.
    public static func nexrad(id: String = "nexrad", offsetHz: Double, level: SignalLevel = .snr(30),
                              firstPeakTime: Double) -> EmitterSpec {
        let (cuts, pri) = nexradVolume()
        let first = cuts[0].rotationPeriod
        let bearing = min(max(firstPeakTime / first, 0), 0.999)
        let start = firstPeakTime - bearing * first
        return .pulsed(PulsedSpec(
            id: id, label: "NEXRAD weather radar (WSR-88D), VCP 212-like volume scan", offsetHz: offsetHz, level: level,
            pulseWidth: 1.57e-6, riseTime: 0.1e-6, fallTime: 0.1e-6, pri: pri,
            firstPulseTime: start + 1e-6,
            scan: .elevationCuts(cuts: cuts, beamwidthDegrees: 0.925, sidelobeLevelDB: -28,
                                 bearingFraction: bearing, volumeStartTime: start, volumeGap: 0)
        ))
    }

    /// The cuts and the matching dwell-and-switch PRI pattern of the
    /// NEXRAD volume. Each cut's rotation period is rounded to a whole
    /// number of PRIs, so the PRI changes exactly at the cut boundaries.
    public static func nexradVolume() -> (cuts: [ElevationCut], pri: PRIPattern) {
        let surveillancePRI = 1 / 322.0, dopplerPRI = 1 / 1014.0
        var cuts: [ElevationCut] = []
        var dwells: [PRIDwell] = []
        func level(_ elevation: Double) -> Double {
            let rise = elevation - vcp212Elevations[0]
            return max(-12 * (rise / 0.925) * (rise / 0.925), -30 - 5 * rise / 19)
        }
        func add(_ elevation: Double, _ seconds: Double, _ pri: Double, _ kind: String) {
            let pulses = Int((seconds / pri).rounded())
            dwells.append(PRIDwell(pri: pri, pulseCount: pulses))
            cuts.append(ElevationCut(rotationPeriod: Double(pulses) * pri, levelDB: level(elevation),
                                     label: String(format: "%.1f deg, %@", elevation, kind)))
        }
        for (i, elevation) in vcp212Elevations.enumerated() {
            if i < 3 {
                add(elevation, 20, surveillancePRI, "surveillance")
                add(elevation, 16, dopplerPRI, "Doppler")
            } else {
                add(elevation, 15.4, dopplerPRI, "Doppler")
            }
        }
        return (cuts, .dwellSwitch(dwells: dwells))
    }

    // MARK: S-band marine radar

    /// An S-band (2.9 to 3.1 GHz) magnetron marine radar, 24 rpm (2.5 s),
    /// 2 degree beam. By default on its shortest range scale: 50 ns pulses
    /// at 3 kHz. At 20 MS/s that pulse is one sample long, so a
    /// measurement can only bound its width. `MarineRange.medium` is a
    /// medium range scale, 0.3 us at 1.5 kHz (inside the published range;
    /// the pairing is an assumption).
    public static func marineS(id: String = "marine", offsetHz: Double, range: MarineRange = .short,
                               level: SignalLevel = .snr(30), beamPeakTime: Double) -> EmitterSpec {
        let period = 60 / 24.0
        return .pulsed(PulsedSpec(
            id: id, label: "S-band marine radar, \(range.rawValue) pulse", offsetHz: offsetHz, level: level,
            pulseWidth: range.pulseWidth, pri: .constant(pri: range.pri),
            scan: .circular(period: period, illuminationTime: 2.0 / 360 * period, sidelobeLevelDB: -25, firstPeakTime: beamPeakTime)
        ))
    }

    /// Marine radar range scales: pulse width and PRI.
    public enum MarineRange: String, Sendable {
        case short, medium

        public var pulseWidth: Double { self == .short ? 50e-9 : 0.3e-6 }
        public var pri: Double { self == .short ? 1 / 3000.0 : 1 / 1500.0 }
    }

    // MARK: C-band weather radars

    /// TDWR (Terminal Doppler Weather Radar, 5.60 to 5.65 GHz): 1.1 us
    /// pulses at 2,000 pulses per second, 0.5 degree beam. The rotation
    /// period (20 s) is an assumption, and the volume scan is simplified to
    /// one elevation.
    public static func tdwr(id: String = "tdwr", offsetHz: Double, level: SignalLevel = .snr(25),
                            beamPeakTime: Double) -> EmitterSpec {
        let period = 20.0
        return .pulsed(PulsedSpec(
            id: id, label: "TDWR weather radar (Terminal Doppler)", offsetHz: offsetHz, level: level,
            pulseWidth: 1.1e-6, riseTime: 0.1e-6, fallTime: 0.1e-6, pri: .constant(pri: 1 / 2000.0),
            scan: .circular(period: period, illuminationTime: 0.5 / 360 * period, sidelobeLevelDB: -28, firstPeakTime: beamPeakTime)
        ))
    }

    /// A C-band weather radar of the kind TV stations run, inside the
    /// published range for that band (0.8 to 5 us, 250 to 1,200 pulses
    /// per second): 2 us pulses at 900 Hz. The 1 degree beam and 12 s
    /// rotation are assumptions.
    public static func cbandWeather(id: String = "cband-wx", offsetHz: Double, level: SignalLevel = .snr(20),
                                    beamPeakTime: Double) -> EmitterSpec {
        let period = 12.0
        return .pulsed(PulsedSpec(
            id: id, label: "C-band weather radar (TV-station type)", offsetHz: offsetHz, level: level,
            pulseWidth: 2e-6, riseTime: 0.15e-6, fallTime: 0.15e-6, pri: .constant(pri: 1 / 900.0),
            scan: .circular(period: period, illuminationTime: 1.0 / 360 * period, sidelobeLevelDB: -25, firstPeakTime: beamPeakTime)
        ))
    }

    // MARK: Radio altimeter

    /// An FMCW radio altimeter centered on 4.3 GHz (ITU-R M.2059 type A2):
    /// a triangle sweep of 132.8 MHz at 150 Hz. Much wider than the
    /// capture, so with a receiver passband only the slices that cross it
    /// are heard; give the scene a receiver model, or the sweep is refused
    /// as out of band.
    public static func radioAltimeter(id: String = "altimeter", centerOffsetHz: Double = 0,
                                      level: SignalLevel = .snr(20)) -> EmitterSpec {
        .sweep(SweepSpec(
            id: id, label: "FMCW radio altimeter (M.2059 type A2)",
            startOffsetHz: centerOffsetHz - 66.4e6, stopOffsetHz: centerOffsetHz + 66.4e6,
            repetitionHz: 150, shape: .triangle, level: level
        ))
    }

    // MARK: Scenes

    /// A 20 MS/s scene around a center frequency.
    public static func scene(centerFrequencyHz: Double, duration: Double, seed: UInt64, emitters: [EmitterSpec],
                             receiver: ReceiverModel? = nil, description: String) -> SynthScene {
        SynthScene(sampleRate: sampleRate, centerFrequencyHz: centerFrequencyHz, duration: duration, seed: seed,
                   noisePowerDBFS: noisePowerDBFS, emitters: emitters, description: description, receiver: receiver)
    }
}

extension ScenePresets {
    /// S band around 2.9 GHz: an ASR-9 class radar on two diversity
    /// carriers (2.893 and 2.899 GHz), NEXRAD at 2.903 GHz and a marine
    /// radar at 2.905 GHz, each with a main-beam pass inside the first
    /// second. Ideal receiver.
    public static func sband(seed: UInt64 = 1, duration: Double = 1) -> SynthScene {
        MicrowaveRadars.scene(
            centerFrequencyHz: 2_900_000_000, duration: duration, seed: seed,
            emitters: MicrowaveRadars.asr(offsetHz: -7e6, diversityOffsetHz: -1e6, beamPeakTime: 0.3)
                + [MicrowaveRadars.nexrad(offsetHz: 3e6, firstPeakTime: 0.65),
                   MicrowaveRadars.marineS(offsetHz: 5e6, beamPeakTime: 0.12)],
            description: "Synthetic S-band radars at 20 MS/s: ASR-9 class with diversity, NEXRAD, marine"
        )
    }

    /// The ASR-9 class radar alone, heard through a HackRF One (8-bit ADC,
    /// 15 MHz passband) with the main beam 6 dB above full scale, so the
    /// strongest pulses clip. The DC offset of -45 dBFS is illustrative,
    /// not a measured HackRF figure.
    public static func sbandClipped(seed: UInt64 = 1, duration: Double = 1) -> SynthScene {
        var receiver = ReceiverModel.hackRFOne(sampleRate: MicrowaveRadars.sampleRate)
        receiver.dcOffsetDBFS = -45
        return MicrowaveRadars.scene(
            centerFrequencyHz: 2_900_000_000, duration: duration, seed: seed,
            emitters: MicrowaveRadars.asr(offsetHz: -4e6, level: .dBFS(6), beamPeakTime: 0.3),
            receiver: receiver,
            description: "Synthetic ASR-9 class radar through an 8-bit HackRF One, main beam clipped"
        )
    }

    /// C band around 5.62 GHz: TDWR at 5.615 GHz and a TV-station type
    /// weather radar at 5.626 GHz. Ideal receiver.
    public static func cband(seed: UInt64 = 1, duration: Double = 1) -> SynthScene {
        MicrowaveRadars.scene(
            centerFrequencyHz: 5_620_000_000, duration: duration, seed: seed,
            emitters: [MicrowaveRadars.tdwr(offsetHz: -5e6, beamPeakTime: 0.4),
                       MicrowaveRadars.cbandWeather(offsetHz: 6e6, beamPeakTime: 0.7)],
            description: "Synthetic C-band weather radars at 20 MS/s: TDWR and a TV-station type"
        )
    }

    /// A radio altimeter at 4.3 GHz through a HackRF One: only the 15 MHz
    /// slices of its 132.8 MHz sweep that cross the passband are heard.
    public static func altimeter(seed: UInt64 = 1, duration: Double = 0.1) -> SynthScene {
        MicrowaveRadars.scene(
            centerFrequencyHz: 4_300_000_000, duration: duration, seed: seed,
            emitters: [MicrowaveRadars.radioAltimeter()],
            receiver: .hackRFOne(sampleRate: MicrowaveRadars.sampleRate),
            description: "Synthetic FMCW radio altimeter at 4.3 GHz through an 8-bit HackRF One"
        )
    }
}
