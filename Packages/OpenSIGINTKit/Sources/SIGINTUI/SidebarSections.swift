// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore

/// The sidebar's sections. Each can fold down to one header line that
/// still shows its key values (`StationController.summary(for:)`).
public enum SidebarSection: String, CaseIterable, Sendable, Hashable {
    case source, receiver, audio, memories, lists, antenna, display, analysisBand, history, events, propagation, recording

    public var title: String {
        switch self {
        case .source: return "Source"
        case .receiver: return "Receiver"
        case .audio: return "Listen"
        case .memories: return "Memories"
        case .lists: return "Lists"
        case .antenna: return "Antenna"
        case .display: return "Display"
        case .analysisBand: return "Analysis band"
        case .history: return "Signal & Waterfall Buffer"
        case .events: return "Detections"
        case .propagation: return "Propagation"
        case .recording: return "Recordings"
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
            return audio.mode.name + " " + vfo + (audio.muted ? " · muted" : "")
        case .memories:
            if let memory = memories.current {
                return (memory.number > 0 ? memory.label + " " : "") + memory.station.name
            }
            return memories.book.memories.isEmpty ? "None" : "\(memories.book.memories.count)"
        case .lists:
            return memories.book.lists.isEmpty ? "None" : "\(memories.book.lists.count)"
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
            // How far back each goes; the title leaves room for little more.
            let raw = captureRate > 0 ? min(historySettings.iqSeconds, iqReach) : historySettings.iqSeconds
            let reach: String = raw >= 60 ? String(format: "%.0f min", raw / 60) : String(format: "%.0f s", raw)
            return historySettings.depth.name + " · raw " + reach
        case .events:
            return "\(shownEvents.count)"
        case .propagation:
            return propagationSummary
        case .recording:
            return isRecording ? "Recording " + RecordingLabel.clock(recordingSeconds) : sessionRecordings.summary
        }
    }

    /// "Kp 2.33 · C1.4 · MUF 21.3 MHz", or "Off".
    var propagationSummary: String {
        guard propagation.settings.enabled else { return "Off" }
        let c = propagation.conditions(at: Date())
        var parts: [String] = []
        if let kp = c.kp { parts.append(String(format: "Kp %.2f", kp.kp)) }
        if let name = c.xray?.flareClass { parts.append(name) }
        if let muf = c.ionosonde?.mufD { parts.append(String(format: "MUF %.1f MHz", muf)) }
        return parts.isEmpty ? "No data yet" : parts.joined(separator: " · ")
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
