// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore

/// Ready-made scenes for tests, demos and the `sigint-synth` tool. Each
/// exercises one area of the measurement pipeline. Parameters are typical
/// of the signal class, not copies of any particular transmitter.
public enum ScenePresets {
    public static let names = ["basic", "radar", "oth", "lora", "mesh", "comms", "ism", "sband", "sband-clipped", "cband", "altimeter", "intrapulse", "chirps"]

    public static func scene(named name: String, seed: UInt64 = 1) -> SynthScene? {
        switch name {
        case "basic": return basic(seed: seed)
        case "radar": return radar(seed: seed)
        case "oth": return overTheHorizon(seed: seed)
        case "lora": return lora(seed: seed)
        case "mesh": return mesh(seed: seed)
        case "comms": return comms(seed: seed)
        case "ism": return ism(seed: seed)
        case "sband": return sband(seed: seed)
        case "sband-clipped": return sbandClipped(seed: seed)
        case "cband": return cband(seed: seed)
        case "altimeter": return altimeter(seed: seed)
        case "intrapulse": return intrapulse(seed: seed)
        case "chirps": return chirps(seed: seed)
        default: return nil
        }
    }

    /// Short digital packets like 433 MHz sensors and remotes, at 1 MS/s
    /// around 433.92 MHz: OOK with PWM bits sent three times, 2-FSK with
    /// Manchester, ASK and BPSK with NRZ, each with a sync word and a CRC
    /// (except the ASK one). For testing the bits workspace.
    public static func ism(seed: UInt64 = 1) -> SynthScene {
        SynthScene(
            sampleRate: 1_000_000, centerFrequencyHz: 433_920_000, duration: 1, seed: seed, noisePowerDBFS: -60,
            emitters: [
                .packet(PacketSpec(
                    id: "ook-pwm", label: "OOK PWM sensor, 3 copies", offsetHz: -200_000, level: .snr(20), modulation: .ook,
                    symbolRate: 4_000, lineCode: .pwm, syncWord: "2dd4", payloads: ["a1b2c3d4", "a1b2c3e5"], crc: "CRC-8/SMBUS",
                    repeats: 3, repeatGap: 0.004, packetInterval: 0.4, firstPacketTime: 0.05
                )),
                .packet(PacketSpec(
                    id: "fsk-manchester", label: "2-FSK Manchester", offsetHz: 150_000, level: .snr(15), modulation: .fsk,
                    symbolRate: 10_000, deviationHz: 20_000, lineCode: .manchester, payloads: ["0102030405060708"],
                    crc: "CRC-16/IBM-3740", packetInterval: 0.25, firstPacketTime: 0.02
                )),
                .packet(PacketSpec(
                    id: "ask-nrz", label: "ASK NRZ", offsetHz: 350_000, level: .snr(20), modulation: .ask, symbolRate: 2_400,
                    askDepth: 0.7, payloads: ["c0ffee"], packetInterval: 0.2, firstPacketTime: 0.03
                )),
                .packet(PacketSpec(
                    id: "bpsk-nrz", label: "BPSK NRZ", offsetHz: -400_000, level: .snr(15), modulation: .bpsk, symbolRate: 5_000,
                    preambleBits: 32, payloads: ["deadbeef00112233"], crc: "CRC-32/ISO-HDLC", packetInterval: 0.3, firstPacketTime: 0.01
                )),
            ],
            description: "Synthetic ISM-band packets: OOK PWM, 2-FSK Manchester, ASK and BPSK"
        )
    }

    /// The scene `Tools/make_test_signal.py` writes: a tone, a linear FM
    /// sweep and a pulsed carrier at 1 MS/s around 10 MHz.
    public static func basic(seed: UInt64 = 1) -> SynthScene {
        SynthScene(
            sampleRate: 1_000_000, centerFrequencyHz: 10_000_000, duration: 2, seed: seed, noisePowerDBFS: -60,
            emitters: [
                .cw(CWSpec(id: "tone", label: "tone", offsetHz: 100_000, level: .dBFS(-20))),
                .sweep(SweepSpec(id: "lfm", label: "lfm sweep", startOffsetHz: -400_000, stopOffsetHz: 400_000, repetitionHz: 2, level: .dBFS(-30))),
                .pulsed(PulsedSpec(id: "pulsed", label: "pulsed carrier", offsetHz: -250_000, level: .dBFS(-25), pulseWidth: 100e-6, pri: .constant(pri: 2e-3), firstPulseTime: 0)),
            ],
            description: "Synthetic test scene: tone, LFM sweep, pulsed carrier and noise"
        )
    }

