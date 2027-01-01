// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(Observation)
import Foundation
import SIGINTAudio
import SIGINTCore
import SIGINTDisplay
import SIGINTHackRF
import SIGINTProfiles
import SIGINTSDRplay

/// The groups of settings that go back to their defaults together, as the
/// sidebar and the settings popovers show them.
public enum SettingArea: String, CaseIterable, Identifiable, Sendable {
    case listen, receiver, display, waterfall, detection, carriers

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .listen: return "Listen"
        case .receiver: return "Receiver"
        case .display: return "Spectrum"
        case .waterfall: return "Waterfall"
        case .detection: return "Event detection"
        case .carriers: return "Carrier tracking"
        }
    }
}

/// One setting that is not at its default: what it is now, what it would go
/// back to, and how.
public struct ChangedSetting: Identifiable {
    public let id: String
    public let area: SettingArea
    public let name: String
    public let current: String
    public let standard: String
    let reset: (inout ResettableSettings) -> Void

    /// "Filter (NFM): 25.0 kHz, default 12.5 kHz".
    public var summary: String { "\(name): \(current), default \(standard)" }
}

/// Copies of everything a reset can change. A reset edits the copies and
/// assigns each part once, so ten changed settings make one change to the
/// display, not ten.
struct ResettableSettings {
    var audio: AudioSettings
    var waterfall: WaterfallSettings
    var history: HistorySettings
    var receiver: ReceiverSettings?
    var zoomSpan: Double?
    var snapClicks: Bool
}

/// Reset to defaults.
///
/// Only settings that shape what is seen, heard or detected are here. Left
/// alone on purpose: where the station is tuned (frequency, mode, band, zoom,
/// analysis band), the volume, mute and output, the antenna input, sample
/// rate and DC power on the antenna line (they match what is plugged in),
/// memory and disk sizes, automatic saving, and anything named or measured
/// (markers, zones, profiles, calibrations).
extension StationController {
    /// Every setting that is not at its default, in area order. In
    /// dual-tuner mode the receiver settings are the shown tuner's.
    public var changedSettings: [ChangedSetting] {
        var list = ChangedSettingList()
        addListenChanges(to: &list)
        addReceiverChanges(to: &list)
        addSpectrumChanges(to: &list)
        addWaterfallChanges(to: &list)
        addDetectionChanges(to: &list)
        addCarrierChanges(to: &list)
        return list.items
    }

    public func changedSettings(in area: SettingArea) -> [ChangedSetting] {
        var list = ChangedSettingList()
        switch area {
        case .listen: addListenChanges(to: &list)
        case .receiver: addReceiverChanges(to: &list)
        case .display: addSpectrumChanges(to: &list)
        case .waterfall: addWaterfallChanges(to: &list)
        case .detection: addDetectionChanges(to: &list)
        case .carriers: addCarrierChanges(to: &list)
        }
        return list.items
    }

    /// Puts every setting of `area` back to its default.
    public func resetToDefaults(_ area: SettingArea) {
        resetToDefaults(changedSettings(in: area))
    }

    /// Puts `changes` back to their defaults. The system log keeps the old
    /// values, so a setting reset by mistake can be set again.
    public func resetToDefaults(_ changes: [ChangedSetting]) {
        guard !changes.isEmpty else { return }
        let old = resettableSettings
        var new = old
        for change in changes { change.reset(&new) }
        log("Reset to defaults: " + changes.map { "\($0.name) \($0.standard) (was \($0.current))" }.joined(separator: "; "))
        if new.audio != old.audio { audio = new.audio }
        if new.waterfall != old.waterfall { waterfall = new.waterfall }
        if new.history != old.history { historySettings = new.history }
        if new.zoomSpan != old.zoomSpan { listenZoom.span = new.zoomSpan }
        if new.snapClicks != old.snapClicks { listenZoom.snapClicks = new.snapClicks }
        if let receiver = new.receiver, receiver != old.receiver {
            updateSettings(forChannel: resetChannel) { $0 = receiver }
            refreshCalibration()
        }
    }

    /// The filter is at the nominal width for the mode.
    public var isFilterAtDefault: Bool { audio.digital != nil || audio.demod.bandwidth == audio.demod.mode.defaultBandwidth }

    /// Puts the filter back to the nominal width for the mode (12.5 kHz for
    /// NFM, 180 kHz for WFM), without touching the frequency.
    public func resetFilterWidth() {
        setFilterWidth(audio.demod.mode.defaultBandwidth)
    }

    /// "12.5 kHz": the mode's nominal filter width.
    public var defaultFilterText: String { Self.widthText(audio.demod.mode.defaultBandwidth) }

    // MARK: What differs

