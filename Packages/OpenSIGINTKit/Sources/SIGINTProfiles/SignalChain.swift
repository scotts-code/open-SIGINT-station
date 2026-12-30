// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// One part between the antenna and the receiver: a filter, preamp,
/// attenuator, cable, splitter and so on. Components live in a library
/// (`ComponentLibrary`) and are copied into a `SignalChain`, so a chain and a
/// recording that stores it stay complete even if the library entry changes.
///
/// A component's response comes in tiers, best available first:
///
/// 1. `measured`: a response table from a Touchstone `.s2p` file or a CSV
///    (from a vector network analyzer, a NanoVNA or the maker).
/// 2. `datasheet`: rough figures, a gain or loss, a noise figure, passbands
///    and stopbands with their rejection.
///
/// The tier sets how much a level correction through the component can be
/// trusted (`levelUncertaintyDB`).
public struct ChainComponent: Codable, Sendable, Equatable, Identifiable {
    public static let currentSchemaVersion = 1

    public enum Kind: String, Codable, Sendable, CaseIterable {
        case filter, preamp, attenuator, cable, splitter, biasTee, balun, limiter, switchBox, other

        public var label: String {
            switch self {
            case .filter: return "Filter"
            case .preamp: return "Preamp (LNA)"
            case .attenuator: return "Attenuator"
            case .cable: return "Cable"
            case .splitter: return "Splitter"
            case .biasTee: return "Bias-T"
            case .balun: return "Balun or transformer"
            case .limiter: return "Limiter"
            case .switchBox: return "Antenna switch"
            case .other: return "Other"
            }
        }
    }

    public var schemaVersion: Int
    /// Stable identifier, used as the file name in the library.
    public var id: String
    public var name: String
    public var kind: Kind
    public var manufacturer: String?
    public var model: String?
    /// Private: never written into recordings unless asked.
    public var serialNumber: String?
    public var datasheet: DatasheetResponse
    /// A measured response; when present it is used in place of the
    /// datasheet figures inside its frequency span.
    public var measured: MeasuredResponse?
    /// For cables: length and loss per 100 m; the loss replaces the
    /// datasheet passband gain.
    public var cable: CableSpec?
    public var notes: String?
    /// Where the datasheet figures came from, for parts from the built-in
    /// library (and copies of them).
    public var source: ComponentSource?

    public init(id: String, name: String, kind: Kind, manufacturer: String? = nil, model: String? = nil,
                serialNumber: String? = nil, datasheet: DatasheetResponse = DatasheetResponse(),
                measured: MeasuredResponse? = nil, cable: CableSpec? = nil, notes: String? = nil,
                source: ComponentSource? = nil) {
        schemaVersion = Self.currentSchemaVersion
        self.id = id
        self.name = name
        self.kind = kind
        self.manufacturer = manufacturer
        self.model = model
        self.serialNumber = serialNumber
        self.datasheet = datasheet
        self.measured = measured
        self.cable = cable
        self.notes = notes
        self.source = source
    }

    /// Which tier of data answers at a frequency.
    public func tier(atHz frequency: Double) -> ResponseTier {
        if let measured, measured.span?.contains(frequency) == true { return .measured }
        return .datasheet
    }

    /// Gain at a frequency, in dB (negative for a loss), from the best tier.
    public func gainDB(atHz frequency: Double) -> Double {
        if let measured, measured.span?.contains(frequency) == true, let gain = measured.gainDB(atHz: frequency) {
            return gain
        }
        if let cable { return -cable.lossDB(atHz: frequency) }
        return datasheet.gainDB(atHz: frequency)
    }

    /// The part as a two-port at a frequency, for the chain's cascade:
    /// measured S-parameters inside their sweep; otherwise a part matched to
    /// 50 ohms with the gain from `gainDB` (an amplifier with perfect
    /// isolation). A cable's phase comes from its length and velocity
    /// factor (0.66, solid polyethylene, when none is set), which only
    /// matters when the parts on either side of it are mismatched.
    public func twoPort(atHz frequency: Double) -> TwoPortS {
        if let measured, let s = measured.twoPort(atHz: frequency) { return s }
        let gain = gainDB(atHz: frequency)
        if let cable {
            return .matched(gainDB: gain, phaseDegrees: cable.phaseDegrees(atHz: frequency))
        }
        return .matched(gainDB: gain, reciprocal: kind != .preamp)
    }