    /// Four pulsed radars at 2 MS/s, one for each PRI pattern, one with a
    /// circular scan, one with an LFM chirp and one Barker-coded.
    public static func radar(seed: UInt64 = 1) -> SynthScene {
        SynthScene(
            sampleRate: 2_000_000, centerFrequencyHz: 100_000_000, duration: 2, seed: seed, noisePowerDBFS: -50,
            emitters: [
                .pulsed(PulsedSpec(
                    id: "search", label: "search radar, circular scan", offsetHz: -600_000, level: .snr(20),
                    pulseWidth: 20e-6, riseTime: 1e-6, fallTime: 1e-6, pri: .constant(pri: 1e-3),
                    scan: .circular(period: 0.5, illuminationTime: 0.02, sidelobeLevelDB: -25, firstPeakTime: 0.2)
                )),
                .pulsed(PulsedSpec(
                    id: "stagger", label: "staggered radar, 3 positions", offsetHz: -200_000, level: .snr(15),
                    pulseWidth: 10e-6, pri: .stagger(levels: [800e-6, 1000e-6, 1150e-6])
                )),
                .pulsed(PulsedSpec(
                    id: "jitter", label: "jittered radar, 5%, LFM chirp", offsetHz: 200_000, level: .snr(15),
                    pulseWidth: 40e-6, pri: .jitter(meanPRI: 2e-3, fraction: 0.05), intrapulse: .linearFM(bandwidthHz: 200_000)
                )),
                .pulsed(PulsedSpec(
                    id: "dwell", label: "dwell-and-switch radar, Barker-13", offsetHz: 600_000, level: .snr(15),
                    pulseWidth: 13e-6, pri: .dwellSwitch(dwells: [PRIDwell(pri: 500e-6, pulseCount: 64), PRIDwell(pri: 650e-6, pulseCount: 64)]),
                    intrapulse: .barker13
                )),
            ],
            description: "Synthetic pulsed radars: constant, stagger, jitter and dwell-switch PRIs"
        )
    }

    /// One pulsed radar for each kind of intrapulse modulation, at 20 MS/s
    /// around 3 GHz: a plain pulse, LFM, Barker-13, Frank 16, P1 25, P2 16,
    /// P3 32, P4 64 (all with 1 µs chips) and a 10-hop Welch Costas array.
    /// Carriers sit 1.8 MHz apart, and all share a 1 ms PRI but start 100 µs
    /// apart, so no two pulses overlap in time. For testing intrapulse
    /// analysis.
    public static func intrapulse(seed: UInt64 = 1) -> SynthScene {
        func radar(_ id: String, _ label: String, offset: Double, width: Double, slot: Int,
                   _ modulation: IntrapulseModulation) -> EmitterSpec {
            .pulsed(PulsedSpec(id: id, label: label + " radar", offsetHz: offset, level: .snr(25), pulseWidth: width,
                               pri: .constant(pri: 1e-3), firstPulseTime: 20e-6 + Double(slot) * 100e-6, intrapulse: modulation))
        }
        let costas = CostasArray.welch(prime: 11, root: 2) ?? []
        return SynthScene(
            sampleRate: 20_000_000, centerFrequencyHz: 3_000_000_000, duration: 0.012, seed: seed, noisePowerDBFS: -40,
            emitters: [
                radar("plain", "unmodulated", offset: -7_200_000, width: 10e-6, slot: 0, .none),
                radar("lfm", "LFM 500 kHz", offset: -5_400_000, width: 40e-6, slot: 1, .linearFM(bandwidthHz: 500_000)),
                radar("barker13", "Barker-13", offset: -3_600_000, width: 13e-6, slot: 2, .phaseCode(PhaseCode(.barker, order: 13))),
                radar("frank16", "Frank 16", offset: -1_800_000, width: 16e-6, slot: 3, .phaseCode(PhaseCode(.frank, order: 4))),
                radar("costas10", "Costas 10 (Welch, p = 11)", offset: 0, width: 40e-6, slot: 4,
                      .costas(sequence: costas, frequencyStepHz: 250_000)),
                radar("p1-25", "P1 25", offset: 1_800_000, width: 25e-6, slot: 5, .phaseCode(PhaseCode(.p1, order: 5))),
                radar("p2-16", "P2 16", offset: 3_600_000, width: 16e-6, slot: 6, .phaseCode(PhaseCode(.p2, order: 4))),
                radar("p3-32", "P3 32", offset: 5_400_000, width: 32e-6, slot: 7, .phaseCode(PhaseCode(.p3, order: 32))),
                radar("p4-64", "P4 64", offset: 7_200_000, width: 64e-6, slot: 8, .phaseCode(PhaseCode(.p4, order: 64))),
            ],
            description: "Synthetic radars, one per intrapulse modulation: none, LFM, Barker, Frank, P1-P4 and Costas"
        )
    }

