// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// The AES block cipher, encryption direction only (FIPS 197), which is all
/// counter mode needs. Written out here because CryptoKit does not offer raw
/// AES-CTR and is not available on Linux, where the tests run.
///
/// This is a straightforward table implementation for decoding received
/// packets. It is not hardened against timing side channels and must not be
/// used to protect secrets.
struct AESBlockCipher: Sendable {
    private let roundKeys: [UInt32]
    private let rounds: Int

    /// nil unless the key is 16 or 32 bytes (AES-128 or AES-256).
    init?(key: [UInt8]) {
        guard key.count == 16 || key.count == 32 else { return nil }
        let nk = key.count / 4
        rounds = nk + 6
        var w = [UInt32](repeating: 0, count: 4 * (rounds + 1))
        for i in 0..<nk {
            w[i] = UInt32(key[4 * i]) << 24 | UInt32(key[4 * i + 1]) << 16 | UInt32(key[4 * i + 2]) << 8 | UInt32(key[4 * i + 3])
        }
        var rcon: UInt32 = 0x01
        for i in nk..<w.count {
            var temp = w[i - 1]
            if i % nk == 0 {
                temp = Self.subWord(temp << 8 | temp >> 24) ^ (rcon << 24)
                rcon = UInt32(Self.xtime(UInt8(rcon)))
            } else if nk > 6, i % nk == 4 {
                temp = Self.subWord(temp)
            }
            w[i] = w[i - nk] ^ temp
        }
        roundKeys = w
    }

    func encrypt(_ block: [UInt8]) -> [UInt8] {
        precondition(block.count == 16)
        var s = block
        addRoundKey(&s, 0)
        for round in 1..<rounds {
            subBytesShiftRows(&s)
            mixColumns(&s)
            addRoundKey(&s, round)
        }
        subBytesShiftRows(&s)
        addRoundKey(&s, rounds)
        return s
    }

    private func addRoundKey(_ s: inout [UInt8], _ round: Int) {
        for c in 0..<4 {
            let k = roundKeys[4 * round + c]
            s[4 * c] ^= UInt8(k >> 24)
            s[4 * c + 1] ^= UInt8(k >> 16 & 0xFF)
            s[4 * c + 2] ^= UInt8(k >> 8 & 0xFF)
            s[4 * c + 3] ^= UInt8(k & 0xFF)
        }
    }

    /// The state is column-major: byte r + 4c is row r, column c. Row r
    /// shifts left by r.
    private func subBytesShiftRows(_ s: inout [UInt8]) {
        var t = s
        for c in 0..<4 {
            for r in 0..<4 {
                t[r + 4 * c] = Self.sbox[Int(s[r + 4 * ((c + r) % 4)])]
            }
        }
        s = t
    }

    private func mixColumns(_ s: inout [UInt8]) {
        for c in 0..<4 {
            let a0 = s[4 * c], a1 = s[4 * c + 1], a2 = s[4 * c + 2], a3 = s[4 * c + 3]
            let x0 = Self.xtime(a0), x1 = Self.xtime(a1), x2 = Self.xtime(a2), x3 = Self.xtime(a3)
            s[4 * c] = x0 ^ (x1 ^ a1) ^ a2 ^ a3
            s[4 * c + 1] = a0 ^ x1 ^ (x2 ^ a2) ^ a3
            s[4 * c + 2] = a0 ^ a1 ^ x2 ^ (x3 ^ a3)
            s[4 * c + 3] = (x0 ^ a0) ^ a1 ^ a2 ^ x3
        }
    }

    static func xtime(_ b: UInt8) -> UInt8 {
        (b << 1) ^ (b & 0x80 != 0 ? 0x1B : 0)
    }

    static func subWord(_ w: UInt32) -> UInt32 {
        UInt32(sbox[Int(w >> 24)]) << 24 | UInt32(sbox[Int(w >> 16 & 0xFF)]) << 16
            | UInt32(sbox[Int(w >> 8 & 0xFF)]) << 8 | UInt32(sbox[Int(w & 0xFF)])
    }

    /// The S-box, computed from its definition (multiplicative inverse in
    /// GF(2^8), then the affine map) rather than typed in.
    static let sbox: [UInt8] = {
        func multiply(_ a: UInt8, _ b: UInt8) -> UInt8 {
            var a = a, b = b, p: UInt8 = 0
            while b != 0 {
                if b & 1 != 0 { p ^= a }
                a = xtime(a)
                b >>= 1
            }
            return p
        }
        var inverse = [UInt8](repeating: 0, count: 256)
        for a in 1..<256 {
            for b in 1..<256 where multiply(UInt8(a), UInt8(b)) == 1 {
                inverse[a] = UInt8(b)
                break
            }
        }
        return (0..<256).map { i in
            let b = inverse[i]
            var s = b
            for shift in 1...4 { s ^= b << UInt8(shift) | b >> UInt8(8 - shift) }
            return s ^ 0x63
        }
    }()
}

/// AES in counter mode as Meshtastic uses it: the 16-byte initial counter
/// block is given, and only its last four bytes count up, big-endian
/// (the Arduino Crypto library's CTR with a 4-byte counter).
enum AESCounterMode {
    static func apply(key: [UInt8], counter initial: [UInt8], to data: [UInt8]) -> [UInt8]? {
        guard let cipher = AESBlockCipher(key: key), initial.count == 16 else { return nil }
        var counter = initial
        var out: [UInt8] = []
        out.reserveCapacity(data.count)
        var offset = 0
        while offset < data.count {
            let stream = cipher.encrypt(counter)
            for i in 0..<min(16, data.count - offset) {
                out.append(data[offset + i] ^ stream[i])
            }
            offset += 16
            // Increment the low 32 bits, big-endian.
            for i in stride(from: 15, through: 12, by: -1) {
                counter[i] &+= 1
                if counter[i] != 0 { break }
            }
        }
        return out
    }
}
