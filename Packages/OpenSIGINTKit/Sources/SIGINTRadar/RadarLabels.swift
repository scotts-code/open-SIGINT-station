// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SIGINTCore
import SIGINTMeasure

/// Where a labeled pulse came from and what the labeler said about it.
public enum PulseLabelState: String, Codable, Sendable, CaseIterable {
    /// Found by the analysis and not yet looked at.
    case detected
    /// Found by the analysis and checked by the labeler.
    case confirmed
    /// Found by the analysis, but the labeler says it is not a pulse of
    /// this emitter (noise, a neighbor, an image). Kept, so a later
    /// analysis that finds it again counts as a false pulse.
    case rejected
    /// Missed by the analysis and added by hand.
    case added

    /// True for the states that say "this is a real pulse".
    public var isPulse: Bool { self != .rejected }
}

/// One labeled pulse. Times are seconds from the start of the recording
/// (or clip) the labels belong to.
public struct RadarPulseLabel: Codable, Sendable, Equatable, Identifiable {
    public var id: Int
    public var emitterID: Int
    public var timeOfArrival: Double
    public var pulseWidth: Double
    /// Hertz: absolute when the recording's center frequency is known.
    public var frequency: Double
    public var amplitudeDBFS: Double?
    public var state: PulseLabelState

    public init(id: Int, emitterID: Int, timeOfArrival: Double, pulseWidth: Double, frequency: Double,
                amplitudeDBFS: Double? = nil, state: PulseLabelState) {
        self.id = id
        self.emitterID = emitterID
        self.timeOfArrival = timeOfArrival
        self.pulseWidth = pulseWidth
        self.frequency = frequency
        self.amplitudeDBFS = amplitudeDBFS
        self.state = state
    }
}

/// One labeled emitter: what the labeler says the radar is.
public struct RadarEmitterLabel: Codable, Sendable, Equatable, Identifiable {
    public var id: Int
    /// What it is, in the labeler's words ("airport surveillance radar").
    public var name: String
    public var notes: String
    public var kind: RadarEmitterKind
    /// Intrapulse modulation by name ("Barker-13", "LFM", "unmodulated"),
    /// from the analysis or set by hand; empty when unknown.
    public var intrapulse: String
    /// The labeler has checked this emitter's pulses.
    public var confirmed: Bool

    public init(id: Int, name: String, notes: String = "", kind: RadarEmitterKind = .pulsed, intrapulse: String = "", confirmed: Bool = false) {
        self.id = id
        self.name = name
        self.notes = notes
        self.kind = kind
        self.intrapulse = intrapulse
        self.confirmed = confirmed
    }
}

/// Hand-checked radar labels for a stretch of signal: emitters and their
/// pulses, saved as SigMF annotations so a real recording can be scored
/// the way synthetic scenes are scored against their ground truth.
public struct RadarLabelSet: Codable, Sendable, Equatable {
    public var emitters: [RadarEmitterLabel]
    public var pulses: [RadarPulseLabel]
    public var sampleRate: Double

    public init(emitters: [RadarEmitterLabel] = [], pulses: [RadarPulseLabel] = [], sampleRate: Double) {
        self.emitters = emitters
        self.pulses = pulses
        self.sampleRate = sampleRate
    }

    /// `core:generator` of the annotations this writes.
    public static let generator = "open-SIGINT-station radar labeling"

    // MARK: Drafting and editing

    /// A first draft from an analysis: every radar emitter with its pulses
    /// as `detected`. `start` is where the analyzed samples begin in the
    /// recording, in seconds.
    public static func draft(from analysis: RadarAnalysis, start: Double = 0) -> RadarLabelSet {
        var set = RadarLabelSet(sampleRate: analysis.sampleRate)
        for emitter in analysis.emitters where emitter.kind == .pulsed {
            set.emitters.append(RadarEmitterLabel(id: emitter.id, name: "Emitter \(emitter.id)", kind: emitter.kind,
                                                  intrapulse: emitter.intrapulse?.verdict.name ?? ""))
            for p in emitter.pulses {
                set.pulses.append(RadarPulseLabel(id: set.pulses.count, emitterID: emitter.id, timeOfArrival: start + p.timeOfArrival,
                                                  pulseWidth: p.pulseWidth, frequency: p.frequency, amplitudeDBFS: p.amplitudeDBFS,
                                                  state: .detected))
            }
        }
        return set
    }

