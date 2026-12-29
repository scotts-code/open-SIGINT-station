// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

/// Color maps for the waterfall: each turns a level between the display
/// floor (0) and ceiling (1) into a color.
///
/// Every map is defined by a few color stops and linear interpolation in
/// sRGB, written for this project. "Perceptual" follows the look of
/// viridis (van der Walt and Smith, matplotlib, 2015, CC0): dark blue to
/// yellow with lightness rising steadily, so equal steps in dB look equal
/// and it reads in greyscale and for most color-blind viewers.
public enum ColorMap: String, CaseIterable, Identifiable, Sendable, Codable {
    /// Black, blue, cyan, yellow, red, white: the traditional SDR waterfall.
    case classic
    case perceptual
    case grayscale
    /// Black, red, yellow, white.
    case heat

    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .classic: return "Classic"
        case .perceptual: return "Perceptual"
        case .grayscale: return "Greyscale"
        case .heat: return "Heat"
        }
    }

    /// An sRGB color, components 0 to 1.
    public struct Color: Equatable, Sendable {
        public var red: Double
        public var green: Double
        public var blue: Double

        public init(_ red: Double, _ green: Double, _ blue: Double) {
            self.red = red
            self.green = green
            self.blue = blue
        }

        /// Relative luminance (ITU-R BT.709 weights), for checks.
        public var luminance: Double { 0.2126 * red + 0.7152 * green + 0.0722 * blue }
    }

    /// Positions (0 to 1, increasing) and colors.
    public var stops: [(position: Double, color: Color)] {
        switch self {
        case .classic:
            return [
                (0.00, Color(0.00, 0.00, 0.00)), (0.20, Color(0.00, 0.00, 0.55)),
                (0.40, Color(0.00, 0.60, 0.90)), (0.60, Color(0.95, 0.90, 0.10)),
                (0.80, Color(0.90, 0.15, 0.05)), (1.00, Color(1.00, 1.00, 1.00)),
            ]
        case .perceptual:
            return [
                (0.00, Color(0.27, 0.00, 0.33)), (0.25, Color(0.23, 0.32, 0.55)),
                (0.50, Color(0.13, 0.57, 0.55)), (0.75, Color(0.37, 0.79, 0.38)),
                (1.00, Color(0.99, 0.91, 0.14)),
            ]
        case .grayscale:
            return [(0, Color(0, 0, 0)), (1, Color(1, 1, 1))]
        case .heat:
            return [
                (0.00, Color(0.00, 0.00, 0.00)), (0.40, Color(0.75, 0.05, 0.00)),
                (0.75, Color(1.00, 0.80, 0.00)), (1.00, Color(1.00, 1.00, 1.00)),
            ]
        }
    }

    /// The color at `level` (clamped to 0 to 1).
    public func color(at level: Double) -> Color {
        let stops = self.stops
        let t = min(max(level, 0), 1)
        guard let upper = stops.firstIndex(where: { $0.position >= t }), upper > 0 else { return stops[0].color }
        let (p0, c0) = stops[upper - 1]
        let (p1, c1) = stops[upper]
        let f = p1 > p0 ? (t - p0) / (p1 - p0) : 0
        return Color(c0.red + (c1.red - c0.red) * f, c0.green + (c1.green - c0.green) * f, c0.blue + (c1.blue - c0.blue) * f)
    }

    /// A lookup table of `size` RGBA8 entries, floor first, for a GPU texture.
    public func rgbaTable(size: Int = 256) -> [UInt8] {
        var table: [UInt8] = []
        table.reserveCapacity(4 * size)
        for i in 0 ..< size {
            let color = self.color(at: size > 1 ? Double(i) / Double(size - 1) : 0)
            table.append(UInt8((color.red * 255).rounded()))
            table.append(UInt8((color.green * 255).rounded()))
            table.append(UInt8((color.blue * 255).rounded()))
            table.append(255)
        }
        return table
    }
}
