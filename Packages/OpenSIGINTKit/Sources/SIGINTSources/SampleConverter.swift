// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import CDSPCore
import Foundation
import SIGINTCore

/// Converts raw SigMF sample bytes to interleaved complex floats.
public enum SampleConverter {
    /// Datatypes that can be played back.
    public static func canConvert(_ datatype: SigMFDatatype) -> Bool {
        guard datatype.isComplex else { return false }
        switch datatype.component {
        case .f32, .f64, .i16, .i8, .u8: return true
        default: return false
        }
    }

    /// Converts `data` holding whole samples of `datatype` into interleaved
    /// I/Q floats, scaled so that full scale is 1.0.
    public static func complexFloats(from data: Data, datatype: SigMFDatatype) throws -> [Float] {
        guard canConvert(datatype) else { throw SigMFError.unsupportedDatatype(datatype.description) }
        let count = data.count / datatype.bytesPerSample
        guard count > 0 else { return [] }
        var bytes = data
        if datatype.isBigEndian {
            bytes = swapByteOrder(bytes, width: datatype.component.bytes)
        }
        var out = [Float](repeating: 0, count: 2 * count)
        bytes.withUnsafeBytes { raw in
            out.withUnsafeMutableBufferPointer { dst in
                guard let dstBase = dst.baseAddress else { return }
                switch datatype.component {
                case .f32:
                    let src = raw.bindMemory(to: Float.self)
                    for i in 0 ..< 2 * count { dstBase[i] = src[i] }
                case .f64:
                    let src = raw.bindMemory(to: Double.self)
                    for i in 0 ..< 2 * count { dstBase[i] = Float(src[i]) }
                case .i16:
                    dsp_convert_ci16_to_cf32(raw.bindMemory(to: Int16.self).baseAddress, dstBase, count)
                case .i8:
                    dsp_convert_ci8_to_cf32(raw.bindMemory(to: Int8.self).baseAddress, dstBase, count)
                case .u8:
                    dsp_convert_cu8_to_cf32(raw.bindMemory(to: UInt8.self).baseAddress, dstBase, count)
                default:
                    break
                }
            }
        }
        return out
    }

    private static func swapByteOrder(_ data: Data, width: Int) -> Data {
        guard width > 1 else { return data }
        var bytes = [UInt8](data)
        var i = 0
        while i + width <= bytes.count {
            bytes[i ..< i + width].reverse()
            i += width
        }
        return Data(bytes)
    }
}