    /// The part as a two-port only where its phase is known, as
    /// de-embedding needs: measured S-parameters, or a cable with a length
    /// and a velocity factor. nil otherwise.
    public func knownTwoPort(atHz frequency: Double) -> TwoPortS? {
        if let measured, let s = measured.twoPort(atHz: frequency) { return s }
        if let cable, cable.velocityFactor != nil, cable.lengthMeters > 0 {
            return .matched(gainDB: gainDB(atHz: frequency), phaseDegrees: cable.phaseDegrees(atHz: frequency))
        }
        return nil
    }

    /// True if `knownTwoPort` answers anywhere: the part can be removed
    /// from a measurement made through it.
    public var canDeembed: Bool {
        if measured?.sParameters?.isEmpty == false { return true }
        if let cable, cable.velocityFactor != nil, cable.lengthMeters > 0 { return true }
        return false
    }

    /// Noise figure at a frequency, in dB. A passive part's noise figure
    /// equals its loss (at room temperature), which is used when none is given.
    public func noiseFigureDB(atHz frequency: Double) -> Double {
        if let measured, measured.span?.contains(frequency) == true, let nf = measured.noiseFigureDB(atHz: frequency) {
            return nf
        }
        if let nf = datasheet.noiseFigureDB { return nf }
        return max(0, -gainDB(atHz: frequency))
    }

    /// Standard uncertainty of the gain at a frequency, in dB.
    public func levelUncertaintyDB(atHz frequency: Double) -> Double {
        switch tier(atHz: frequency) {
        case .measured: return measured?.uncertaintyDB ?? ResponseTier.measured.typicalUncertaintyDB
        case .datasheet:
            if datasheet.isStopband(atHz: frequency) { return ResponseTier.stopbandUncertaintyDB }
            return datasheet.uncertaintyDB ?? ResponseTier.datasheet.typicalUncertaintyDB
        }
    }

    /// True if the component cuts this frequency by more than `thresholdDB`
    /// below its passband gain.
    public func blocks(_ frequency: Double, thresholdDB: Double = 10) -> Bool {
        rejectionDB(atHz: frequency) > thresholdDB
    }

    /// How far below its passband the part is at a frequency, in dB (0 in
    /// the passband). Cables never count as rejecting.
    public func rejectionDB(atHz frequency: Double) -> Double {
        if cable != nil { return 0 }
        let reference = measured.flatMap { m in m.gainDB.map(\.value).max() } ?? datasheet.passbandGainDB
        return max(0, reference - gainDB(atHz: frequency))
    }
}

/// The published document a component's figures were read from.
public struct ComponentSource: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        /// The maker's datasheet (or a distributor's copy of it).
        case datasheet
        /// A maker's or seller's product page, when no datasheet is published.
        case productPage
        /// A launch announcement or blog post by the maker.
        case announcement

        public var label: String {
            switch self {
            case .datasheet: return "Datasheet"
            case .productPage: return "Product page"
            case .announcement: return "Announcement"
            }
        }
    }

    public var kind: Kind
    public var title: String
    public var url: String
    /// The document's revision or date as printed on it.
    public var revision: String?
    /// When the figures were read, as an ISO date (yyyy-mm-dd).
    public var retrieved: String?
    /// False when the figures came from something other than a datasheet,
    /// or the sheet was ambiguous, or a value is a placeholder: check them.
    public var verified: Bool
    public var note: String?

    public init(kind: Kind, title: String, url: String, revision: String? = nil, retrieved: String? = nil,
                verified: Bool, note: String? = nil) {
        self.kind = kind
        self.title = title
        self.url = url
        self.revision = revision
        self.retrieved = retrieved
        self.verified = verified
        self.note = note
    }
}

/// A length of feedline.
public struct CableSpec: Codable, Sendable, Equatable {
    public var lengthMeters: Double
    /// Loss per 100 m against frequency, in dB, from the cable datasheet.
    public var lossDBPer100m: [FrequencyPoint]
    /// Velocity factor from the datasheet (0.66 for solid polyethylene,
    /// about 0.8 to 0.85 for foam): sets the cable's phase, which
    /// de-embedding it from an antenna sweep needs.
    public var velocityFactor: Double?

    public init(lengthMeters: Double, lossDBPer100m: [FrequencyPoint], velocityFactor: Double? = nil) {
        self.lengthMeters = lengthMeters
        self.lossDBPer100m = lossDBPer100m
        self.velocityFactor = velocityFactor
    }