    public func emitter(id: Int) -> RadarEmitterLabel? { emitters.first { $0.id == id } }

    /// The pulses of an emitter, in time order.
    public func pulses(of emitterID: Int) -> [RadarPulseLabel] {
        pulses.filter { $0.emitterID == emitterID }.sorted { $0.timeOfArrival < $1.timeOfArrival }
    }

    public mutating func setState(_ state: PulseLabelState, pulses ids: Set<Int>) {
        for i in pulses.indices where ids.contains(pulses[i].id) {
            // A pulse added by hand stays "added" unless it is rejected.
            if pulses[i].state == .added, state == .confirmed || state == .detected { continue }
            pulses[i].state = state
        }
    }

    /// Marks every detected pulse of an emitter as confirmed, and the
    /// emitter as checked.
    public mutating func confirmAll(emitter emitterID: Int) {
        for i in pulses.indices where pulses[i].emitterID == emitterID && pulses[i].state == .detected {
            pulses[i].state = .confirmed
        }
        if let e = emitters.firstIndex(where: { $0.id == emitterID }) { emitters[e].confirmed = true }
    }

    /// Adds a pulse the analysis missed; returns its id.
    @discardableResult
    public mutating func addPulse(emitter emitterID: Int, timeOfArrival: Double, pulseWidth: Double, frequency: Double,
                                  amplitudeDBFS: Double? = nil) -> Int {
        let id = (pulses.map(\.id).max() ?? -1) + 1
        pulses.append(RadarPulseLabel(id: id, emitterID: emitterID, timeOfArrival: timeOfArrival, pulseWidth: pulseWidth,
                                      frequency: frequency, amplitudeDBFS: amplitudeDBFS, state: .added))
        return id
    }

    /// Moves pulses to another emitter (to split a merged emitter or join
    /// a split one). Creates the emitter label if it is new.
    public mutating func move(pulses ids: Set<Int>, to emitterID: Int) {
        if emitter(id: emitterID) == nil {
            emitters.append(RadarEmitterLabel(id: emitterID, name: "Emitter \(emitterID)"))
        }
        for i in pulses.indices where ids.contains(pulses[i].id) { pulses[i].emitterID = emitterID }
    }

    /// A new emitter id, one past the largest in use.
    public var nextEmitterID: Int { (emitters.map(\.id).max() ?? 0) + 1 }

    /// Drops emitters with no pulses left.
    public mutating func removeEmptyEmitters() {
        let used = Set(pulses.map(\.emitterID))
        emitters.removeAll { !used.contains($0.id) }
    }

    /// Counts by state, for a summary line.
    public func counts(emitter emitterID: Int? = nil) -> [PulseLabelState: Int] {
        var result: [PulseLabelState: Int] = [:]
        for p in pulses where emitterID == nil || p.emitterID == emitterID { result[p.state, default: 0] += 1 }
        return result
    }

    // MARK: SigMF annotations