    private var resetChannel: Int { min(displayedChannel, max(channelSettings.count - 1, 0)) }

    private var resettableSettings: ResettableSettings {
        ResettableSettings(audio: audio, waterfall: waterfall, history: historySettings, receiver: settings(forChannel: resetChannel),
                           zoomSpan: listenZoom.span, snapClicks: listenZoom.snapClicks)
    }

    private static func widthText(_ hertz: Double) -> String { FrequencyFormatting.compact(hertz: hertz) }
    private static func onOff(_ on: Bool) -> String { on ? "on" : "off" }

    private func addListenChanges(to list: inout ChangedSettingList) {
        let demod = audio.demod
        let standard = DemodSettings(mode: demod.mode)
        list.add(.listen, "listen.filter", "Filter (\(demod.mode.name))", demod.bandwidth, standard.bandwidth, Self.widthText) {
            $0.audio.demod.bandwidth = standard.bandwidth
        }
        // Each mode remembers its own width; those come back on the next
        // mode change, so they count too.
        for mode in DemodMode.allCases where mode != demod.mode {
            guard let width = audio.bandwidths[mode] else { continue }
            list.add(.listen, "listen.filter.\(mode.rawValue)", "Filter (\(mode.name))", width, mode.defaultBandwidth, Self.widthText) {
                $0.audio.bandwidths[mode] = nil
            }
        }
        list.add(.listen, "listen.squelch", "Squelch", demod.squelchDB, standard.squelchDB,
                 { (level: Double?) -> String in level.map { String(format: "%.0f dB", $0) } ?? "off" }) {
            $0.audio.demod.squelchDB = standard.squelchDB
        }
        list.add(.listen, "listen.toneSquelch", "Tone squelch", demod.toneSquelchHz, standard.toneSquelchHz,
                 { (tone: Double?) -> String in tone.map { String(format: "%.1f Hz", $0) } ?? "off" }) {
            $0.audio.demod.toneSquelchHz = standard.toneSquelchHz
        }
        list.add(.listen, "listen.agc", "AGC", demod.agc, standard.agc, { $0.name }) { $0.audio.demod.agc = standard.agc }
        list.add(.listen, "listen.blanker", "Noise blanker", audio.blankerDB, nil,
                 { (level: Double?) -> String in level.map { String(format: "%.0f dB", $0) } ?? "off" }) { $0.audio.blankerDB = nil }
        list.add(.listen, "listen.notch", "Automatic notch", audio.automaticNotch, false, Self.onOff) { $0.audio.automaticNotch = false }
        let notches = audio.placedNotches, usual = PlacedNotchUse()
        list.add(.listen, "listen.myNotches", "My Notches", notches.isOn, usual.isOn, Self.onOff) { $0.audio.placedNotches.isOn = usual.isOn }
        list.add(.listen, "listen.receiverLines", "Notch receiver’s own lines", notches.receiverLines, usual.receiverLines,
                 Self.onOff) { $0.audio.placedNotches.receiverLines = usual.receiverLines }
        list.add(.listen, "listen.notchDecoders", "Notches for live decoders", notches.decoders, usual.decoders,
                 Self.onOff) { $0.audio.placedNotches.decoders = usual.decoders }
        list.add(.listen, "listen.notchHidden", "Hide notches on the display", notches.hidden, usual.hidden,
                 Self.onOff) { $0.audio.placedNotches.hidden = usual.hidden }
        list.add(.listen, "listen.zoomSpan", "Listen Zoom span", listenZoom.span, nil,
                 { (span: Double?) -> String in span.map(Self.widthText) ?? "Auto" }) { $0.zoomSpan = nil }
        list.add(.listen, "listen.snapClicks", "Snap clicks", listenZoom.snapClicks, true, Self.onOff) { $0.snapClicks = true }
    }

    private func addReceiverChanges(to list: inout ChangedSettingList) {
        let channel = resetChannel
        guard let profile = receiver?.profile, let settings = settings(forChannel: channel),
              let standard = Self.startingSettings(for: profile).first else { return }
        let isHackRF = profile.id == ReceiverProfile.hackrfOne.id
        // Higher is less gain on an SDRplay, more on a HackRF.
        list.add(.receiver, "receiver.gain", isHackRF ? "Gain" : "IF gain", settings.gain, standard.gain,
                 { (gain: GainSetting) -> String in
                     if case .fixed(let dB) = gain { return String(format: isHackRF ? "%.0f dB" : "%.0f dB less", dB) }
                     return "Receiver AGC"
                 }) { $0.receiver?.gain = standard.gain }

        func addOption(_ option: String, _ name: String, _ text: @escaping (Double) -> String) {
            list.add(.receiver, "receiver." + option, name, settings.driverOptions?[option] ?? 0, 0, text) {
                $0.receiver?.driverOptions?[option] = 0
            }
        }
        let onOff: (Double) -> String = { Self.onOff($0 != 0) }
        addOption(SDRplayConfiguration.Option.lnaState, "LNA state") { String(format: "%.0f", $0) }
        addOption(HackRFConfiguration.Option.amp, "RF amp", onOff)
        for filter in switchableFilters(forChannel: channel) { addOption(filter.driverOption, filter.name, onOff) }
    }