    /// Velocity factor used when none is set.
    public static let typicalVelocityFactor = 0.66

    /// Phase of the cable's transmission, in degrees: -360 f L / (v c).
    public func phaseDegrees(atHz frequency: Double) -> Double {
        let v = velocityFactor ?? Self.typicalVelocityFactor
        return -360 * frequency * lengthMeters / (v * 299_792_458)
    }

    public func lossDB(atHz frequency: Double) -> Double {
        (lossDBPer100m.interpolated(atHz: frequency) ?? 0) * lengthMeters / 100
    }
}

/// How good a response figure is.
public enum ResponseTier: String, Codable, Sendable, CaseIterable, Comparable {
    case datasheet, measured

    /// Planning figures for the standard uncertainty of a level correction:
    /// datasheet values are typical, not tested (about 1 dB); a VNA or
    /// NanoVNA sweep of a passive part is good to a few tenths of a dB.
    public var typicalUncertaintyDB: Double {
        switch self {
        case .datasheet: return 1.0
        case .measured: return 0.3
        }
    }

    /// Stopband rejection is a minimum ("more than 30 dB"), so a level read
    /// through a stopband is very uncertain.
    public static let stopbandUncertaintyDB = 6.0

    public var label: String {
        switch self {
        case .datasheet: return "Datasheet"
        case .measured: return "Measured"
        }
    }

    public static func < (a: ResponseTier, b: ResponseTier) -> Bool {
        allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)!
    }
}

/// Rough figures from a datasheet.
public struct DatasheetResponse: Codable, Sendable, Equatable {
    /// Gain in the passband, in dB; negative for a loss (insertion loss,
    /// cable loss, a splitter's -3.5 dB).
    public var passbandGainDB: Double
    /// Gain against frequency, if the datasheet has a curve (a cable's loss,
    /// a preamp's gain slope). Overrides `passbandGainDB` inside passbands.
    public var gainTableDB: [FrequencyPoint]?
    public var noiseFigureDB: Double?
    /// Where the part works as specified. Empty means everywhere.
    public var passbands: [FrequencyRange]
    /// Rejection regions: the gain there is the passband gain minus the
    /// rejection. Datasheets give a minimum, so this is a best case for
    /// what gets through and the stopband shading uses it.
    public var stopbands: [Stopband]
    /// Rejection assumed outside every passband when no stopband says
    /// otherwise, in dB. nil uses 20 dB, a cautious figure for a simple filter.
    public var outOfBandRejectionDB: Double?
    /// Largest safe input, in dBm.
    public var maxInputDBm: Double?
    /// Output third-order intercept, in dBm (preamps).
    public var oip3DBm: Double?
    /// Standard uncertainty of the passband figures, in dB, if the
    /// datasheet states a tolerance.
    public var uncertaintyDB: Double?

    public static let defaultOutOfBandRejectionDB = 20.0

    public init(passbandGainDB: Double = 0, gainTableDB: [FrequencyPoint]? = nil, noiseFigureDB: Double? = nil,
                passbands: [FrequencyRange] = [], stopbands: [Stopband] = [], outOfBandRejectionDB: Double? = nil,
                maxInputDBm: Double? = nil, oip3DBm: Double? = nil, uncertaintyDB: Double? = nil) {
        self.passbandGainDB = passbandGainDB
        self.gainTableDB = gainTableDB
        self.noiseFigureDB = noiseFigureDB
        self.passbands = passbands
        self.stopbands = stopbands
        self.outOfBandRejectionDB = outOfBandRejectionDB
        self.maxInputDBm = maxInputDBm
        self.oip3DBm = oip3DBm
        self.uncertaintyDB = uncertaintyDB
    }

    public func isInPassband(_ frequency: Double) -> Bool {
        passbands.isEmpty || passbands.contains { $0.contains(frequency) }
    }

    /// The deepest stopband covering a frequency.
    public func stopband(atHz frequency: Double) -> Stopband? {
        stopbands.filter { $0.range.contains(frequency) }.max { $0.rejectionDB < $1.rejectionDB }
    }

    public func isStopband(atHz frequency: Double) -> Bool {
        stopband(atHz: frequency) != nil || !isInPassband(frequency)
    }

