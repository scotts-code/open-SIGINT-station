// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

/// Rows of the waterfall's picture that are ready to go to the graphics
/// chip with the next frame.
///
/// The chip may still be drawing earlier frames from the rows it holds, so
/// they are not written over directly: the new rows are copied by the chip
/// itself, in turn, just before it draws the frame that needs them.
public struct WaterfallRowStage: Sendable {
    /// Values in each row.
    public let columns: Int
    /// Where each part of `values` goes: a row is in here once.
    public private(set) var rows: [Int] = []
    /// The rows' values one after another, in the order of `rows`.
    public private(set) var values: [Float] = []
    private var places: [Int: Int] = [:]

    public init(columns: Int) { self.columns = max(columns, 0) }

    public var isEmpty: Bool { rows.isEmpty }

    /// Puts `newValues` in line for `row`, in place of any already waiting
    /// for it. Values beyond `columns` are left out; too few are refused.
    public mutating func put(_ newValues: [Float], row: Int) {
        guard columns > 0, newValues.count >= columns else { return }
        if let place = places[row] {
            let start = place * columns
            values.replaceSubrange(start ..< start + columns, with: newValues[..<columns])
        } else {
            places[row] = rows.count
            rows.append(row)
            values.append(contentsOf: newValues[..<columns])
        }
    }

    /// Empties it, once a frame has taken the rows.
    public mutating func removeAll() {
        rows.removeAll(keepingCapacity: true)
        values.removeAll(keepingCapacity: true)
        places.removeAll(keepingCapacity: true)
    }
}
