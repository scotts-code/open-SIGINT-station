// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// A SigMF sample datatype such as `cf32_le`, `ci16_le` or `cu8`.
///
/// Format: `c` (complex) or `r` (real), then the component type (`f64`, `f32`,
/// `i32`, `i16`, `i8`, `u32`, `u16`, `u8`), then `_le` or `_be` for types wider
/// than one byte. See the SigMF specification, "Dataset Format".
public struct SigMFDatatype: Equatable, Hashable, Sendable, CustomStringConvertible {
    public enum Component: String, Sendable, CaseIterable {
        case f64, f32, i32, i16, i8, u32, u16, u8

        public var bytes: Int {
            switch self {
            case .f64: return 8
            case .f32, .i32, .u32: return 4
            case .i16, .u16: return 2
            case .i8, .u8: return 1
            }
        }
    }

    public var isComplex: Bool
    public var component: Component
    public var isBigEndian: Bool

    public init(isComplex: Bool, component: Component, isBigEndian: Bool = false) {
        self.isComplex = isComplex
        self.component = component
        self.isBigEndian = component.bytes > 1 ? isBigEndian : false
    }

    public init?(_ string: String) {
        var text = string.lowercased()
        guard let first = text.first, first == "c" || first == "r" else { return nil }
        isComplex = first == "c"
        text.removeFirst()
        var bigEndian = false
        if text.hasSuffix("_le") {
            text.removeLast(3)
        } else if text.hasSuffix("_be") {
            text.removeLast(3)
            bigEndian = true
        }
        guard let component = Component(rawValue: text) else { return nil }
        // Multi-byte types must state their byte order; single-byte types must not.
        let hasOrder = string.lowercased().hasSuffix("_le") || string.lowercased().hasSuffix("_be")
        guard hasOrder == (component.bytes > 1) else { return nil }
        self.component = component
        self.isBigEndian = bigEndian
    }

    /// Bytes per sample: one component for real data, two for complex.
    public var bytesPerSample: Int { component.bytes * (isComplex ? 2 : 1) }

    public var description: String {
        let prefix = isComplex ? "c" : "r"
        let suffix = component.bytes > 1 ? (isBigEndian ? "_be" : "_le") : ""
        return prefix + component.rawValue + suffix
    }

    public static let cf32LE = SigMFDatatype(isComplex: true, component: .f32)
    public static let ci16LE = SigMFDatatype(isComplex: true, component: .i16)
    public static let ci8 = SigMFDatatype(isComplex: true, component: .i8)
    public static let cu8 = SigMFDatatype(isComplex: true, component: .u8)
}