    public func gainDB(atHz frequency: Double) -> Double {
        let base = gainTableDB?.interpolated(atHz: frequency) ?? passbandGainDB
        if let stop = stopband(atHz: frequency) { return passbandGainDB - stop.rejectionDB }
        if !isInPassband(frequency) { return passbandGainDB - (outOfBandRejectionDB ?? Self.defaultOutOfBandRejectionDB) }
        return base
    }
}

/// A frequency range a filter rejects, with its minimum rejection.
public struct Stopband: Codable, Sendable, Hashable {
    public var range: FrequencyRange
    public var rejectionDB: Double
    public var label: String?

    public init(range: FrequencyRange, rejectionDB: Double, label: String? = nil) {
        self.range = range
        self.rejectionDB = rejectionDB
        self.label = label
    }
}

/// A measured response table, from a Touchstone file or a CSV.
public struct MeasuredResponse: Codable, Sendable, Equatable {
    public enum Source: String, Codable, Sendable {
        case touchstone, csv, manual
    }

    public var source: Source
    /// The file it came from, name only (never a path, which could hold a
    /// user name).
    public var fileName: String?
    /// Forward gain, |S21| in dB, against frequency.
    public var gainDB: [FrequencyPoint]
    /// Input match, |S11| in dB, if measured.
    public var inputReturnDB: [FrequencyPoint]?
    /// Phase of S21 in degrees (as the file gives it, wrapped to ±180),
    /// from a Touchstone file. Kept for group delay and for later phase
    /// work (coherent dual-tuner, wideband pulses); level corrections use
    /// only the magnitude, so it is never applied to the spectrum.
    public var gainPhaseDegrees: [FrequencyPoint]?
    public var noiseFigureDB: [FrequencyPoint]?
    /// The complex S-parameters, referred to 50 ohms, from a Touchstone
    /// file: what the chain cascades to count the reflections between
    /// parts. nil for CSV data and for files imported before this was kept
    /// (import them again to use it).
    public var sParameters: [TwoPortPoint]?
    /// The noise parameters from the file's noise block, if it had one.
    /// `noiseFigureDB` then holds the noise figure with a 50-ohm source.
    public var noiseParameters: [NoiseParameterPoint]?
    /// For a file with more than two ports: the port facing the antenna and
    /// the port facing the receiver, as chosen on import.
    public var ports: [Int]?
    /// Reference impedance of the data, in ohms.
    public var referenceOhms: Double
    /// Standard uncertainty of the gain figures, in dB.
    public var uncertaintyDB: Double?
    public var date: Date?

    public init(source: Source, fileName: String? = nil, gainDB: [FrequencyPoint], inputReturnDB: [FrequencyPoint]? = nil,
                noiseFigureDB: [FrequencyPoint]? = nil, referenceOhms: Double = 50, uncertaintyDB: Double? = nil, date: Date? = nil) {
        self.source = source
        self.fileName = fileName.map { URL(fileURLWithPath: $0).lastPathComponent }
        self.gainDB = gainDB.sorted { $0.frequencyHz < $1.frequencyHz }
        self.inputReturnDB = inputReturnDB
        self.noiseFigureDB = noiseFigureDB
        self.referenceOhms = referenceOhms
        self.uncertaintyDB = uncertaintyDB
        self.date = date
    }

    /// The frequencies the table covers.
    public var span: FrequencyRange? {
        guard let first = gainDB.first, let last = gainDB.last else { return nil }
        return FrequencyRange(lowerHz: first.frequencyHz, upperHz: last.frequencyHz)
    }

    public func gainDB(atHz frequency: Double) -> Double? { gainDB.interpolated(atHz: frequency) }
    public func noiseFigureDB(atHz frequency: Double) -> Double? { noiseFigureDB?.interpolated(atHz: frequency) }

    /// The complex S-parameters at a frequency, nil without them or
    /// outside the sweep.
    public func twoPort(atHz frequency: Double) -> TwoPortS? { sParameters?.interpolated(atHz: frequency) }