    /// The labels as SigMF annotations: one per emitter covering its first
    /// to last pulse, then one per pulse. `sampleOffset` shifts every
    /// sample index (the labels' time 0 is that sample of the recording).
    ///
    /// Core fields are filled for any SigMF reader (`core:sample_start`,
    /// `core:sample_count`, `core:freq_lower_edge`, `core:freq_upper_edge`,
    /// `core:label`, `core:comment`, `core:generator`); the exact values
    /// sit in `oss:radar_emitter` and `oss:radar_pulse`. Declare the `oss`
    /// extension in the global object (`SigMFMetadata.declareExtension`).
    public func annotations(sampleOffset: Int = 0) -> [[String: JSONValue]] {
        var result: [[String: JSONValue]] = []
        let rate = sampleRate
        func sample(_ t: Double) -> Int { sampleOffset + Int((t * rate).rounded(.down)) }
        for e in emitters {
            let mine = pulses(of: e.id).filter { $0.state.isPulse }
            guard let first = mine.first, let last = mine.last else { continue }
            var lower = first.frequency, upper = first.frequency
            for p in mine {
                let half: Double = 1 / p.pulseWidth
                lower = min(lower, p.frequency - half)
                upper = max(upper, p.frequency + half)
            }
            var a: [String: JSONValue] = [:]
            a["core:sample_start"] = .int(Int64(sample(first.timeOfArrival)))
            a["core:sample_count"] = .int(Int64(max(1, sample(last.timeOfArrival + last.pulseWidth) - sample(first.timeOfArrival))))
            a["core:freq_lower_edge"] = .double(lower)
            a["core:freq_upper_edge"] = .double(upper)
            a["core:label"] = .string(e.name)
            if !e.notes.isEmpty { a["core:comment"] = .string(e.notes) }
            a["core:generator"] = .string(Self.generator)
            var fields: [String: JSONValue] = [
                "id": .int(Int64(e.id)),
                "kind": .string(e.kind.rawValue),
                "confirmed": .bool(e.confirmed),
                "pulse_count": .int(Int64(mine.count)),
            ]
            if !e.intrapulse.isEmpty { fields["intrapulse"] = .string(e.intrapulse) }
            if mine.count >= 2 {
                fields["mean_pri_s"] = .double((last.timeOfArrival - first.timeOfArrival) / Double(mine.count - 1))
            }
            a["oss:radar_emitter"] = .object(fields)
            result.append(a)
        }
        for p in pulses.sorted(by: { $0.timeOfArrival < $1.timeOfArrival }) {
            let name = emitter(id: p.emitterID)?.name ?? "Emitter \(p.emitterID)"
            var a: [String: JSONValue] = [:]
            a["core:sample_start"] = .int(Int64(sample(p.timeOfArrival)))
            a["core:sample_count"] = .int(Int64(max(1, Int((p.pulseWidth * rate).rounded()))))
            a["core:freq_lower_edge"] = .double(p.frequency - 1 / p.pulseWidth)
            a["core:freq_upper_edge"] = .double(p.frequency + 1 / p.pulseWidth)
            a["core:label"] = .string(p.state.isPulse ? name + " pulse" : "not a pulse (rejected)")
            a["core:generator"] = .string(Self.generator)
            var fields: [String: JSONValue] = [
                "id": .int(Int64(p.id)),
                "emitter": .int(Int64(p.emitterID)),
                "toa_s": .double(p.timeOfArrival + Double(sampleOffset) / rate),
                "pw_s": .double(p.pulseWidth),
                "frequency_hz": .double(p.frequency),
                "state": .string(p.state.rawValue),
            ]
            if let level = p.amplitudeDBFS { fields["amplitude_dbfs"] = .double(level) }
            a["oss:radar_pulse"] = .object(fields)
            result.append(a)
        }
        return result
    }

    /// Reads labels back from SigMF annotations (other annotations are
    /// ignored). Times come out relative to sample 0 of the recording.
    /// Nil when there are no radar labels.
    public init?(annotations: [[String: JSONValue]], sampleRate: Double) {
        var emitters: [RadarEmitterLabel] = []
        var pulses: [RadarPulseLabel] = []
        for a in annotations {
            if let e = a["oss:radar_emitter"], let id = e["id"]?.intValue {
                emitters.append(RadarEmitterLabel(
                    id: Int(id), name: a["core:label"]?.stringValue ?? "Emitter \(id)", notes: a["core:comment"]?.stringValue ?? "",
                    kind: e["kind"]?.stringValue.flatMap(RadarEmitterKind.init(rawValue:)) ?? .pulsed,
                    intrapulse: e["intrapulse"]?.stringValue ?? "", confirmed: e["confirmed"]?.boolValue ?? false))
            } else if let p = a["oss:radar_pulse"], let emitter = p["emitter"]?.intValue {
                let toa = p["toa_s"]?.doubleValue ?? (a["core:sample_start"]?.doubleValue ?? 0) / sampleRate
                let width = p["pw_s"]?.doubleValue ?? (a["core:sample_count"]?.doubleValue ?? 1) / sampleRate
                let lower = a["core:freq_lower_edge"]?.doubleValue, upper = a["core:freq_upper_edge"]?.doubleValue
                let frequency = p["frequency_hz"]?.doubleValue ?? ((lower ?? 0) + (upper ?? 0)) / 2
                pulses.append(RadarPulseLabel(
                    id: p["id"]?.intValue.map(Int.init) ?? pulses.count, emitterID: Int(emitter), timeOfArrival: toa, pulseWidth: width,
                    frequency: frequency, amplitudeDBFS: p["amplitude_dbfs"]?.doubleValue,
                    state: p["state"]?.stringValue.flatMap(PulseLabelState.init(rawValue:)) ?? .confirmed))
            }
        }
        guard !pulses.isEmpty else { return nil }
        for id in Set(pulses.map(\.emitterID)) where !emitters.contains(where: { $0.id == id }) {
            emitters.append(RadarEmitterLabel(id: id, name: "Emitter \(id)"))
        }
        self.init(emitters: emitters.sorted { $0.id < $1.id }, pulses: pulses, sampleRate: sampleRate)
    }

