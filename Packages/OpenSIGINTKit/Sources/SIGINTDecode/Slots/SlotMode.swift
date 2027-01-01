// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
import Foundation

/// An error-correcting code given by its parity checks, with a CRC at the
/// end of the message. Bits are arrays of 0 and 1.
final class SlotCode: @unchecked Sendable {
    // Only read after it is made, so it may be shared.
    let handle: OpaquePointer
    let bits: Int
    /// Message bits, without the CRC.
    let messageBits: Int
    let payloadStart: Int

    /// - Parameters:
    ///   - checks: the codeword bits of each parity check, counted from 1, with 0 for none.
    ///   - payload: message and CRC bits, from bit `payloadStart` of the codeword.
    ///   - crcLength: length the message is filled up to with zeros for the CRC.
    init(checks: [[UInt8]], bits: Int, payload: Int, payloadStart: Int, crcBits: Int, crcPolynomial: UInt32, crcLength: Int, crcXOR: UInt32) {
        let list = checks.flatMap { $0.map { Int32($0) - 1 } }
        guard let handle = dsp_code_create(list, Int32(checks.count), Int32(checks.first?.count ?? 0), Int32(bits), Int32(payload),
                                           Int32(payloadStart), Int32(crcBits), crcPolynomial, Int32(crcLength), crcXOR) else {
            preconditionFailure("the parity checks do not make a code")
        }
        self.handle = handle
        self.bits = bits
        messageBits = payload - crcBits
        self.payloadStart = payloadStart
    }

    deinit { dsp_code_destroy(handle) }

    func encode(_ message: [UInt8]) -> [UInt8] {
        precondition(message.count == messageBits)
        var word = [UInt8](repeating: 0, count: bits)
        dsp_code_encode(handle, message, &word)
        return word
    }
}

/// A mode of short transmissions in time slots: slow frequency shift keying
/// with blocks of known tones. How `SlotReceiver` finds and reads it.
final class SlotMode: @unchecked Sendable {
    // Only read after it is made, so it may be shared.
    let code: SlotCode
    let tones: Int
    let symbols: Int
    /// Seconds a symbol lasts; the tones are its inverse apart.
    let symbolSeconds: Double
    /// Time between slots, seconds.
    let period: Double
    /// Samples in a symbol at `rate`, a power of two.
    let symbolSamples: Int
    let syncStarts: [Int]
    let syncTones: [[Int]]
    let toneMap: [Int]
    let bitsPerSymbol: Int

    /// How many neighboring symbols are read as one, tried in this order.
    let joins: [Int]
    /// Least share of sync symbols whose own tone is the strongest.
    let leastSync: Double
    /// Least power of the sent tones over the others for a message to count:
    /// after error correction settled by itself, and after a search for the
    /// likeliest codeword, which finds one in noise too.
    let leastRatio: (settled: Double, searched: Double)

    let c: dsp_slot_mode
    private let starts: UnsafeMutablePointer<Int32>
    private let known: UnsafeMutablePointer<Int32>
    private let map: UnsafeMutablePointer<Int32>

    /// - Parameter smoothing: bandwidth-time product of the Gaussian smoothing, 0 for none.
    init(code: SlotCode, tones: Int, symbols: Int, symbolSeconds: Double, period: Double, symbolSamples: Int, syncStarts: [Int],
         syncTones: [[Int]], toneMap: [Int], smoothing: Double, joins: [Int], leastSync: Double, leastRatio: (settled: Double, searched: Double)) {
        self.code = code
        self.tones = tones
        self.symbols = symbols
        self.symbolSeconds = symbolSeconds
        self.period = period
        self.symbolSamples = symbolSamples
        self.syncStarts = syncStarts
        self.syncTones = syncTones
        self.toneMap = toneMap
        self.joins = joins
        self.leastSync = leastSync
        self.leastRatio = leastRatio
        bitsPerSymbol = toneMap.count.trailingZeroBitCount
        func copy(_ list: [Int]) -> UnsafeMutablePointer<Int32> {
            let p = UnsafeMutablePointer<Int32>.allocate(capacity: list.count)
            for (i, v) in list.enumerated() { p[i] = Int32(v) }
            return p
        }
        starts = copy(syncStarts)
        known = copy(syncTones.flatMap { $0 })
        map = copy(toneMap)
        c = dsp_slot_mode(tones: Int32(tones), symbols: Int32(symbols), symbol_samples: Int32(symbolSamples), sync_blocks: Int32(syncStarts.count),
                          sync_length: Int32(syncTones[0].count), sync_starts: starts, sync_tones: known, bits_per_symbol: Int32(bitsPerSymbol),
                          tone_map: map, smoothing: smoothing)
    }

