// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Grid lines and labels for a frequency axis, on round frequencies, with
/// as many decimals as the spacing needs, so labels are exact and evenly
/// spaced at any zoom.
public struct FrequencyTicks: Equatable, Sendable {
    public struct Tick: Equatable, Sendable {
        public var frequency: Double
        /// Nil for a grid line without a label.
        public var label: String?
    }

    /// Hertz between labels.
    public let step: Double
    public let ticks: [Tick]

    /// Ticks across `visible` with at most `maximumLabels` labels and the
    /// space between labels split by lighter grid lines.
    public init(visible: ClosedRange<Double>, maximumLabels: Int) {
        let width = visible.upperBound - visible.lowerBound
        guard width > 0, width.isFinite, maximumLabels > 0 else {
            step = 0
            ticks = []
            return
        }
        let raw = width / Double(maximumLabels)
        let decade = pow(10, floor(log10(raw)))
        let multiple = [1.0, 2, 5, 10].first { $0 * decade >= raw * (1 - 1e-9) } ?? 10
        let step = multiple * decade
        self.step = step
        let parts = multiple == 2 ? 2 : 5
        let minor = step / Double(parts)

        let largest = max(abs(visible.lowerBound), abs(visible.upperBound))
        let (divisor, unit): (Double, String)
        switch largest {
        case 1e9...: (divisor, unit) = (1e9, "GHz")
        case 1e6...: (divisor, unit) = (1e6, "MHz")
        case 1e3...: (divisor, unit) = (1e3, "kHz")
        default: (divisor, unit) = (1, "Hz")
        }
        let decimals = max(Int((-log10(step / divisor) - 1e-9).rounded(.up)), 0)

        var ticks: [Tick] = []
        var index = Int((visible.lowerBound / minor - 1e-9).rounded(.up))
        while Double(index) * minor <= visible.upperBound + 1e-9 * minor {
            let frequency = Double(index) * minor
            let labelled = index % parts == 0
            ticks.append(Tick(frequency: frequency,
                              label: labelled ? String(format: "%.\(decimals)f", frequency / divisor) + " " + unit : nil))
            index += 1
        }
        self.ticks = ticks
    }
}
