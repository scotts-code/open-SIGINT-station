// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import SIGINTCore

/// The sidebar's sections. Each can fold down to one header line that
/// still shows its key values (`StationController.summary(for:)`).
public enum SidebarSection: String, CaseIterable, Sendable, Hashable {
    case source, receiver, audio, antenna, display, analysisBand, history, events, recording

    public var title: String {
        switch self {
        case .source: return "Source"
        case .receiver: return "Receiver"
        case .audio: return "Audio"
        case .antenna: return "Antenna"
        case .display: return "Display"
        case .analysisBand: return "Analysis band"
        case .history: return "History"
        case .events: return "Events"
        case .recording: return "Recording"
        }
    }
}

extension StationController {
    /// Key values for a folded section's header, or nil when there is
    /// nothing worth showing.
    public func summary(for section: SidebarSection) -> String? {
        switch section {
        case .source:
            return sourceName ?? "None"
        case .receiver:
            guard let settings = displayedSettings else { return nil }
            var parts: [String] = [FrequencyFormatting.string(hertz: settings.centerFrequencyHz, decimals: 3),
                                   FrequencyFormatting.sampleRate(settings.sampleRate)]
            if let input = settings.inputName { parts.append(input) }
            return parts.joined(separator: " · ")
        case .audio:
            guard audio.enabled else { return "Off" }
            let demod = audio.demod
            let vfo: String = FrequencyFormatting.string(hertz: demod.vfoFrequency, decimals: 3)
            return demod.mode.name + " " + vfo + (audio.muted ? " · muted" : "")
        case .antenna:
            return activeAntenna?.name ?? "None"
        case .display:
            let range: String = waterfall.autoScale
                ? "auto range"
                : String(format: "%.0f to %.0f dB", waterfall.scale.floorDB, waterfall.scale.ceilingDB)
            return "FFT \(waterfall.fftSize) · " + range
        case .analysisBand:
            switch analysisBand.mode {
            case .auto:
                return "Auto (whole capture)"
            case .manual(let lower, let upper):
                let low: String = FrequencyFormatting.string(hertz: lower, decimals: 3)
                let high: String = FrequencyFormatting.string(hertz: upper, decimals: 3)
                return low + " to " + high
            }
        case .history:
            return historySettings.depth.name + (historyAnchor == nil ? " · live" : " · scrolled back")
        case .events:
            return "\(shownEvents.count)"
        case .recording:
            return isRecording ? String(format: "Recording %.0f s", recordingSeconds) : nil
        }
    }

    public func isCollapsed(_ section: SidebarSection) -> Bool { collapsedSections.contains(section) }

    public func toggleCollapsed(_ section: SidebarSection) {
        if collapsedSections.contains(section) {
            collapsedSections.remove(section)
        } else {
            collapsedSections.insert(section)
        }
    }

    /// Folds every section, or opens them all.
    public func setAllCollapsed(_ collapsed: Bool) {
        collapsedSections = collapsed ? Set(SidebarSection.allCases) : []
    }
}