    deinit {
        starts.deallocate()
        known.deallocate()
        map.deallocate()
    }

    /// Working sample rate.
    var rate: Double { Double(symbolSamples) / symbolSeconds }
    var toneSpacing: Double { 1 / symbolSeconds }
    var bandwidth: Double { Double(tones) * toneSpacing }
    var transmissionSeconds: Double { Double(symbols) * symbolSeconds }

    /// The tones of a transmission of these message bits.
    func channelTones(_ message: [UInt8]) -> [Int] { channelTones(codeword: code.encode(message)) }

    func channelTones(codeword: [UInt8]) -> [Int] {
        var out = [Int](repeating: -1, count: symbols)
        for (start, block) in zip(syncStarts, syncTones) { for (i, t) in block.enumerated() { out[start + i] = t } }
        var bit = 0
        for s in 0 ..< symbols where out[s] < 0 {
            var v = 0
            for _ in 0 ..< bitsPerSymbol {
                v = v << 1 | Int(codeword[bit])
                bit += 1
            }
            out[s] = toneMap[v]
        }
        return out
    }

    /// Adds one transmission to interleaved samples, its lowest tone at
    /// `baseHz` from 0 Hz and its first symbol at `startTime` seconds. For
    /// test signals only; open-SIGINT-station never transmits.
    func add(_ message: [UInt8], to iq: inout [Float], sampleRate: Double, baseHz: Double, startTime: Double, amplitude: Double, phase: Double = 0) {
        let sent = channelTones(message)
        let symbol = symbolSeconds * sampleRate
        let bt = c.smoothing, k = Double.pi * (2 / log(2.0)).squareRoot() * bt
        func tone(_ s: Int) -> Double { Double(sent[max(0, min(symbols - 1, s))]) }
        var theta = phase
        // Smoothed modes ramp up and down over a symbol at each end.
        let ends = bt > 0 ? 1.0 : 0.0
        let first = Int(((startTime - ends * symbolSeconds) * sampleRate).rounded(.up))
        let last = Int(((startTime + transmissionSeconds + ends * symbolSeconds) * sampleRate).rounded(.up))
        for i in first ..< last {
            let t = (Double(i) - startTime * sampleRate) / symbol
            let s = Int(t.rounded(.down))
            var deviation = tone(s)
            if bt > 0 {
                deviation = 0
                for j in s - 1 ... s + 1 {
                    let u = t - Double(j) - 0.5
                    deviation += tone(j) * 0.5 * (erf(k * (u + 0.5)) - erf(k * (u - 0.5)))
                }
            }
            var a = amplitude
            if t < 0 { a *= 0.5 * (1 + cos(Double.pi * t)) }
            if t > Double(symbols) { a *= 0.5 * (1 + cos(Double.pi * (t - Double(symbols)))) }
            if i >= 0, 2 * i + 1 < iq.count {
                iq[2 * i] += Float(a * cos(theta))
                iq[2 * i + 1] += Float(a * sin(theta))
            }
            theta += 2 * Double.pi * (baseHz + deviation * toneSpacing) / sampleRate
        }
    }
}
