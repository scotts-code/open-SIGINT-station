// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTDisplay

/// What a scheduled Scan session asks the scanner for.
public struct MonitorScanRequest: Sendable, Equatable {
    public var sessionID: UUID
    /// The range to scan; nil scans the plan set up in the Scan window.
    public var lowerHz: Double?
    public var upperHz: Double?
    public var end: Date
}

/// A scheduled session running now.
public struct MonitorSessionState: Sendable, Equatable, Identifiable {
    public var occurrence: ScheduleOccurrence
    public var name: String
    public var action: MonitorAction
    public var startedAt: Date
    public var notes: [String] = []
    /// Where the receiver was tuned before the session retuned it.
    var previousCenterHz: Double?
    /// The VFO then: the retune can move it.
    var previousVFOHz: Double?
    var returnAfter = true
    var summaryAtEnd = true
    /// Record sessions: waiting for the stream, recording, or done.
    var wantsRecording = false
    public internal(set) var recording: URL?
    var scan: MonitorScanRequest?
    /// The session opened the receiver, so it closes it at the end.
    var openedReceiver = false

    public var id: UUID { occurrence.scheduleID }
}

/// The receiver, as a scheduled session needs to know it.
package struct MonitorReceiverState: Sendable, Equatable {
    /// A receiver is open (it may not be running yet).
    package var isOpen: Bool
    /// Its signal is arriving, so a recording can start.
    package var isReceiving: Bool
    package var name: String?
    package var centerFrequencyHz: Double?
    package var vfoHz: Double

    package init(isOpen: Bool, isReceiving: Bool, name: String? = nil, centerFrequencyHz: Double? = nil, vfoHz: Double = 0) {
        self.isOpen = isOpen
        self.isReceiving = isReceiving
        self.name = name
        self.centerFrequencyHz = centerFrequencyHz
        self.vfoHz = vfoHz
    }
}

/// How starting a session's recording went.
package enum MonitorRecordingStart: Sendable, Equatable {
    /// One was already running, and the session leaves it alone.
    case alreadyRunning
    /// `folderProblem` says why it is not in the folder the user chose.
    case started(URL, folderProblem: String?)
    case failed(String)
}

/// How starting a session's scan went.
package enum MonitorScanStart: Sendable, Equatable {
    case started
    case failed(String?)
}

/// The slots carriers come on in, for the missed slot rules.
package struct MonitorSlots: Sendable, Equatable {
    /// The time of the newest line; nil before the first.
    package var time: Double?
    package var slots: [CarrierSlot]
    /// The slots with a carrier on now.
    package var on: Set<Int>

    package init(time: Double?, slots: [CarrierSlot], on: Set<Int>) {
        self.time = time
        self.slots = slots
        self.on = on
    }
}

/// What monitoring asks of the station it runs on. In the app the station
/// controller answers; in tests a stand-in does.
@MainActor
package protocol MonitorStation: AnyObject {
    var monitorReceiver: MonitorReceiverState { get }
    /// Ends other work that has the receiver to itself, such as a self-test.
    func prepareForScheduledSession()
    /// Opens the receiver used last; false when it can't.
    func openReceiverForScheduledSession() -> Bool
    func closeAfterScheduledSession()
    func tune(to frequency: Double)
    /// Puts the VFO back after the receiver is tuned back.
    func returnVFO(to frequency: Double)

    func startScheduledRecording() -> MonitorRecordingStart
    /// Stops this recording, if it is the one running.
    func stopScheduledRecording(_ url: URL)
    func startScheduledScan(_ request: MonitorScanRequest) -> MonitorScanStart
    func stopScheduledScan(_ request: MonitorScanRequest)
    /// Saves a background survey of the last `seconds` seconds.
    func saveScheduledSurvey(name: String, seconds: Double)

    /// How many carriers are on now.
    var carriersOn: Int { get }
    /// Nil when nothing is open or playing.
    var monitorSlots: MonitorSlots? { get }
    func carrierRecords(from start: Double, to end: Double) -> [CarrierRecord]

    func log(_ text: String)
    /// Shows a problem in the window.
    func showMonitorProblem(_ text: String)
    /// Posts a notification.
    func notify(_ alert: MonitorAlert, sound: Bool)
    /// Where reports go, after looking again whether the folder is there.
    func checkedReportsDirectory() -> URL
    /// `MonitorRunner.wantsAwake` may have changed.
    func monitorWakeChanged()
}
