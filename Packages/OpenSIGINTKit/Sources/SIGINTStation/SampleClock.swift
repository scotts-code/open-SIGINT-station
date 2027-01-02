// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

/// Tells when a sample was received, by counting samples.
///
/// Counting gives times as even as the receiver's own clock, where the time
/// a block or a waterfall line turned up depends on how busy the computer
/// was. What counting can't know is where it began and how far the
/// receiver's clock is off, so it is steered, slowly, towards observations:
/// "this sample was here at that time".
///
/// Times are in seconds, on whatever clock the observations use.
public struct SampleClock: Sendable {
    /// Further off than this, it starts over at the observation: the Mac
    /// slept, a recording was paused, or the clock was set.
    static let maximumError = 0.25
    /// Most it is steered, in seconds per second of samples. Far more than
    /// any receiver's clock is off, and too little to notice between lines.
    static let steering = 0.002
    /// Times never go back, unless by more than this: a clock set back.
    static let clockChange = 5.0

    private var last: (index: Int, time: Double, rate: Double)?

    public init() {}

    /// When sample `index` was received. Ask in the order of the samples.
    /// - Parameters:
    ///   - rate: samples per second of clock time.
    ///   - seen: a sample near it, and a time at which it was there.
    public mutating func time(ofSample index: Int, rate: Double, seen: (index: Int, time: Double)) -> Double {
        guard rate > 0 else { return seen.time }
        let observed = seen.time + Double(index - seen.index) / rate
        guard let last else {
            self.last = (index, observed, rate)
            return observed
        }
        var time = observed
        if last.rate == rate, index >= last.index {
            let elapsed = Double(index - last.index) / rate
            let counted = last.time + elapsed
            let error = observed - counted
            if abs(error) <= Self.maximumError {
                let most = Self.steering * elapsed
                time = counted + min(max(error, -most), most)
            }
        }
        if time < last.time, last.time - time < Self.clockChange { time = last.time }
        self.last = (index, time, rate)
        return time
    }
}
