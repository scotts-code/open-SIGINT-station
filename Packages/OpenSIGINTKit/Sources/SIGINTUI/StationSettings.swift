// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTCore

/// The tabs of the Settings window (app menu > Settings…, ⌘,).
///
/// What belongs there: choices made once. What is changed while watching a
/// signal (gain, FFT size, colors, thresholds) stays in the main window.
public enum SettingsTab: String, CaseIterable, Identifiable, Sendable {
    case general, receivers, files, display, decoders, online

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .general: return "General"
        case .receivers: return "Receivers"
        case .files: return "Files"
        case .display: return "Display"
        case .decoders: return "Decoders"
        case .online: return "Online Data"
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .receivers: return "antenna.radiowaves.left.and.right"
        case .files: return "folder"
        case .display: return "waveform"
        case .decoders: return "text.bubble"
        case .online: return "globe"
        }
    }
}

extension StationController {
    func setTimer(_ timer: StationTimer, shown: Bool) {
        if shown { visibleTimers.insert(timer) } else { visibleTimers.remove(timer) }
    }

    /// Choices for the most disk saved carrier data may take, MB, with the
    /// limit in use among them: older versions set it with a slider.
    var carrierLimitChoices: [Double] {
        let usual: [Double] = [500, 1_000, 2_000, 5_000, 10_000, 20_000, 50_000]
        return Set(usual + [historySettings.carrierStorageLimitMB]).sorted()
    }

    /// "2 GB", "500 MB".
    static func carrierLimitText(_ megabytes: Double) -> String {
        megabytes >= 1_000 ? String(format: "%.3g GB", megabytes / 1_000) : String(format: "%.0f MB", megabytes)
    }

    /// "Not decoded, recorded or listened to.", by what the policy blocks.
    var privateBandsText: String {
        switch (privacyPolicy.blocksRecording, privacyPolicy.blocksListening) {
        case (true, true): return "Not decoded, recorded or listened to."
        case (true, false): return "Not decoded or recorded."
        case (false, true): return "Not decoded or listened to."
        case (false, false): return "Not decoded."
        }
    }

    /// "617 to 698 MHz".
    static func rangeText(_ band: BlockedBand) -> String {
        String(format: "%g to %g MHz", band.lowerHz / 1e6, band.upperHz / 1e6)
    }

    /// "Macintosh HD: 812 GB available", once the drive has been read.
    var saveFolderDriveText: String? {
        guard let drive = saveFolder.drive else { return nil }
        return "\(drive.name ?? "This drive"): \(SessionRecordings.size(Int64(max(drive.free, 0)))) available"
    }

    /// "Room for about 3 h 49 min of recording at 2 MS/s", once the drive
    /// has been read.
    var saveFolderRoomText: String? {
        guard let drive = saveFolder.drive else { return nil }
        let rate = displayedSettings?.sampleRate ?? 2e6
        let room = drive.recordingTime(sampleRate: rate)
        return "Room for \(StorageCheck.length(room.seconds)) of recording at \(FrequencyFormatting.sampleRate(rate))"
    }
}
#endif
