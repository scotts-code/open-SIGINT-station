// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// What an emitter needs to know about the scene to plan itself.
struct SceneContext: Sendable {
    let sampleRate: Double
    let centerFrequencyHz: Double
    let duration: Double
    let sampleCount: Int
    /// Total noise power (linear, full scale = 1), or nil for no noise.
    let noisePower: Double?
    /// The receiver being imitated, if any.
    let receiver: ReceiverModel?

    init(scene: SynthScene) {
        sampleRate = scene.sampleRate
        centerFrequencyHz = scene.centerFrequencyHz
        duration = scene.duration
        sampleCount = scene.sampleCount
        noisePower = scene.noisePowerDBFS.map(Decibels.powerRatio)
        receiver = scene.receiver
    }

    /// Half the receiver's analog passband, if the scene imitates a
    /// receiver with one narrower than the sample band.
    var passbandHalfWidth: Double? {
        receiver?.passbandHz.map { min($0 / 2, nyquist) }
    }

    /// Whether a pulse of this linear amplitude would drive the ADC to
    /// full scale, or nil when the scene has no receiver model.
    func clips(amplitude: Double) -> Bool? {
        receiver.map { amplitude >= $0.effectiveClipLevel }
    }

    var nyquist: Double { sampleRate / 2 }

    /// Envelope amplitude and power in dBFS for a level.
    func resolve(_ level: SignalLevel, id: String) throws -> (amplitude: Double, powerDBFS: Double) {
        let powerDBFS: Double
        switch level {
        case .dBFS(let value):
            powerDBFS = value
        case .snr(let snr):
            guard let noisePower else { throw SynthError.snrWithoutNoise(id: id) }
            powerDBFS = Decibels.fromPowerRatio(noisePower) + snr
        }
        return (Decibels.amplitude(dBFS: powerDBFS), powerDBFS)
    }

    /// SNR across the full sample bandwidth for a power, or nil without noise.
    func snrDB(powerDBFS: Double) -> Double? {
        noisePower.map { powerDBFS - Decibels.fromPowerRatio($0) }
    }

    /// Throws unless the frequency span (offsets from center) fits inside
    /// the band the sample rate can represent, -fs/2 to +fs/2.
    func requireInBand(id: String, lowerOffsetHz: Double, upperOffsetHz: Double) throws {
        let lower = min(lowerOffsetHz, upperOffsetHz)
        let upper = max(lowerOffsetHz, upperOffsetHz)
        guard lower >= -nyquist, upper <= nyquist else {
            throw SynthError.outOfBand(id: id, lowerOffsetHz: lower, upperOffsetHz: upper, nyquistHz: nyquist)
        }
    }

    /// Clamps an emitter's on-time to the scene and checks it.
    func activeInterval(id: String, start: Double?, end: Double?) throws -> (start: Double, end: Double) {
        let start = start ?? 0
        let end = min(end ?? duration, duration)
        guard start >= 0, start < end else {
            throw SynthError.invalidEmitter(id: id, reason: "start time must be at least 0 and before the end time and the end of the scene")
        }
        return (start, end)
    }

    /// The first sample at or after a time. A time within a millionth of a
    /// sample of a sample instant counts as on it, so rounding in
    /// time * rate does not move an edge by a whole sample.
    func sample(atOrAfter time: Double) -> Int {
        min(sampleCount, max(0, Int((time * sampleRate - 1e-6).rounded(.up))))
    }
}

/// Adds one emitter's samples into a block of the scene.
protocol EmitterRenderer: Sendable {
    /// Adds this emitter's contribution to samples `startSample ..<
    /// startSample + re.count`. Rendering must depend only on the absolute
    /// sample index, never on how the scene is split into blocks.
    func add(startSample: Int, re: inout [Double], im: inout [Double])
}

/// An emitter after planning: its exact ground truth and its renderer.
struct PlannedEmitter: Sendable {
    let truth: EmitterTruth
    let renderer: any EmitterRenderer
}

/// Anything in a scene that can plan itself.
protocol EmitterPlanning {
    func plan(in context: SceneContext, random: inout SeededRandom) throws -> PlannedEmitter
}

extension EmitterSpec {
    var planner: any EmitterPlanning {
        switch self {
        case .cw(let spec): return spec
        case .am(let spec): return spec
        case .fm(let spec): return spec
        case .pulsed(let spec): return spec
        case .sweep(let spec): return spec
        case .lora(let spec): return spec
        case .packet(let spec): return spec
        }
    }
}

/// Phase helpers. Phases are carried in cycles (turns) rather than radians,
/// and reduced to [0, 1) before the sine and cosine, so that precision does
/// not degrade as time grows.
enum Phase {
    @inline(__always)
    static func fraction(_ cycles: Double) -> Double {
        cycles - cycles.rounded(.down)
    }

    /// Adds amplitude * exp(j 2 pi cycles) to sample `index`.
    @inline(__always)
    static func add(amplitude: Double, cycles: Double, at index: Int, re: inout [Double], im: inout [Double]) {
        let angle = 2.0 * Double.pi * fraction(cycles)
        re[index] += amplitude * Foundation.cos(angle)
        im[index] += amplitude * Foundation.sin(angle)
    }
}

/// A stable 64-bit hash of an emitter id (FNV-1a), used to give each emitter
/// its own random stream, so that adding or reordering emitters does not
/// change the others.
func stableHash(_ text: String) -> UInt64 {
    var hash: UInt64 = 0xCBF2_9CE4_8422_2325
    for byte in text.utf8 {
        hash ^= UInt64(byte)
        hash &*= 0x0000_0100_0000_01B3
    }
    return hash
}