    private func addSpectrumChanges(to list: inout ChangedSettingList) {
        let now = waterfall
        let standard = WaterfallSettings()
        list.add(.display, "display.fftSize", "FFT size", now.fftSize, standard.fftSize, { String($0) }) {
            $0.waterfall.fftSize = standard.fftSize
        }
        list.add(.display, "display.window", "Window", now.window, standard.window, { $0.name }) { $0.waterfall.window = standard.window }
        // Shown the way the slider does: 0 is off, higher is smoother.
        list.add(.display, "display.averaging", "Average", now.averaging, standard.averaging,
                 { (factor: Float) -> String in String(format: "%.2f", 1 - factor) }) { $0.waterfall.averaging = standard.averaging }
        list.add(.display, "display.zoomDetail", "Finer detail when zoomed", now.zoomDetail, standard.zoomDetail, Self.onOff) {
            $0.waterfall.zoomDetail = standard.zoomDetail
        }
        list.add(.display, "display.peakHold", "Peak hold", now.showPeakHold, standard.showPeakHold, Self.onOff) {
            $0.waterfall.showPeakHold = standard.showPeakHold
        }
        list.add(.display, "display.bandNames", "Band names", now.showBandNames, standard.showBandNames, Self.onOff) {
            $0.waterfall.showBandNames = standard.showBandNames
        }
        list.add(.display, "display.expectedModes", "Expected modes", now.showExpectedModes, standard.showExpectedModes, Self.onOff) {
            $0.waterfall.showExpectedModes = standard.showExpectedModes
        }
        list.add(.display, "display.channels", "Channels", now.showChannels, standard.showChannels, Self.onOff) {
            $0.waterfall.showChannels = standard.showChannels
        }
        list.add(.display, "display.mine", "My band plan entries", now.showMine, standard.showMine, Self.onOff) {
            $0.waterfall.showMine = standard.showMine
        }
        list.add(.display, "display.memories", "Memory bar", now.showMemories, standard.showMemories, Self.onOff) {
            $0.waterfall.showMemories = standard.showMemories
        }
        list.add(.display, "display.decoderMarks", "Decoder marks", now.showDecoderMarks, standard.showDecoderMarks, Self.onOff) {
            $0.waterfall.showDecoderMarks = standard.showDecoderMarks
        }
        list.add(.display, "display.bandPlanColors", "Band plan colors", now.bandPlanColors, standard.bandPlanColors, { $0.name }) {
            $0.waterfall.bandPlanColors = standard.bandPlanColors
        }
        list.add(.display, "display.snapMarkers", "Snap markers to peaks", now.snapMarkersToPeaks, standard.snapMarkersToPeaks, Self.onOff) {
            $0.waterfall.snapMarkersToPeaks = standard.snapMarkersToPeaks
        }
        list.add(.display, "display.markerBar", "Measurement bar", now.showMarkerBar, standard.showMarkerBar, Self.onOff) {
            $0.waterfall.showMarkerBar = standard.showMarkerBar
        }
    }

    private func addWaterfallChanges(to list: inout ChangedSettingList) {
        let now = waterfall
        let standard = WaterfallSettings()
        list.add(.waterfall, "display.colorMap", "Colors", now.colorMap, standard.colorMap, { $0.name }) {
            $0.waterfall.colorMap = standard.colorMap
        }
        list.add(.waterfall, "display.midtones", "Midtones", now.midtones, standard.midtones, ColorSettings.describe) {
            $0.waterfall.midtones = standard.midtones
        }
        // The floor and ceiling only matter while Auto range is off; turning
        // it on fits them again.
        let manual: String = String(format: "%.0f to %.0f dB", now.scale.floorDB, now.scale.ceilingDB)
        list.add(.waterfall, "display.range", "Range", now.autoScale, standard.autoScale,
                 { (auto: Bool) -> String in auto ? "Auto" : manual }) { $0.waterfall.autoScale = standard.autoScale }
        list.add(.waterfall, "display.rows", "Lines/s", now.rowsPerSecond, standard.rowsPerSecond, { String(format: "%.0f", $0) }) {
            $0.waterfall.rowsPerSecond = standard.rowsPerSecond
        }
        list.add(.waterfall, "display.follows", "History follows tuning", now.historyFollowsTuning, standard.historyFollowsTuning, Self.onOff) {
            $0.waterfall.historyFollowsTuning = standard.historyFollowsTuning
        }
    }