    /// Reads the radar labels of a metadata file.
    public init?(metadata: SigMFMetadata) {
        guard let rate = metadata.global["core:sample_rate"]?.doubleValue else { return nil }
        self.init(annotations: metadata.annotations, sampleRate: rate)
    }
}

// MARK: - Scoring

/// How an analysis compares with hand labels, per labeled emitter: the
/// same questions the synthetic scoring asks of ground truth.
public struct RadarLabelScore: Sendable, Equatable {
    public struct Emitter: Sendable, Equatable, Identifiable {
        public var id: Int
        public var name: String
        /// Real pulses labeled (detected, confirmed or added).
        public var labeled: Int
        /// Of those, how many some detected pulse matched.
        public var found: Int
        /// The analysis emitter most of the found pulses went to, and how
        /// many went there (fewer than `found` means the emitter was split).
        public var analysisEmitter: Int?
        public var inMainEmitter: Int
        /// Mean and RMS differences, detected minus labeled.
        public var toaBias: Double?
        public var toaRMS: Double?
        public var widthBias: Double?
        public var widthRMS: Double?
        public var frequencyRMS: Double?
        /// The label's intrapulse name and the analysis emitter's verdict.
        public var labeledIntrapulse: String
        public var analyzedIntrapulse: String?

        public var missed: Int { labeled - found }
        public var recall: Double { labeled > 0 ? Double(found) / Double(labeled) : 0 }
        public var intrapulseAgrees: Bool? {
            guard !labeledIntrapulse.isEmpty, let analyzedIntrapulse else { return nil }
            return labeledIntrapulse == analyzedIntrapulse
        }
    }

    public var emitters: [Emitter]
    /// Detected pulses inside the labeled time that match no real labeled pulse.
    public var falsePulses: Int
    /// Of those, how many the labeler had already rejected.
    public var knownFalsePulses: Int
    /// Detected pulses inside the labeled time.
    public var detectedPulses: Int
    /// The analysis covered this much of the labeled time, seconds.
    public var overlap: ClosedRange<Double>?

    public var labeledPulses: Int { emitters.reduce(0) { $0 + $1.labeled } }
    public var foundPulses: Int { emitters.reduce(0) { $0 + $1.found } }
    public var recall: Double { labeledPulses > 0 ? Double(foundPulses) / Double(labeledPulses) : 0 }
    public var precision: Double { detectedPulses > 0 ? Double(detectedPulses - falsePulses) / Double(detectedPulses) : 0 }
}

public extension RadarLabelSet {
    /// These labels over again every `period` seconds up to `end`, for a
    /// recording that loops.
    func repeated(every period: Double, until end: Double) -> RadarLabelSet {
        guard period > 0, end > period else { return self }
        var out = self
        for round in 1 ... Int(end / period) {
            out.pulses += pulses.map { label in
                var again = label
                again.timeOfArrival += Double(round) * period
                return again
            }
        }
        return out
    }