    /// Signs that the data is wrong for this kind of part, most often a
    /// stale VNA calibration or ports swapped when saving: plain sentences
    /// for the component editor, empty when nothing looks off.
    public func warnings(for kind: ChainComponent.Kind) -> [String] {
        guard let points = sParameters, !points.isEmpty else { return [] }
        var result: [String] = []
        let passive = kind != .preamp && kind != .other
        if passive, let worst = points.max(by: { $0.s.largestPowerGain < $1.s.largestPowerGain }),
           worst.s.largestPowerGain > 1.02 {
            let db = 10 * Foundation.log10(worst.s.largestPowerGain)
            result.append(String(format: "Shows %.2f dB of gain at %@: a passive part cannot. The analyzer's calibration may be stale, or the cable moved after it.",
                                 db, Self.mhzText(worst.frequencyHz)))
        }
        if passive, kind != .limiter {
            // A passive part without ferrites or a circulator is reciprocal:
            // S21 = S12. Only compared where the part passes a usable signal.
            let worst = points.filter { $0.s.s21.decibels > -40 }
                .max { ($0.s.s21 - $0.s.s12).magnitude < ($1.s.s21 - $1.s.s12).magnitude }
            if let worst {
                let difference = (worst.s.s21 - worst.s.s12).magnitude / max(worst.s.s21.magnitude, 1e-12)
                if difference > 0.06 {
                    result.append(String(format: "S21 and S12 differ by %.0f%% at %@. A cable, filter or attenuator passes the same both ways; check the analyzer's through calibration.",
                                         difference * 100, Self.mhzText(worst.frequencyHz)))
                }
            }
        }
        if kind == .preamp {
            let forward = points.reduce(0) { $0 + $1.s.s21.decibels } / Double(points.count)
            let reverse = points.reduce(0) { $0 + $1.s.s12.decibels } / Double(points.count)
            if reverse > forward + 3 {
                result.append("S12 is larger than S21: the amplifier looks turned round. Its input should be on the analyzer's port 1 (or swap the ports on import).")
            } else if forward < 0 {
                result.append("S21 is below 0 dB across the sweep: no gain. Was the amplifier powered during the sweep?")
            }
        }
        return result
    }

    static func mhzText(_ hz: Double) -> String {
        hz >= 1e9 ? String(format: "%.4g GHz", hz / 1e9) : String(format: "%.4g MHz", hz / 1e6)
    }

    /// S21 phase unwrapped (no jumps of 360 degrees), in degrees.
    public var unwrappedPhaseDegrees: [FrequencyPoint]? {
        guard let phase = gainPhaseDegrees, !phase.isEmpty else { return nil }
        var result: [FrequencyPoint] = [phase[0]]
        var offset = 0.0
        for (previous, point) in zip(phase, phase.dropFirst()) {
            let step = point.value - previous.value
            if step > 180 { offset -= 360 } else if step < -180 { offset += 360 }
            result.append(FrequencyPoint(frequencyHz: point.frequencyHz, value: point.value + offset))
        }
        return result
    }

    /// Group delay, in seconds, at a frequency: minus the slope of the
    /// unwrapped phase, tau = -(1/360) d(phase in degrees)/df. For a cable
    /// this is its electrical length over c; dividing the physical length by
    /// c times the delay gives the velocity factor. nil without phase data
    /// or outside the sweep. Sweep steps must be small enough that the phase
    /// turns less than 180 degrees between points, or unwrapping fails.
    public func groupDelaySeconds(atHz frequency: Double) -> Double? {
        guard let phase = unwrappedPhaseDegrees, phase.count >= 2,
              let first = phase.first, let last = phase.last,
              frequency >= first.frequencyHz, frequency <= last.frequencyHz else { return nil }
        let upper = phase.firstIndex { $0.frequencyHz >= frequency } ?? phase.count - 1
        let b = max(upper, 1)
        let a = b - 1
        let df = phase[b].frequencyHz - phase[a].frequencyHz
        guard df > 0 else { return nil }
        return -(phase[b].value - phase[a].value) / 360 / df
    }

    /// Mean group delay across the sweep, in seconds (least-squares slope
    /// of the unwrapped phase): steadier than the point-to-point figure.
    public var meanGroupDelaySeconds: Double? {
        guard let phase = unwrappedPhaseDegrees, phase.count >= 2 else { return nil }
        let n = Double(phase.count)
        let meanF = phase.reduce(0) { $0 + $1.frequencyHz } / n
        let meanP = phase.reduce(0) { $0 + $1.value } / n
        var num = 0.0
        var den = 0.0
        for point in phase {
            num += (point.frequencyHz - meanF) * (point.value - meanP)
            den += (point.frequencyHz - meanF) * (point.frequencyHz - meanF)
        }
        guard den > 0 else { return nil }
        return -(num / den) / 360
    }
}