    private func addDetectionChanges(to list: inout ChangedSettingList) {
        let now = historySettings
        let standard = HistorySettings()
        func addSwitch(_ id: String, _ name: String, _ path: WritableKeyPath<HistorySettings, Bool>) {
            list.add(.detection, "detection." + id, name, now[keyPath: path], standard[keyPath: path], Self.onOff) {
                $0.history[keyPath: path] = standard[keyPath: path]
            }
        }
        addSwitch("enabled", "Detect events automatically", \.detectionEnabled)
        addSwitch("impulses", "Broadband impulses", \.detectImpulses)
        list.add(.detection, "detection.impulseThreshold", "Impulse rise above baseline", now.impulseThresholdDB, standard.impulseThresholdDB,
                 { String(format: "%.1f dB", $0) }) { $0.history.impulseThresholdDB = standard.impulseThresholdDB }
        addSwitch("carriers", "New carriers", \.detectCarriers)
        list.add(.detection, "detection.carrierThreshold", "New carrier above background", now.carrierThresholdDB, standard.carrierThresholdDB,
                 { String(format: "%.0f dB", $0) }) { $0.history.carrierThresholdDB = standard.carrierThresholdDB }
        list.add(.detection, "detection.carrierSeconds", "New carrier lasting at least", now.carrierSeconds, standard.carrierSeconds,
                 { String(format: "%.1f s", $0) }) { $0.history.carrierSeconds = standard.carrierSeconds }
        list.add(.detection, "detection.carrierWidth", "Narrowest new carrier", now.carrierMinimumBandwidthHz, standard.carrierMinimumBandwidthHz,
                 Self.narrowestText) { $0.history.carrierMinimumBandwidthHz = standard.carrierMinimumBandwidthHz }
        addSwitch("marks", "Event marks on the waterfall", \.showEventMarks)
        addSwitch("ticks", "Event ticks on the history bar", \.showHistoryTicks)
        addSwitch("annotations", "Recording annotations", \.showRecordingAnnotations)
    }

    private func addCarrierChanges(to list: inout ChangedSettingList) {
        let enabled = HistorySettings().inventoryEnabled
        list.add(.carriers, "carriers.enabled", "Track carriers", historySettings.inventoryEnabled, enabled, Self.onOff) {
            $0.history.inventoryEnabled = enabled
        }
        let now = historySettings.carrierSettings
        let standard = CarrierSettings()
        list.add(.carriers, "carriers.threshold", "Carrier above floor", now.thresholdDB, standard.thresholdDB,
                 { String(format: "%.0f dB", $0) }) { $0.history.carrierSettings.thresholdDB = standard.thresholdDB }
        list.add(.carriers, "carriers.on", "Carrier on at least", now.minimumOnSeconds, standard.minimumOnSeconds,
                 { String(format: "%.1f s", $0) }) { $0.history.carrierSettings.minimumOnSeconds = standard.minimumOnSeconds }
        list.add(.carriers, "carriers.off", "Carrier gone after", now.offSeconds, standard.offSeconds,
                 { String(format: "%.1f s", $0) }) { $0.history.carrierSettings.offSeconds = standard.offSeconds }
        list.add(.carriers, "carriers.width", "Narrowest carrier", now.minimumBandwidthHz, standard.minimumBandwidthHz,
                 Self.narrowestText) { $0.history.carrierSettings.minimumBandwidthHz = standard.minimumBandwidthHz }
        list.add(.carriers, "carriers.forget", "Forget a slot after", now.forgetAfterSeconds, standard.forgetAfterSeconds,
                 { $0 == 0 ? "never" : String(format: "%g h", $0 / 3_600) }) {
            $0.history.carrierSettings.forgetAfterSeconds = standard.forgetAfterSeconds
        }
    }

    private static func narrowestText(_ hertz: Double) -> String { hertz == 0 ? "any width" : widthText(hertz) }
}

/// Collects the settings that differ from their defaults.
struct ChangedSettingList {
    private(set) var items: [ChangedSetting] = []

    mutating func add<Value: Equatable>(_ area: SettingArea, _ id: String, _ name: String, _ current: Value, _ standard: Value,
                                        _ text: (Value) -> String, reset: @escaping (inout ResettableSettings) -> Void) {
        guard current != standard else { return }
        items.append(ChangedSetting(id: id, area: area, name: name, current: text(current), standard: text(standard), reset: reset))
    }
}
#endif