    /// Scores an analysis against these labels. `analysisStart` is where
    /// the analyzed samples begin in the labels' time (seconds). A detected
    /// pulse matches a labeled one when their TOAs differ by less than a
    /// quarter of the labeled width (at least `minimumTolerance`) and their
    /// frequencies by less than 1.5 / PW plus `frequencyTolerance`.
    func score(_ analysis: RadarAnalysis, analysisStart: Double = 0, minimumTolerance: Double = 1e-6,
               frequencyTolerance: Double = 50_000) -> RadarLabelScore {
        let window = (analysisStart + analysis.time.lowerBound) ... (analysisStart + analysis.time.upperBound)
        // Every detected pulse with its emitter (nil when it joined none).
        var detected: [(toa: Double, pulse: PulseDescriptor, emitter: Int?)] = []
        for e in analysis.emitters {
            for p in e.pulses { detected.append((analysisStart + p.timeOfArrival, p, e.id)) }
        }
        let assigned = Set(detected.map(\.toa))
        for p in analysis.pulses where !assigned.contains(analysisStart + p.timeOfArrival) {
            detected.append((analysisStart + p.timeOfArrival, p, nil))
        }
        detected.sort { $0.toa < $1.toa }
        let inside = pulses.filter { window.contains($0.timeOfArrival) }
        var used = Set<Int>()

        func match(_ label: RadarPulseLabel) -> Int? {
            let tolerance = max(0.25 * label.pulseWidth, minimumTolerance)
            var best: (index: Int, error: Double)?
            // Binary search for the first candidate.
            var low = 0, high = detected.count
            while low < high {
                let mid = (low + high) / 2
                if detected[mid].toa < label.timeOfArrival - tolerance { low = mid + 1 } else { high = mid }
            }
            var i = low
            while i < detected.count, detected[i].toa <= label.timeOfArrival + tolerance {
                let d = detected[i]
                if !used.contains(i), abs(d.pulse.frequency - label.frequency) <= 1.5 / label.pulseWidth + frequencyTolerance {
                    let error = abs(d.toa - label.timeOfArrival)
                    if best == nil || error < best!.error { best = (i, error) }
                }
                i += 1
            }
            return best?.index
        }

        var rows: [RadarLabelScore.Emitter] = []
        for e in emitters {
            let mine = inside.filter { $0.emitterID == e.id && $0.state.isPulse }
            var toaErrors: [Double] = [], widthErrors: [Double] = [], frequencyErrors: [Double] = []
            var landed: [Int: Int] = [:]
            for label in mine {
                guard let index = match(label) else { continue }
                used.insert(index)
                let d = detected[index]
                toaErrors.append(d.toa - label.timeOfArrival)
                widthErrors.append(d.pulse.pulseWidth - label.pulseWidth)
                frequencyErrors.append(d.pulse.frequency - label.frequency)
                if let emitter = d.emitter { landed[emitter, default: 0] += 1 }
            }
            let main = landed.max { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value }
            func mean(_ x: [Double]) -> Double? { x.isEmpty ? nil : x.reduce(0, +) / Double(x.count) }
            func rms(_ x: [Double]) -> Double? { x.isEmpty ? nil : (x.reduce(0) { $0 + $1 * $1 } / Double(x.count)).squareRoot() }
            rows.append(RadarLabelScore.Emitter(
                id: e.id, name: e.name, labeled: mine.count, found: toaErrors.count, analysisEmitter: main?.key,
                inMainEmitter: main?.value ?? 0, toaBias: mean(toaErrors), toaRMS: rms(toaErrors), widthBias: mean(widthErrors),
                widthRMS: rms(widthErrors), frequencyRMS: rms(frequencyErrors), labeledIntrapulse: e.intrapulse,
                analyzedIntrapulse: main.flatMap { analysis.emitter(id: $0.key)?.intrapulse?.verdict.name }))
        }
        // Rejected labels that a detection matches: known false pulses.
        var known = 0
        for label in inside where !label.state.isPulse {
            if let index = match(label) { used.insert(index); known += 1 }
        }
        let detectedInside = detected.indices.filter { window.contains(detected[$0].toa) }
        let unmatched = detectedInside.filter { !used.contains($0) }.count
        return RadarLabelScore(emitters: rows, falsePulses: unmatched + known, knownFalsePulses: known,
                               detectedPulses: detectedInside.count, overlap: window)
    }
}

// MARK: - Description

public extension RadarLabelScore {
    /// A few lines in words, for the window and the log.
    func summary() -> [String] {
        var lines: [String] = []
        lines.append(String(format: "Found %d of %d labeled pulses (%.0f%%); %d of %d detected pulses match no label (%d of them already rejected).",
                            foundPulses, labeledPulses, recall * 100, falsePulses, detectedPulses, knownFalsePulses))
        for e in emitters {
            var parts = ["\(e.name): \(e.found)/\(e.labeled) found"]
            if let main = e.analysisEmitter, e.inMainEmitter < e.found {
                parts.append("split: \(e.inMainEmitter) in emitter \(main), the rest elsewhere")
            }
            if let rms = e.toaRMS { parts.append(String(format: "TOA RMS %.2f µs", rms * 1e6)) }
            if let rms = e.widthRMS { parts.append(String(format: "PW RMS %.2f µs", rms * 1e6)) }
            if let agrees = e.intrapulseAgrees {
                parts.append(agrees ? "intrapulse agrees" : "intrapulse \(e.analyzedIntrapulse ?? "?") vs labeled \(e.labeledIntrapulse)")
            }
            lines.append(parts.joined(separator: ", "))
        }
        return lines
    }
}
