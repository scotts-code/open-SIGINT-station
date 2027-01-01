// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore

/// The sidebar's tabs. **The whole layout is here**: which sections each tab
/// shows, in order. To move a section, move it in `sections`; for one long
/// list, give a single tab every section.
public enum SidebarTab: String, CaseIterable, Identifiable, Sendable, Hashable {
    case radio, view, signals

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .radio: return "Radio"
        case .view: return "View"
        case .signals: return "Signals"
        }
    }

    public var help: String {
        "\(title): " + sections.map(\.title).joined(separator: ", ")
    }

    public var sections: [SidebarSection] {
        switch self {
        case .radio: return [.source, .receiver, .audio, .memories, .lists, .propagation]
        case .view: return [.display, .waterfall]
        case .signals: return [.analysisBand, .events, .recording]
        }
    }
}

/// The sidebar's sections. Each can fold down to one header line that
/// still shows its key values (`StationController.summary(for:)`). Saved
/// sessions name a folded section by its raw value, so those stay as they
/// are when a title changes.
public enum SidebarSection: String, CaseIterable, Sendable, Hashable {
    case source, receiver, audio, memories, lists, display, waterfall, analysisBand, events, recording, propagation

    public var title: String {
        switch self {
        case .source: return "Source"
        case .receiver: return "Receiver"
        case .audio: return "Listen"
        case .memories: return "Memories"
        case .lists: return "Lists"
        case .display: return "Spectrum"
        case .waterfall: return "Waterfall"
        case .analysisBand: return "Analysis"
        case .events: return "Detections"
        case .propagation: return "Propagation"
        case .recording: return "Raw Signal"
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
        case .display:
            return "FFT \(waterfall.fftSize) · " + waterfall.window.name
        case .waterfall:
            return historySettings.depth.name + String(format: " · %.0f lines/s", waterfall.rowsPerSecond)
        case .analysisBand:
            switch analysisBand.mode {
            case .auto:
                return "Auto (whole capture)"
            case .manual(let lower, let upper):
                let low: String = FrequencyFormatting.string(hertz: lower, decimals: 3)
                let high: String = FrequencyFormatting.string(hertz: upper, decimals: 3)
                return low + " to " + high
            }
        case .events:
            return "\(shownEvents.count)"
        case .propagation:
            return propagationSummary
        case .recording:
            return isRecording ? "Recording " + RecordingLabel.clock(recordingSeconds) : rawSignalSummary
        }
    }

    /// How far back the raw I/Q goes, and what was recorded: "raw 30 s · 3
    /// this session, 1.2 GB".
    var rawSignalSummary: String {
        let raw = captureRate > 0 ? min(historySettings.iqSeconds, iqReach) : historySettings.iqSeconds
        let reach: String = raw >= 60 ? String(format: "raw %.0f min", raw / 60) : String(format: "raw %.0f s", raw)
        return [reach, sessionRecordings.summary].compactMap { $0 }.joined(separator: " · ")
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
