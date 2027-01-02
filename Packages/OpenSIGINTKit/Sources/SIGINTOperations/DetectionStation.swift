// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
import SIGINTDisplay
import SIGINTSources
import SIGINTStation

/// How events and carriers are found, and which get their signal saved.
public struct DetectionSettings: Sendable, Equatable {
    /// Event detection as a whole. Off: the detector does no work at all.
    public var enabled = true
    public var detectImpulses = true
    public var detectCarriers = true
    public var impulseThresholdDB: Float = 3
    public var carrierThresholdDB: Float = 10
    public var carrierSeconds: Double = 1
    public var carrierMinimumBandwidthHz: Double = 0
    /// Signal-free frequency segments to watch for impulses; empty watches
    /// the whole band.
    public var zones: [ClosedRange<Double>] = []

    /// The carrier inventory, and how carriers are found and remembered.
    public var inventoryEnabled = true
    public var carriers = CarrierSettings()

    /// Save the raw signal around each event of these kinds.
    public var saveEvents = false
    public var saveKinds: Set<SpectrumEventKind> = [.impulse]
    public var saveSecondsBefore: Double = 2
    public var saveSecondsAfter: Double = 2
    /// Which carriers get their data saved automatically.
    public var carrierSaveRules: [CarrierSaveRule] = []
    /// Most disk the saved carrier data may take; the oldest files go first.
    public var carrierStorageLimitMB: Double = 2_000

    /// Most automatic saves in any hour, so a storm of impulses cannot fill
    /// the disk. Events and carriers count apart.
    public static let maximumSavesPerHour = 60

    public init() {}
}

/// Raw signal held in memory, to be read from any thread.
package protocol BufferedSignal: Sendable {
    /// Sample indices held on a tuner (oldest to just past the newest).
    func sampleRange(channel: Int) -> Range<Int>?
    func slice(channel: Int, range: Range<Int>) -> RollingIQBuffer.Slice?
    func timeAnchor(channel: Int, near index: Int) -> TimeAnchor?
}

extension SourceEngine: BufferedSignal {}

/// The newest waterfall line, as the detections need to know it.
package struct DetectionLine: Sendable, Equatable {
    package var number: Int
    /// Seconds since 2001-01-01.
    package var time: Double
    package var sampleIndex: Int
    package var sampleRate: Double

    package init(number: Int, time: Double, sampleIndex: Int, sampleRate: Double) {
        self.number = number
        self.time = time
        self.sampleIndex = sampleIndex
        self.sampleRate = sampleRate
    }
}

/// What finding, listing and saving events and carriers asks of the station
/// it runs on. In the app the station controller answers; in tests a
/// stand-in does.
@MainActor
package protocol DetectionStation: AnyObject {
    /// The tuner whose lines are sent.
    var displayedChannel: Int { get }
    var bufferedSignal: any BufferedSignal { get }
    /// Nil before the first line.
    var newestDetectionLine: DetectionLine? { get }
    /// The oldest line still held: events before it are dropped.
    var oldestLineNumber: Int? { get }
    /// Samples in the recording being played; nil for a receiver.
    var playedSampleCount: Int? { get }
    /// Where a running scan is, for the carrier log.
    var scanRecordTag: CarrierScanContext? { get }

    /// A carrier came on, or was measured.
    func carrierChanged(_ carrier: TrackedCarrier, measured: Bool)

    /// The settings a raw signal is saved with.
    func recordingContext(sampleRate: Double) -> RecordingContext
    /// A name for the raw signal around an event, in a folder that exists.
    func newEventURL(prefix: String) throws -> URL
    /// Where carrier data goes.
    var carrierDataDirectory: URL { get }
    /// Looks again whether the folder the user chose is there.
    func checkSaveFolder()
    /// The waterfall around a carrier as a PNG picture; nil when none of it
    /// is held.
    func waterfallPicture(frequency: ClosedRange<Double>, time: ClosedRange<Double>) -> Data?

    func log(_ text: String)
    /// Shows a problem in the window.
    func showDetectionProblem(_ text: String)
}