    /// HF over-the-horizon radar sweeps at 500 kS/s around 14 MHz: two FMCW
    /// sawtooth sweeps at 43 and 86 Hz repetition, a slow triangle sweep and
    /// a broadcast-like AM carrier.
    public static func overTheHorizon(seed: UInt64 = 1) -> SynthScene {
        SynthScene(
            sampleRate: 500_000, centerFrequencyHz: 14_000_000, duration: 1, seed: seed, noisePowerDBFS: -60,
            emitters: [
                .sweep(SweepSpec(id: "oth-43", label: "FMCW radar, 43 Hz, 40 kHz", startOffsetHz: -180_000, stopOffsetHz: -140_000, repetitionHz: 43, level: .snr(10))),
                .sweep(SweepSpec(id: "oth-86", label: "FMCW radar, 86 Hz, 80 kHz", startOffsetHz: -60_000, stopOffsetHz: 20_000, repetitionHz: 86, level: .snr(10))),
                .sweep(SweepSpec(id: "triangle", label: "triangle FMCW radar, 10 kHz", startOffsetHz: 100_000, stopOffsetHz: 110_000, repetitionHz: 25, shape: .triangle, level: .snr(5))),
                .am(AMSpec(id: "am", label: "AM broadcast", offsetHz: 200_000, level: .snr(25), modulationIndex: 0.5, modulatingHz: 1_000)),
            ],
            description: "Synthetic HF scene: FMCW sweeps like over-the-horizon radars, and AM"
        )
    }

    /// Chirp sounders crossing a 500 kHz capture at 10 MHz, for the chirp
    /// finder: one at the usual 100 kHz/s heard all the way across, a slower
    /// one at 50 kHz/s that fades out at 10.1 MHz as if that were the path's
    /// highest usable frequency, and one at 80 kHz/s, a rate not on the
    /// finder's list. All are far below the noise in the full band, among
    /// AM and keyed CW signals much stronger than they are.
    public static func chirps(seed: UInt64 = 1) -> SynthScene {
        func sounder(_ id: String, _ label: String, kHzPerSecond rate: Double, from start: Double, to stop: Double, at time: Double,
                     snrDB: Double) -> EmitterSpec {
            let seconds = (stop - start) / (rate * 1_000)
            return .sweep(SweepSpec(id: id, label: label, startOffsetHz: start, stopOffsetHz: stop, repetitionHz: 1 / seconds,
                                    level: .snr(snrDB), startTime: time, endTime: time + seconds))
        }
        return SynthScene(
            sampleRate: 500_000, centerFrequencyHz: 10_000_000, duration: 21, seed: seed, noisePowerDBFS: -60,
            emitters: [
                sounder("sounder-100", "chirp sounder, 100 kHz/s", kHzPerSecond: 100, from: -245_000, to: 245_000, at: 2, snrDB: -20),
                sounder("sounder-50", "chirp sounder, 50 kHz/s, lost at 10.1 MHz", kHzPerSecond: 50, from: -245_000, to: 100_000, at: 7,
                        snrDB: -20),
                sounder("sounder-80", "chirp sounder, 80 kHz/s", kHzPerSecond: 80, from: -245_000, to: 245_000, at: 14, snrDB: -12),
                .am(AMSpec(id: "am", label: "AM broadcast", offsetHz: 150_000, level: .snr(15), modulationIndex: 0.6, modulatingHz: 700)),
                .am(AMSpec(id: "am-2", label: "AM broadcast", offsetHz: -90_000, level: .snr(5), modulationIndex: 0.8, modulatingHz: 1_900)),
                .cw(CWSpec(id: "keyed", label: "keyed CW", offsetHz: 40_000, level: .snr(10), startTime: 3, endTime: 9.5)),
            ],
            description: "Synthetic HF scene: three chirp sounders among AM and CW signals"
        )
    }