/// A stage of a chain: a copy of a library component, which may be
/// switched out (bypassed) without removing it.
public struct ChainStage: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var component: ChainComponent
    public var bypassed: Bool

    public init(id: UUID = UUID(), component: ChainComponent, bypassed: Bool = false) {
        self.id = id
        self.component = component
        self.bypassed = bypassed
    }
}

/// What sits in front of one receiver input: the antenna, then filters,
/// preamps, attenuators and cables in order from the antenna, then the
/// receiver's own switchable filters (such as the RSPduo's broadcast
/// notches, chosen in the receiver settings).
///
/// The chain turns readings at the receiver into levels at the antenna
/// terminals (`levelCorrectionDB`), finds where filters cut the band
/// (`stopbands`), and gives the system noise figure (`cascade`).
public struct SignalChain: Codable, Sendable, Equatable, Identifiable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var id: String
    public var name: String
    /// The receiver profile and input this chain feeds.
    public var receiverID: String?
    public var inputName: String?
    /// The antenna profile at the start of the chain.
    public var antennaID: String?
    /// In order from the antenna.
    public var stages: [ChainStage]
    /// What the antenna sees looking into the chain (S11 at the antenna end
    /// of the feedline, with the receiver connected and on), from a one-port
    /// `.s1p` sweep. Without it the chain is taken as a perfect 50 ohms
    /// when working out the antenna's mismatch loss.
    public var inputMatch: PortMatch?
    /// The receiver input's own match (S11 into the receiver's antenna
    /// socket, receiver on), from a one-port `.s1p` sweep. With it the
    /// cascade counts the reflections between the chain's last part and
    /// the receiver, and can work out the chain's input match when that
    /// was not measured.
    public var receiverMatch: PortMatch?
    public var notes: String?

    public init(id: String, name: String, receiverID: String? = nil, inputName: String? = nil, antennaID: String? = nil,
                stages: [ChainStage] = [], notes: String? = nil) {
        schemaVersion = Self.currentSchemaVersion
        self.id = id
        self.name = name
        self.receiverID = receiverID
        self.inputName = inputName
        self.antennaID = antennaID
        self.stages = stages
        self.notes = notes
    }

    /// The stages in use.
    public var activeComponents: [ChainComponent] {
        stages.filter { !$0.bypassed }.map(\.component)
    }

    /// Net gain from the antenna terminals to the receiver input, in dB:
    /// the stages' gains added, as if every part were matched to 50 ohms.
    /// `ChainAnalysis.gainDB` counts the reflections between parts too.
    public func gainDB(atHz frequency: Double) -> Double {
        activeComponents.reduce(0) { $0 + $1.gainDB(atHz: frequency) }
    }

    /// The stages in use cascaded into one two-port at a frequency, with
    /// the reflections between them counted (a thru for an empty chain).
    public func network(atHz frequency: Double) -> TwoPortS {
        var result = TwoPortS.thru
        for part in activeComponents {
            // A total reflection back and forth between two parts passes
            // nothing: model it as no transmission.
            result = result.cascaded(with: part.twoPort(atHz: frequency))
                ?? TwoPortS(s11: .one, s21: .zero, s12: .zero, s22: .one)
        }
        return result
    }

    /// True if any stage in use has complex S-parameters, or the receiver's
    /// match is known: the cascade then differs from adding gains.
    public var hasNetworkData: Bool {
        receiverMatch != nil || activeComponents.contains { $0.measured?.sParameters?.isEmpty == false }
    }

    /// The correction to add to a level read at the receiver to refer it to
    /// the antenna terminals: minus the chain gain.
    public func levelCorrectionDB(atHz frequency: Double) -> Double {
        -gainDB(atHz: frequency)
    }

    /// Standard uncertainty of `levelCorrectionDB`: the stages' uncertainties
    /// added in quadrature (independent parts).
    public func levelUncertaintyDB(atHz frequency: Double) -> Double {
        activeComponents.reduce(0) { total, part in
            let u = part.levelUncertaintyDB(atHz: frequency)
            return total + u * u
        }.squareRoot()
    }

    /// The weakest data tier among the active stages at a frequency (nil
    /// for an empty chain).
    public func tier(atHz frequency: Double) -> ResponseTier? {
        activeComponents.map { $0.tier(atHz: frequency) }.min()
    }
}
