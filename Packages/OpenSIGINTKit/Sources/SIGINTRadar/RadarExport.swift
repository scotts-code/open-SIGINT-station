// open-SIGINT-station
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import SIGINTCore
import SIGINTMeasure

/// Where an analyzed stretch of signal came from: what the exported files
/// need besides the measurements. It is taken when the analysis finishes, so
/// that exporting later, after the receiver was retuned or stopped, still
/// describes the analyzed signal.
public struct RadarExportContext: Sendable {
    /// Clock time of the first analyzed sample, when known.
    public var start: RecordTime?
    /// The analyzed samples in a recording; nil for live signals.
    public var recording: RecordingReference?
    /// The receiver's model, never a serial number.
    public var receiver: String?
    public var level: LevelReference?
    /// False when the capture center's radio frequency was unknown.
    public var frequencyIsAbsolute: Bool
    /// One observation id per emitter, so that exporting twice gives the
    /// same observations and not new ones.
    var observationIDs: [Int: UUID] = [:]

    public init(start: RecordTime? = nil, recording: RecordingReference? = nil, receiver: String? = nil,
                level: LevelReference? = nil, frequencyIsAbsolute: Bool = true, emitters: [RadarEmitter] = []) {
        self.start = start
        self.recording = recording
        self.receiver = receiver
        self.level = level
        self.frequencyIsAbsolute = frequencyIsAbsolute
        for emitter in emitters { observationIDs[emitter.id] = UUID() }
    }
}

public extension RadarAnalysis {
    /// The pulse table (requirement A-10): every pulse found, in time order.
    /// Pulses that joined no emitter are there too, without an emitter id.
    /// `name` is the CSV's file name.
    func pulseTable(name: String, context: RadarExportContext) -> PulseTable {
        struct Key: Hashable {
            var time: Double, width: Double, frequency: Double
            init(_ p: PulseDescriptor) { (time, width, frequency) = (p.timeOfArrival, p.pulseWidth, p.frequency) }
        }
        struct Member { var emitter: Int; var modulation: String?; var interval: Double? }

        var members: [Key: Member] = [:]
        for emitter in emitters {
            var modulation: [Int: String] = [:]
            for analyzed in emitter.intrapulse?.pulses ?? [] { modulation[analyzed.pulseIndex] = analyzed.verdict.name }
            var previous: Double?
            for (i, pulse) in emitter.pulses.enumerated() {
                members[Key(pulse)] = Member(emitter: emitter.id, modulation: modulation[i],
                                             interval: previous.map { pulse.timeOfArrival - $0 })
                previous = pulse.timeOfArrival
            }
        }
        let known = pulseUncertainties.count == pulses.count
        var rows: [PulseTableRow] = []
        rows.reserveCapacity(pulses.count)
        for (i, pulse) in pulses.enumerated() {
            let member = members[Key(pulse)]
            let dBm = context.level?.offset(pulse.frequency).map { $0 + pulse.amplitudeDBFS }
            rows.append(PulseTableRow(id: i + 1, emitterID: member?.emitter, pulse: pulse,
                                      uncertainty: known ? pulseUncertainties[i] : PulseUncertainty(),
                                      levelDBm: dBm, modulation: member?.modulation, interval: member?.interval))
        }
        let calibrated = rows.contains { $0.levelDBm != nil }
        let description = PulseTableDescription(
            table: name, start: context.start, sampleRate: sampleRate, frequencyIsAbsolute: context.frequencyIsAbsolute,
            receiver: context.receiver, recording: context.recording, levelPlane: calibrated ? context.level?.plane : nil,
            levelCalibrationUncertainty: calibrated ? context.level?.uncertainty : nil, notes: notes.isEmpty ? nil : notes)
        return PulseTable(rows: rows, description: description)
    }

    /// One observation per emitter, with its intrapulse modulation.
    func observations(context: RadarExportContext) -> [SignalObservation] {
        emitters.map { emitter in
            let report = emitter.report
            var recording = context.recording
            if let whole = recording {
                recording?.sampleStart = whole.sampleStart + Int((report.firstSeen * sampleRate).rounded(.down))
                recording?.sampleCount = max(1, Int(((report.lastSeen - report.firstSeen) * sampleRate).rounded(.up)))
            }
            var observation = SignalObservation(id: context.observationIDs[emitter.id] ?? UUID(), report: report,
                                                recording: recording, start: context.start, level: context.level)
            observation.emitterID = emitter.id
            if emitter.kind == .pulsed, 2 * emitter.pulses.filter(\.hasFrequencyFit).count < emitter.pulses.count {
                observation.characteristics[.chirpRate] = CharacteristicValue(
                    .notMeasured(reason: "most pulses are too short to measure a frequency slope inside them"))
            }
            if let intrapulse = emitter.intrapulse {
                observation.characteristics[.intrapulse] = intrapulse.characteristic
            } else if emitter.kind == .pulsed {
                observation.characteristics[.intrapulse] = CharacteristicValue(
                    .notMeasured(reason: "no pulse was long and strong enough to look inside"))
            }
            return observation
        }
    }
}

extension IntrapulseReport {
    /// The verdict under the dictionary's name, with what describes the code.
    var characteristic: CharacteristicValue {
        var details: [String: JSONValue] = ["name": .string(verdict.name)]
        details["pulses_analyzed"] = .int(Int64(pulses.count))
        details["pulses_agreeing"] = .int(Int64(agreeing))
        details.setNumber("fit", verdict.fit)
        if let code = verdict.code {
            details["code"] = .string(code.family.rawValue)
            details["code_order"] = .int(Int64(code.order))
            details["phases_reversed"] = .bool(verdict.conjugate)
        }
        if let chips = verdict.chips { details["chips"] = .int(Int64(chips)) }
        details.setNumber("chip_width_s", verdict.chipWidth)
        details.setNumber("chirp_hz_per_s", verdict.chirpRate)
        if let hops = verdict.hopFrequencies { details["hop_frequencies_hz"] = .array(hops.map { .double($0) }) }
        if let sequence = verdict.hopSequence { details["hop_sequence"] = .array(sequence.map { .int(Int64($0)) }) }
        if let costas = verdict.isCostas { details["costas"] = .bool(costas) }
        if !verdict.alternatives.isEmpty { details["close"] = .array(verdict.alternatives.map { .string($0) }) }
        return CharacteristicValue(.name(verdict.kind.fileName), details: details)
    }
}

public extension IntrapulseKind {
    /// The modulation's name in files.
    var fileName: String {
        switch self {
        case .unmodulated: return "unmodulated"
        case .linearFM: return "linear-fm"
        case .phaseCode: return "phase-code"
        case .frequencyHopping: return "frequency-hopping"
        case .unknown: return "unknown"
        }
    }
}