    /// LoRa packets at 1 MS/s around 906.875 MHz: SF7 and SF9, 125 kHz.
    public static func lora(seed: UInt64 = 1) -> SynthScene {
        SynthScene(
            sampleRate: 1_000_000, centerFrequencyHz: 906_875_000, duration: 1.5, seed: seed, noisePowerDBFS: -50,
            emitters: [
                .lora(LoRaSpec(id: "sf7", label: "LoRa SF7", offsetHz: -200_000, level: .snr(10), spreadingFactor: 7, packetInterval: 0.25, firstPacketTime: 0.05)),
                .lora(LoRaSpec(id: "sf9", label: "LoRa SF9", offsetHz: 200_000, level: .snr(5), spreadingFactor: 9, syncWord: 0x34, payloadSymbols: 24, packetInterval: 0.5, firstPacketTime: 0.1)),
            ],
            description: "Synthetic LoRa packets at SF7 and SF9"
        )
    }

    /// Meshtastic packets on LongFast (SF11, 250 kHz, sync word 0x2B,
    /// 16-symbol preamble) in the US default slot at 906.875 MHz, received
    /// at 1 MS/s centered 125 kHz below it, with a 1.2 kHz transmitter error.
    ///
    /// The frames are complete Meshtastic packets from two synthetic nodes
    /// (!00005157 and !00007e57), encrypted with the default channel key:
    /// a node info broadcast heard directly, and a text message relayed
    /// once. SIGINTMeshTests checks that they decode.
    public static func mesh(seed: UInt64 = 1) -> SynthScene {
        SynthScene(
            sampleRate: 1_000_000, centerFrequencyHz: 906_750_000, duration: 2, seed: seed, noisePowerDBFS: -50,
            emitters: [
                .lora(LoRaSpec(
                    id: "longfast", label: "Meshtastic LongFast", offsetHz: 126_200, level: .snr(0),
                    bandwidthHz: 250_000, spreadingFactor: 11, preambleSymbols: 16, syncWord: 0x2B,
                    frames: meshFrames, codingRate: 5, packetInterval: 0.9, firstPacketTime: 0.05
                )),
            ],
            description: "Synthetic Meshtastic packets on LongFast at 906.875 MHz"
        )
    }

    /// The two synthetic Meshtastic packets of the mesh preset, as hex.
    public static let meshFrames = [
        "ffffffff5751000001005751630800005a7564c3d64bc68244a1f0485ed9250e3d830c315b59e4886b40198a41729cd57e42b4dbe43b8b801c",
        "ffffffff577e00000100577e6208005776e97cc227fe96d6a128850fe1b66031264d02f7fa52a9472ab97e93a71550e435a29e912878",
    ]

    /// CW, AM and FM carriers at 250 kS/s around 7.1 MHz, including a keyed CW.
    public static func comms(seed: UInt64 = 1) -> SynthScene {
        SynthScene(
            sampleRate: 250_000, centerFrequencyHz: 7_100_000, duration: 1, seed: seed, noisePowerDBFS: -60,
            emitters: [
                .cw(CWSpec(id: "beacon", label: "CW carrier", offsetHz: -80_000, level: .snr(20))),
                .cw(CWSpec(id: "keyed", label: "keyed CW", offsetHz: -40_000, level: .snr(15), startTime: 0.2, endTime: 0.7)),
                .am(AMSpec(id: "am", label: "AM", offsetHz: 20_000, level: .snr(20), modulationIndex: 0.8, modulatingHz: 2_000)),
                .fm(FMSpec(id: "fm", label: "narrowband FM", offsetHz: 70_000, level: .snr(15), deviationHz: 2_500, modulatingHz: 1_000)),
            ],
            description: "Synthetic CW, AM and FM carriers"
        )
    }
}
