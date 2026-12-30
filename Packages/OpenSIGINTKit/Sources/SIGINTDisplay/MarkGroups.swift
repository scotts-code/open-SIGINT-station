// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

/// Marks down the waterfall that are too close together to label one by one.
public struct MarkGroup: Equatable, Sendable {
    /// Indices into the marks given, from the top of the display down.
    public var members: [Int]
    /// The first and last mark's place.
    public var top: Double
    public var bottom: Double

    /// Groups marks at `places` (points down the display) wherever one is
    /// less than `gap` from the next.
    public static func groups(at places: [Double], gap: Double) -> [MarkGroup] {
        var groups: [MarkGroup] = []
        for index in places.indices.sorted(by: { (places[$0], $0) < (places[$1], $1) }) {
            let place = places[index]
            if let last = groups.last, place - last.bottom < gap {
                groups[groups.count - 1].members.append(index)
                groups[groups.count - 1].bottom = place
            } else {
                groups.append(MarkGroup(members: [index], top: place, bottom: place))
            }
        }
        return groups
    }
}
