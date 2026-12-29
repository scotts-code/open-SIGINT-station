// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Sliding the display sideways: a zoomed view moves inside what the
/// receiver already captures, and the receiver is retuned only by as much as
/// the view goes past the edge of the clean part of the capture. At full
/// span there is no room to move, so every slide retunes.
public struct ViewSlide: Equatable, Sendable {
    /// The receiver's new center frequency, hertz.
    public let receiverCenter: Double
    /// The middle of the view, hertz from the receiver's center.
    public let viewOffset: Double

    /// - Parameters:
    ///   - target: where the middle of the view should end up.
    ///   - receiverCenter: the receiver's center now.
    ///   - viewOffset: the middle of the view now, from that center. A view
    ///     already past the clean part may stay as far out as it is.
    ///   - viewWidth: hertz on screen.
    ///   - usableWidth: hertz of the capture clear of its filter's edges.
    public init(target: Double, receiverCenter: Double, viewOffset: Double, viewWidth: Double, usableWidth: Double) {
        let room = max((usableWidth - viewWidth) / 2, 0)
        let wanted = target - receiverCenter
        let offset = min(max(wanted, min(-room, viewOffset)), max(room, viewOffset))
        self.viewOffset = offset
        // Exactly the old center when nothing goes past the edge.
        self.receiverCenter = offset == wanted ? receiverCenter : target - offset
    }
}
