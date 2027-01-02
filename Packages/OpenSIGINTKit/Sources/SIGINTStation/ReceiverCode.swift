// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Tells one receiver from another of its model without keeping its serial
/// number: a one-way code (SHA-256) made from the serial number and a random
/// key that is made once and stays in the folder with the receiver files.
/// Without that key the code says nothing about the serial number.
public struct ReceiverCode: Sendable {
    static let keyFile = "receiver-code-key"
    private let key: [UInt8]

    public init(key: [UInt8]) {
        self.key = key
    }

    /// Reads the key in a folder, or makes one. When it can't be saved, the
    /// codes hold for this run only and the user is asked again next time.
    public init(directory: URL) {
        let url = directory.appendingPathComponent(Self.keyFile)
        if let data = try? Data(contentsOf: url), data.count == 32 {
            key = Array(data)
            return
        }
        var random = SystemRandomNumberGenerator()
        key = (0 ..< 32).map { _ in UInt8.random(in: 0 ... 255, using: &random) }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? Data(key).write(to: url, options: .atomic)
    }

    /// Nil for a receiver that gives no serial number, or only zeros.
    public func code(driverName: String, serialNumber: String?) -> String? {
        let serial = (serialNumber ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard serial.contains(where: { $0 != "0" }) else { return nil }
        let digest = Self.sha256(key + Array(driverName.utf8) + [0] + Array(serial.utf8))
        return digest.prefix(16).map { byte in
            let hex = String(byte, radix: 16)
            return hex.count == 1 ? "0" + hex : hex
        }.joined()
    }

    // MARK: SHA-256 (FIPS 180-4)

    // Written out here because CryptoKit is not on Linux, and the package
    // has no dependencies.
    static func sha256(_ message: [UInt8]) -> [UInt8] {
        var state: [UInt32] = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
        var bytes = message
        bytes.append(0x80)
        while bytes.count % 64 != 56 { bytes.append(0) }
        let bitCount = UInt64(message.count) * 8
        for shift in stride(from: 56, through: 0, by: -8) { bytes.append(UInt8(truncatingIfNeeded: bitCount >> UInt64(shift))) }

        func rotate(_ x: UInt32, _ n: UInt32) -> UInt32 { (x >> n) | (x << (32 - n)) }
        var w = [UInt32](repeating: 0, count: 64)
        for start in stride(from: 0, to: bytes.count, by: 64) {
            for i in 0 ..< 16 {
                var word: UInt32 = 0
                for j in 0 ..< 4 { word = (word << 8) | UInt32(bytes[start + i * 4 + j]) }
                w[i] = word
            }
            for i in 16 ..< 64 {
                let a = w[i - 15], b = w[i - 2]
                let s0: UInt32 = rotate(a, 7) ^ rotate(a, 18) ^ (a >> 3)
                let s1: UInt32 = rotate(b, 17) ^ rotate(b, 19) ^ (b >> 10)
                w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
            }
            var s = state
            for i in 0 ..< 64 {
                let e = s[4], a = s[0]
                let s1: UInt32 = rotate(e, 6) ^ rotate(e, 11) ^ rotate(e, 25)
                let choice: UInt32 = (e & s[5]) ^ (~e & s[6])
                let t1: UInt32 = s[7] &+ s1 &+ choice &+ constants[i] &+ w[i]
                let s0: UInt32 = rotate(a, 2) ^ rotate(a, 13) ^ rotate(a, 22)
                let majority: UInt32 = (a & s[1]) ^ (a & s[2]) ^ (s[1] & s[2])
                s = [t1 &+ s0 &+ majority, a, s[1], s[2], s[3] &+ t1, e, s[5], s[6]]
            }
            for i in 0 ..< 8 { state[i] = state[i] &+ s[i] }
        }
        return state.flatMap { word in
            [UInt8(truncatingIfNeeded: word >> 24), UInt8(truncatingIfNeeded: word >> 16), UInt8(truncatingIfNeeded: word >> 8),
             UInt8(truncatingIfNeeded: word)]
        }
    }

    private static let constants: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
    ]
}
